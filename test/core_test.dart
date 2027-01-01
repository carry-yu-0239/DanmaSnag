import 'dart:io';

import 'package:danmasnag/core/bili_api.dart';
import 'package:danmasnag/core/formats.dart';
import 'package:danmasnag/core/models.dart';
import 'package:danmasnag/core/transfer.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses video links without altering BV payload', () {
    expect(
      VideoReference.parse('https://www.bilibili.com/video/BV1Abcd12345/').bvid,
      'BV1Abcd12345',
    );
    expect(VideoReference.parse('av1234').aid, 1234);
    expect(
      () => VideoReference.parse('https://invalid.test/foo'),
      throwsA(isA<ApiFailure>()),
    );
  });
  test('resource origin is restricted', () {
    expect(trustedMedia(Uri.parse('https://abc.bilivideo.com/video')), isTrue);
    expect(
      trustedMedia(Uri.parse('https://bilivideo.com.evil.test/video')),
      isFalse,
    );
    expect(trustedMedia(Uri.parse('http://bilivideo.com/video')), isFalse);
  });
  test('timestamp rounds over minute boundary correctly', () {
    expect(timecode(59.9996), '00:01:00,000');
    expect(timecode(3601.1, vtt: true), '01:00:01.100');
    expect(
      subtitleText([
        {'from': 1, 'to': 2.5, 'content': '中文'},
      ]),
      '1\n00:00:01,000 --> 00:00:02,500\n中文\n\n',
    );
  });
  test('protobuf fixture decodes danmaku and exports XML', () {
    final d = decodeDanmaku([
      10,
      13,
      8,
      7,
      16,
      100,
      24,
      1,
      32,
      25,
      58,
      3,
      65,
      38,
      66,
    ]).single;
    expect(d.id, 7);
    expect(d.progress, 100);
    expect(d.text, 'A&B');
    expect(danmakuXml([d], 123), contains('A&amp;B'));
    expect(danmakuAss([d]), contains('A&B'));
    expect(() => decodeDanmaku([10, 100]), throwsFormatException);
  });
  test('media choices exclude DRM and unsupported codecs', () {
    Map track(int h, String codec, {int drm = 0}) => {
      'id': h,
      'height': h,
      'codecs': codec,
      'baseUrl': 'https://a.bilivideo.com/v',
      'drm_type': drm,
    };
    final plan = MediaPlan.fromJson({
      'dash': {
        'video': [
          track(1080, 'avc1.123', drm: 1),
          track(720, 'avc1.123'),
          track(1080, 'av01'),
        ],
      },
    });
    expect(plan.chooseVideo(1080)?.height, 720);
    expect(plan.chooseVideo(480)?.height, 720);
    expect(MediaPlan.fromJson({'is_preview': 1}).restricted, isTrue);
  });
  test('portrait tracks follow PiliPlus quality IDs and backup URLs', () {
    final p = MediaPlan.fromJson({
      'dash': {
        'video': [
          {
            'id': 80,
            'width': 1080,
            'height': 1920,
            'codecid': 7,
            'backup_url': ['https://a.bilivideo.com/portrait'],
          },
          {
            'id': 64,
            'width': 1280,
            'height': 720,
            'codecs': 'hev1',
            'baseUrl': 'https://a.bilivideo.com/landscape',
          },
          {
            'id': 80,
            'width': 1080,
            'height': 1920,
            'codecid': 13,
            'drm_type': 1,
            'baseUrl': 'https://a.bilivideo.com/drm',
          },
        ],
      },
    });
    final track = p.chooseVideo(1080, supported: {'avc', 'hevc', 'av1'});
    expect(track?.id, 80);
    expect(track?.qualityHeight, 1080);
    expect(track?.family, 'avc');
    expect(track?.url.host, 'a.bilivideo.com');
    expect(p.chooseVideo(480, supported: {'hevc'})?.id, 64);
    expect(
      MediaPlan.fromJson({
        'is_preview': true,
        'dash': {
          'video': [
            {'id': 80, 'codecid': 7, 'baseUrl': 'https://a.bilivideo.com/v'},
          ],
        },
      }).chooseVideo(1080),
      isNull,
    );
  });
  test('filename is portable', () {
    expect(safeName('CON'), '_CON');
    expect(safeName('a/b?'), 'a_b_');
  });
  test(
    'download handles fresh response, valid resume, and range ignored',
    () async {
      final dir = await Directory.systemTemp.createTemp('danma-test');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final response = [1, 2, 3, 4, 5, 6];
      bool ignore = false;
      server.listen((req) async {
        final range = req.headers.value('range');
        req.response.headers.set('etag', '"abc"');
        req.response.headers.set('content-type', 'video/mp4');
        if (range != null && !ignore) {
          final n = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)![1]!);
          req.response.statusCode = 206;
          req.response.headers.set('content-range', 'bytes $n-5/6');
          req.response.contentLength = 6 - n;
          req.response.add(response.skip(n).toList());
        } else {
          req.response.contentLength = 6;
          req.response.add(response);
        }
        await req.response.close();
      });
      final dio = Dio();
      final tr = Transfer(dio, allowed: (_) => true),
          uri = Uri.parse('http://127.0.0.1:${server.port}/v');
      try {
        for (final mode in [0, 1, 2]) {
          final target = File('${dir.path}/$mode.mp4');
          if (mode > 0) {
            await File('${target.path}.part').writeAsBytes([1, 2]);
            await File(
              '${target.path}.resume.json',
            ).writeAsString('{"key":"test","etag":"\\"abc\\""}');
          }
          ignore = mode == 2;
          await tr.fetch(uri, target, CancelToken(), (_) {}, assetKey: 'test');
          expect(await target.readAsBytes(), response);
        }
      } finally {
        dio.close(force: true);
        await server.close(force: true);
        await dir.delete(recursive: true);
      }
    },
  );
}
