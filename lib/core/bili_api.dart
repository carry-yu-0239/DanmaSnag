// SPDX-License-Identifier: GPL-3.0-only
// Adapted from PiliPlus VideoHttp, IdUtils and WbiSign; see NOTICE.md.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import 'models.dart';
import 'account.dart';

class ApiFailure implements Exception {
  final String message;
  const ApiFailure(this.message);
  @override
  String toString() => message;
}

const _mixin = [
  46,
  47,
  18,
  2,
  53,
  8,
  23,
  32,
  15,
  50,
  10,
  31,
  58,
  3,
  45,
  35,
  27,
  43,
  5,
  49,
  33,
  9,
  42,
  19,
  29,
  28,
  14,
  39,
  12,
  38,
  41,
  13,
];
Map<String, Object> signWbi(Map<String, Object> input, String key, int ts) {
  final out = <String, Object>{...input, 'wts': ts};
  final keys = out.keys.toList()..sort();
  final filter = RegExp(r"[!'()*]");
  final query = keys
      .map(
        (k) =>
            '${Uri.encodeComponent(k)}=${Uri.encodeComponent(out[k].toString().replaceAll(filter, ''))}',
      )
      .join('&');
  return {...out, 'w_rid': md5.convert(utf8.encode(query + key)).toString()};
}

class VideoReference {
  final String? bvid;
  final int? aid;
  const VideoReference({this.bvid, this.aid});
  static VideoReference parse(String input) {
    final text = input.trim();
    final bv = RegExp(
      r'\bBV1[0-9a-zA-Z]{9}\b',
      caseSensitive: false,
    ).firstMatch(text)?.group(0);
    if (bv != null) return VideoReference(bvid: 'BV${bv.substring(2)}');
    final av = RegExp(
      r'\bav(\d+)\b',
      caseSensitive: false,
    ).firstMatch(text)?.group(1);
    final a = int.tryParse(av ?? text);
    if (a != null && a > 0) return VideoReference(aid: a);
    throw const ApiFailure('请输入 BV 号、AV 号或完整的 B 站视频链接');
  }
}

bool trustedMedia(Uri u) {
  if (u.scheme != 'https' ||
      u.userInfo.isNotEmpty ||
      u.hasPort && u.port != 443)
    return false;
  final host = u.host.toLowerCase();
  return [
    'bilibili.com',
    'bilivideo.com',
    'bilivideo.cn',
    'hdslb.com',
    'biliimg.com',
    'biliapi.net',
    'biliapi.com',
  ].any((suffix) => host == suffix || host.endsWith('.$suffix'));
}

