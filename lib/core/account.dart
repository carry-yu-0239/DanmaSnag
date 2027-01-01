// SPDX-License-Identifier: GPL-3.0-only
// Cookie parsing/verification adapted from PiliPlus login controller and LoginHttp.
// See NOTICE.md. Uses the Bilibili web passport endpoints, not private app tokens.
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

const _allowedKeys = {
  'SESSDATA',
  'bili_jct',
  'DedeUserID',
  'DedeUserID__ckMd5',
  'sid',
  'buvid3',
  'buvid4',
  'b_nut',
};
const _passport = 'https://passport.bilibili.com';
const _api = 'https://api.bilibili.com';

bool officialAccountHost(Uri u) =>
    u.scheme == 'https' &&
    u.userInfo.isEmpty &&
    (!u.hasPort || u.port == 443) &&
    u.host == 'api.bilibili.com';

Map<String, String> parseCookies(Iterable<String> values) {
  final out = <String, String>{};
  for (final value in values) {
    final first = value.trim().split(';').first.trim();
    final eq = first.indexOf('=');
    if (eq <= 0) continue;
    final key = first.substring(0, eq).trim(),
        val = first.substring(eq + 1).trim();
    if (_allowedKeys.contains(key) &&
        val.isNotEmpty &&
        val.length < 8192 &&
        !RegExp(r'[\x00-\x20\x7f;,]').hasMatch(val))
      out[key] = val;
    // Some SESSDATA values contain commas. Percent-encode them, never insert separators.
    else if (key == 'SESSDATA' &&
        val.isNotEmpty &&
        val.length < 8192 &&
        !RegExp(r'[\x00-\x20\x7f;]').hasMatch(val))
      out[key] = val.replaceAll(',', '%2C');
  }
  return out;
}

Map<String, String> loginCookies(List<String> headers, String? callback) {
  final out = parseCookies(headers);
  final u = Uri.tryParse(callback ?? '');
  // Only parse an official Bilibili callback, never follow the redirect.
  if (u != null &&
      u.scheme == 'https' &&
      u.userInfo.isEmpty &&
      (!u.hasPort || u.port == 443) &&
      (u.host == 'bilibili.com' || u.host.endsWith('.bilibili.com'))) {
    for (final pair in u.query.split('&')) {
      final eq = pair.indexOf('=');
      if (eq <= 0) continue;
      final key = Uri.decodeQueryComponent(pair.substring(0, eq));
      final parsed = parseCookies(['$key=${pair.substring(eq + 1)}']);
      for (final e in parsed.entries) out.putIfAbsent(e.key, () => e.value);
    }
  }
  return out;
}

String cookieHeader(Map<String, String> cookies) =>
    cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');

abstract interface class CredentialStore {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> delete();
}

class SecureCredentialStore implements CredentialStore {
  static const _key = 'danmasnag.bilibili.session.v1';
  final FlutterSecureStorage storage;
  const SecureCredentialStore({this.storage = const FlutterSecureStorage()});
  @override
  Future<String?> read() => storage.read(key: _key);
  @override
  Future<void> write(String value) => storage.write(key: _key, value: value);
  @override
  Future<void> delete() => storage.delete(key: _key);
}

class AccountFailure implements Exception {
  final String message;
  const AccountFailure(this.message);
  @override
  String toString() => message;
}

class AccountProfile {
  final String name;
  final int uid, vipStatus, vipType;
  const AccountProfile(this.name, this.uid, this.vipStatus, this.vipType);
  String get membership => vipStatus != 1
      ? '普通会员'
      : vipType == 2
      ? '年度大会员'
      : '大会员';
}

class QrChallenge {
  final String key, url;
  final DateTime expires;
  const QrChallenge(this.key, this.url, this.expires);
}

enum QrProgress { waiting, scanned, expired, success }

class QrPoll {
  final QrProgress progress;
  final Map<String, String> cookies;
  const QrPoll(this.progress, [this.cookies = const {}]);
}

