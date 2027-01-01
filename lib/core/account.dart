// SPDX-License-Identifier: GPL-3.0-only
// Cookie parsing/verification adapted from PiliPlus login controller and LoginHttp.
// See NOTICE.md. Uses the Bilibili web passport endpoints, not private app tokens.
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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

// Migrate the previous encrypted store once. Android uses Keystore-backed
// atomic storage and an explicit logout tombstone.
class AndroidCredentialStore implements CredentialStore {
  static const channel = MethodChannel('io.danmasnag/media');
  final CredentialStore legacy;
  const AndroidCredentialStore({this.legacy = const SecureCredentialStore()});
  @override
  Future<String?> read() async {
    final data = await channel.invokeMapMethod<String, dynamic>('sessionRead');
    if (data?['state'] == 'ok') return data?['data'] as String?;
    if (data?['state'] == 'empty') return null;
    if (data?['state'] != 'missing') throw const AccountFailure('安全存储返回异常');
    final value = await legacy.read();
    if (value != null) {
      await write(value);
      try {
        await legacy.delete();
      } catch (_) {}
    }
    return value;
  }

  @override
  Future<void> write(String value) async {
    await channel.invokeMethod<void>('sessionWrite', {'value': value});
    final verify = await channel.invokeMapMethod<String, dynamic>(
      'sessionRead',
    );
    if (verify?['data'] != value) throw const AccountFailure('登录态写入校验失败');
  }

  @override
  Future<void> delete() async {
    await channel.invokeMethod<void>('sessionDelete');
    try {
      await legacy.delete();
    } catch (_) {}
  }
}

class AccountFailure implements Exception {
  final String message;
  const AccountFailure(this.message);
  @override
  String toString() => message;
}

class SessionExpired extends AccountFailure {
  const SessionExpired() : super("登录已失效，请重新登录");
}

class AccountProfile {
  final String name;
  final int uid, vipStatus, vipType;
  const AccountProfile(this.name, this.uid, this.vipStatus, this.vipType);
  Map<String, dynamic> toJson() => {
    'name': name,
    'uid': uid,
    'vipStatus': vipStatus,
    'vipType': vipType,
  };
  factory AccountProfile.fromJson(Map j) => AccountProfile(
    j['name']?.toString() ?? 'B站用户',
    (j['uid'] as num?)?.toInt() ?? 0,
    (j['vipStatus'] as num?)?.toInt() ?? 0,
    (j['vipType'] as num?)?.toInt() ?? 0,
  );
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
    : store =
          store ??
          (Platform.isAndroid
              ? const AndroidCredentialStore()
              : const SecureCredentialStore()),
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
  bool verified = false;
  bool get hasSession => _cookies['SESSDATA']?.isNotEmpty == true;
  Future<void> _storageOp = Future.value();
  Future<void> _serialized(Future<void> Function() operation) {
    _storageOp = _storageOp.catchError((_) {}).then((_) => operation());
    return _storageOp;
  }

  Future<void> _save() {
    final value = jsonEncode({
      'version': 2,
      'cookies': _cookies,
      'profile': profile?.toJson(),
    });
    return _serialized(() => store.write(value));
  }

  int _generation = 0;
  bool _disposed = false;
  int get generation => _generation;
  String? headerFor(Uri url) =>
      hasSession && officialAccountHost(url) ? cookieHeader(_cookies) : null;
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
    final raw = res.data is String ? jsonDecode(res.data) : res.data;
    if (raw is Map && raw['code'] == -101) throw const SessionExpired();
    final j = _data(res);
    if (j['isLogin'] == false) throw const SessionExpired();
    if (j['isLogin'] != true) throw const AccountFailure('服务暂未返回有效登录状态');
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
    verified = true;
    warning = '';
    _generation++;
    try {
      await _save();
    } catch (_) {
      warning = '系统安全存储不可用，本次登录仅在当前运行期间有效';
    }
    _notify();
  }

  Future<void> importCookie(String text) async =>
      signIn(parseCookies(text.split(';')));
  Future<void> restore() async {
    if (checking) return;
    checking = true;
    status = '读取本机登录态';
    warning = '';
    _notify();
    final generation = _generation;
    String? raw;
    try {
      raw = await store.read();
    } catch (_) {
      if (generation == _generation) {
        status = '安全存储读取失败';
        warning = '本机登录态暂不可读取，请重试；未清除原记录';
      }
      checking = false;
      _notify();
      return;
    }
    try {
      if (generation != _generation) return;
      if (raw == null) {
        status = '未登录';
        return;
      }
      final json = jsonDecode(raw);
      if (json is! Map) throw const FormatException('invalid session record');
      final cookieMap = json['version'] == 2 ? json['cookies'] : json;
      if (cookieMap is! Map) throw const FormatException('invalid cookies');
      final cookies = parseCookies(
        cookieMap.entries.map((e) => '${e.key}=${e.value}'),
      );
      if (cookies['SESSDATA']?.isNotEmpty != true)
        throw const FormatException('empty session');
      _cookies = cookies;
      if (json['profile'] is Map) {
        final cached = AccountProfile.fromJson(json['profile'] as Map);
        if (cached.uid > 0 &&
            (cookies['DedeUserID'] == null ||
                int.tryParse(cookies['DedeUserID']!) == cached.uid))
          profile = cached;
      }
      verified = false;
      status = '本机已登录 · 待验证';
      _generation++;
      _notify();
      await _verifyLoadedSession();
    } catch (_) {
      if (generation == _generation) {
        status = '登录记录读取异常';
        warning = '原登录记录未删除，可重试或重新登录';
      }
    } finally {
      checking = false;
      _notify();
    }
  }

  Future<void> _verifyLoadedSession() async {
    final generation = _generation;
    try {
      final p = await verify(_cookies);
      if (generation != _generation) return;
      profile = p;
      verified = true;
      status = '已登录';
      warning = '';
      try {
        await _save();
      } catch (_) {
        if (generation == _generation) warning = '已验证账号，但本机安全存储更新失败';
      }
    } on SessionExpired {
      if (generation == _generation) await invalidate();
    } catch (_) {
      if (generation == _generation) {
        verified = false;
        status = '本机已登录 · 待验证';
        warning = '网络或服务暂未验证；已保留登录态，稍后重试';
      }
    }
  }

  Future<void> refresh() async {
    if (checking) return;
    if (!hasSession) {
      await restore();
      return;
    }
    checking = true;
    _notify();
    try {
      await _verifyLoadedSession();
    } finally {
      checking = false;
      _notify();
    }
  }

  Future<void> invalidate() async {
    _cookies = {};
    profile = null;
    verified = false;
    status = '登录已失效';
    _generation++;
    try {
      await _serialized(store.delete);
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
    verified = false;
    status = '未登录';
    warning = '';
    _generation++;
    _notify();
    try {
      await _serialized(store.delete);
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