class BiliApi {
  final Dio dio;
  final BiliAccount account;
  int _keyGeneration = -1;
  String? _key;
  DateTime? _keyTime;
  BiliApi({Dio? client, BiliAccount? account})
    : account = account ?? BiliAccount(),
      dio =
          client ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 30),
              followRedirects: false,
              headers: {
                'User-Agent':
                    'DanmaSnag/0.3 (+https://github.com/carry-yu-0239/DanmaSnag)',
                'Referer': 'https://www.bilibili.com/',
              },
            ),
          ) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          options.headers.removeWhere(
            (key, _) => key.toLowerCase() == 'cookie',
          );
          final header = this.account.headerFor(options.uri);
          if (header != null) options.headers['Cookie'] = header;
          options.followRedirects = false;
          handler.next(options);
        },
      ),
    );
  }
  Future<Map<String, dynamic>> _json(
    String path,
    Map<String, Object> params, {
    bool signed = false,
    CancelToken? token,
  }) async {
    final qp = signed
        ? signWbi(
            params,
            await _getKey(token),
            DateTime.now().millisecondsSinceEpoch ~/ 1000,
          )
        : params;
    final response = await dio.get(
      'https://api.bilibili.com$path',
      queryParameters: qp,
      cancelToken: token,
    );
    final j = response.data is String
        ? jsonDecode(response.data)
        : response.data;
    if (j is! Map) throw const ApiFailure('服务返回的数据格式不正确');
    if (j['code'] == -101 && account.profile != null) {
      await account.invalidate();
      throw const ApiFailure('登录已失效，请重新登录');
    }
    if (j['code'] != 0)
      throw ApiFailure('B 站：${j['message'] ?? '请求失败'}（${j['code']}）');
    if (j['data'] is! Map) throw const ApiFailure('没有可用的数据');
    return Map<String, dynamic>.from(j['data']);
  }

  Future<String> _getKey(CancelToken? token) async {
    if (_keyGeneration == account.generation &&
        _key != null &&
        _keyTime != null &&
        DateTime.now().difference(_keyTime!).inHours < 12)
      return _key!;
    // The navigation response includes public signing parameters even for anonymous sessions.
    final res = await dio.get(
      'https://api.bilibili.com/x/web-interface/nav',
      cancelToken: token,
    );
    final data = res.data is String ? jsonDecode(res.data) : res.data;
    final img = data['data']?['wbi_img'] as Map?;
    if (img == null) throw const ApiFailure('无法取得公开接口参数');
    String name(Object? url) =>
        Uri.parse(url.toString()).pathSegments.last.split('.').first;
    final raw = name(img['img_url']) + name(img['sub_url']);
    if (raw.length < 59) throw const ApiFailure('公开接口参数异常');
    _key = String.fromCharCodes(_mixin.map(raw.codeUnitAt));
    _keyTime = DateTime.now();
    _keyGeneration = account.generation;
    return _key!;
  }

  Future<VideoInfo> inspect(String input, {CancelToken? token}) async {
    if (RegExp(
          r'https?://b23\.tv/[A-Za-z0-9]+',
          caseSensitive: false,
        ).firstMatch(input)
        case final m?) {
      final u = Uri.parse(m.group(0)!);
      final r = await dio.getUri(
        u,
        options: Options(
          followRedirects: false,
          validateStatus: (s) => s != null && s >= 300 && s < 400,
        ),
        cancelToken: token,
      );
      final loc = r.headers.value('location');
      if (loc == null) throw const ApiFailure('短链接已失效');
      final target = u.resolve(loc);
      if (!trustedMedia(target)) throw const ApiFailure('短链接未指向 B 站');
      input = target.toString();
    }
    final ref = VideoReference.parse(input);
    final j = await _json(
      '/x/web-interface/wbi/view',
      {
        if (ref.bvid != null) 'bvid': ref.bvid!,
        if (ref.aid != null) 'aid': ref.aid!,
      },
      signed: true,
      token: token,
    );
    return VideoInfo.fromJson(j);
  }

  Future<MediaPlan> media(
    VideoInfo v,
    Part p, {
    CancelToken? token,
    int height = 1080,
  }) async {
    if (v.restricted) throw const ApiFailure('该视频未开放下载');
    final j = await _json(
      '/x/player/wbi/playurl',
      {
        'bvid': v.bvid,
        'cid': p.cid,
        'qn': switch (height) {
          2160 => 120,
          1440 => 120,
          1080 => 80,
          720 => 64,
          480 => 32,
          _ => 16,
        },
        'fnval':
            4048, // PiliPlus advertises supported media formats; authorization still applies.
        'fnver': 0,
        'fourk': 1,
      },
      signed: true,
      token: token,
    );
    final plan = MediaPlan.fromJson(j);
    if (plan.restricted) throw const ApiFailure('当前资源需要额外访问权限');
    return plan;
  }

  Future<List<SubtitleTrack>> subtitles(
    VideoInfo v,
    Part p, {
    CancelToken? token,
  }) async {
    final j = await _json(
      '/x/player/wbi/v2',
      {'bvid': v.bvid, 'cid': p.cid},
      signed: true,
      token: token,
    );
    return ((j['subtitle'] as Map?)?['subtitles'] as List? ?? [])
        .map((x) => SubtitleTrack.fromJson(x as Map))
        .toList();
  }

  Future<List<int>> bytes(
    Uri uri, {
    CancelToken? token,
    int maxBytes = 32 * 1024 * 1024,
  }) async {
    if (!trustedMedia(uri)) throw const ApiFailure('资源地址不受支持');
    final r = await dio.getUri<ResponseBody>(
      uri,
      options: Options(responseType: ResponseType.stream),
      cancelToken: token,
    );
    final out = <int>[];
    await for (final chunk in r.data!.stream) {
      if (out.length + chunk.length > maxBytes)
        throw const ApiFailure('附件超过大小限制');
      out.addAll(chunk);
    }
    return out;
  }

  Future<List<int>> danmaku(Part p, int segment, {CancelToken? token}) => bytes(
    Uri.https('api.bilibili.com', '/x/v2/dm/web/seg.so', {
      'type': '1',
      'oid': '${p.cid}',
      'segment_index': '$segment',
    }),
    token: token,
  );
}