class BiliAccount extends ChangeNotifier {
  final CredentialStore store;
  final Dio transport;
  BiliAccount({CredentialStore? store, Dio? transport})
    : store = store ?? const SecureCredentialStore(),
      transport =
          transport ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 12),
              receiveTimeout: const Duration(seconds: 15),
              followRedirects: false,
              headers: {
                'User-Agent':
                    'DanmaSnag/0.3 (+https://github.com/carry-yu-0239/DanmaSnag)',
                'Referer': 'https://www.bilibili.com/',
              },
            ),
          );
  Map<String, String> _cookies = {};
  AccountProfile? profile;
  String status = '未登录', warning = '';
  bool checking = false;
  int _generation = 0;
  bool _disposed = false;
  int get generation => _generation;
  String? headerFor(Uri url) => profile != null && officialAccountHost(url)
      ? cookieHeader(_cookies)
      : null;
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Map _data(Response response) {
    final raw = response.data is String
        ? jsonDecode(response.data)
        : response.data;
    if (raw is! Map || raw['code'] != 0 || raw['data'] is! Map)
      throw const AccountFailure('B 站登录服务暂不可用');
    return raw['data'] as Map;
  }

  Future<QrChallenge> startQr({CancelToken? token}) async {
    final r = await transport.get(
      '$_passport/x/passport-login/web/qrcode/generate',
      cancelToken: token,
    );
    final j = _data(r);
    final url = j['url']?.toString() ?? '',
        key = j['qrcode_key']?.toString() ?? '';
    final u = Uri.tryParse(url);
    if (u == null ||
        u.scheme != 'https' ||
        u.userInfo.isNotEmpty ||
        (u.hasPort && u.port != 443) ||
        (u.host != 'bilibili.com' && !u.host.endsWith('.bilibili.com')) ||
        key.isEmpty)
      throw const AccountFailure('扫码链接无效，请刷新');
    return QrChallenge(
      key,
      url,
      DateTime.now().add(const Duration(minutes: 3)),
    );
  }

  Future<QrPoll> pollQr(QrChallenge qr, {CancelToken? token}) async {
    if (DateTime.now().isAfter(qr.expires))
      return const QrPoll(QrProgress.expired);
    final r = await transport.get(
      '$_passport/x/passport-login/web/qrcode/poll',
      queryParameters: {'qrcode_key': qr.key},
      cancelToken: token,
    );
    final j = _data(r);
    return switch (j['code']) {
      86101 => const QrPoll(QrProgress.waiting),
      86090 => const QrPoll(QrProgress.scanned),
      86038 => const QrPoll(QrProgress.expired),
      0 => QrPoll(
        QrProgress.success,
        loginCookies(r.headers.map['set-cookie'] ?? [], j['url']?.toString()),
      ),
      _ => throw const AccountFailure('登录未完成，请重新扫码'),
    };
  }

  Future<AccountProfile> verify(
    Map<String, String> cookies, {
    CancelToken? token,
  }) async {
    if (cookies['SESSDATA']?.isNotEmpty != true)
      throw const AccountFailure('未获取到有效登录凭证');
    final res = await transport.get(
      '$_api/x/web-interface/nav',
      options: Options(headers: {'Cookie': cookieHeader(cookies)}),
      cancelToken: token,
    );
    final j = _data(res);
    if (j['isLogin'] != true) throw const AccountFailure('登录已失效，请重新登录');
    final uid = (j['mid'] as num?)?.toInt() ?? 0;
    if (uid <= 0 ||
        (cookies.containsKey('DedeUserID') &&
            int.tryParse(cookies['DedeUserID']!) != uid))
      throw const AccountFailure('账号验证失败');
    return AccountProfile(
      j['uname']?.toString() ?? 'B站用户',
      uid,
      (j['vipStatus'] as num?)?.toInt() ?? 0,
      (j['vipType'] as num?)?.toInt() ?? 0,
    );
  }

  Future<void> signIn(Map<String, String> cookies, {CancelToken? token}) async {
    final clean = parseCookies(
      cookies.entries.map((e) => '${e.key}=${e.value}'),
    );
    final p = await verify(clean, token: token);
    if (token?.isCancelled == true) return;
    _cookies = clean;
    profile = p;
    status = '已登录';
    warning = '';
    _generation++;
    try {
      await store.write(jsonEncode(clean));
    } catch (_) {
      warning = '系统安全存储不可用，本次登录仅在当前运行期间有效';
    }
    _notify();
  }

  Future<void> importCookie(String text) async =>
      signIn(parseCookies(text.split(';')));
  Future<void> restore() async {
    checking = true;
    status = '验证登录态';
    _notify();
    final generation = _generation;
    try {
      final raw = await store.read();
      if (raw == null) {
        status = '未登录';
        return;
      }
      final json = jsonDecode(raw);
      if (json is! Map) throw const AccountFailure('登录记录无效');
      final cookies = parseCookies(
        json.entries.map((e) => '${e.key}=${e.value}'),
      );
      final p = await verify(cookies);
      if (generation != _generation) return;
      _cookies = cookies;
      profile = p;
      status = '已登录';
      warning = '';
      _generation++;
    } on AccountFailure {
      if (generation == _generation) {
        status = '登录已失效';
      }
    } catch (_) {
      if (generation == _generation) {
        status = '尚未验证登录态';
        warning = '网络或安全存储暂不可用，可稍后重试';
      }
    } finally {
      checking = false;
      _notify();
    }
  }

  Future<void> refresh() async {
    if (profile == null) {
      await restore();
      return;
    }
    checking = true;
    _notify();
    final generation = _generation;
    try {
      final p = await verify(_cookies);
      if (generation == _generation) {
        profile = p;
        warning = '';
        status = '已登录';
      }
    } on AccountFailure {
      if (generation == _generation) await invalidate();
    } catch (_) {
      warning = '暂时无法验证账号；网络恢复后重试';
    } finally {
      checking = false;
      _notify();
    }
  }

  Future<void> invalidate() async {
    _cookies = {};
    profile = null;
    status = '登录已失效';
    _generation++;
    try {
      await store.delete();
    } catch (_) {
      warning = '无法清除安全存储，请在系统中清理应用数据';
    }
    _notify();
  }

  // Adapted PiliPlus LoginHttp.logout: remote revoke where possible, always clear local session.
  Future<void> signOut() async {
    final session = Map<String, String>.of(_cookies);
    _cookies = {};
    profile = null;
    status = '未登录';
    warning = '';
    _generation++;
    _notify();
    try {
      await store.delete();
    } catch (_) {
      warning = '无法清除安全存储，请在系统中清理应用数据';
    }
    if (session['bili_jct'] != null) {
      try {
        final r = await transport.post(
          '$_passport/login/exit/v2',
          data: {'biliCSRF': session['bili_jct']},
          options: Options(
            contentType: Headers.formUrlEncodedContentType,
            headers: {'Cookie': cookieHeader(session)},
          ),
        );
        final raw = r.data is String ? jsonDecode(r.data) : r.data;
        if (raw is! Map || raw['code'] != 0) warning = '本地登录已退出，B 站服务器会话未确认注销';
      } catch (_) {
        warning = '本地登录已退出，B 站服务器会话未确认注销';
      }
    }
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    transport.close(force: true);
    super.dispose();
  }
}
