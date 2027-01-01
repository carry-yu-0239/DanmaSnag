// Offline integration: generated media and in-memory HTTP fixtures only.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:danmasnag/core/bili_api.dart';
import 'package:danmasnag/core/jobs.dart';
import 'package:danmasnag/core/models.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

const part = Part(9, 1, 5, '第一段');
const video = VideoInfo(
  bvid: 'BV1Fixture01',
  aid: 123,
  title: '合成测试',
  author: 'fixture',
  description: '',
  cover: 'https://fixture.hdslb.com/cover',
  parts: [part],
  restricted: false,
);
const blocked = VideoInfo(
  bvid: 'BV1Blocked01',
  aid: 3,
  title: '受限',
  author: 'fixture',
  description: '',
  cover: '',
  parts: [part],
  restricted: true,
);

class FixtureApi extends BiliApi {
  final List<int> videoBytes, audioBytes;
  final List<String> requests = [];
  bool failSubtitle = true;
  Completer<void>? coverGate;
  FixtureApi(this.videoBytes, this.audioBytes) : super(client: Dio()) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (o, h) async {
          requests.add(o.uri.path);
          if (o.uri.path == '/cover' && coverGate != null)
            await coverGate!.future;
          if (o.cancelToken?.isCancelled == true) {
            h.reject(
              DioException(requestOptions: o, type: DioExceptionType.cancel),
            );
            return;
          }
          final bytes = switch (o.uri.path) {
            '/v' => videoBytes,
            '/a' => audioBytes,
            '/cover' => [255, 216, 255, 217],
            _ => <int>[],
          };
          if (bytes.isEmpty) {
            h.reject(DioException(requestOptions: o));
            return;
          }
          final headers = {
            'content-type': ['application/octet-stream'],
            'content-length': ['${bytes.length}'],
            'etag': ['"fixture"'],
          };
          h.resolve(
            Response<ResponseBody>(
              requestOptions: o,
              statusCode: 200,
              headers: Headers.fromMap(headers),
              data: ResponseBody.fromBytes(bytes, 200, headers: headers),
            ),
          );
        },
      ),
    );
  }
  @override
  Future<MediaPlan> media(
    VideoInfo v,
    Part p, {
    CancelToken? token,
    int height = 1080,
  }) async => MediaPlan.fromJson({
    'dash': {
      'video': [
        {
          'id': 80,
          'height': 1080,
          'codecs': 'avc1.640028',
          'baseUrl': 'https://fixture.bilivideo.com/v',
        },
      ],
      'audio': [
        {
          'id': 30280,
          'codecs': 'mp4a.40.2',
          'baseUrl': 'https://fixture.bilivideo.com/a',
        },
      ],
    },
  });
  @override
  Future<List<int>> danmaku(Part p, int segment, {CancelToken? token}) async =>
      [10, 13, 8, 7, 16, 100, 24, 1, 32, 25, 58, 3, 65, 38, 66];
  @override
  Future<List<SubtitleTrack>> subtitles(
    VideoInfo v,
    Part p, {
    CancelToken? token,
  }) async {
    if (failSubtitle)
      throw const ApiFailure('fixture subtitle temporarily unavailable');
    return [
      SubtitleTrack(
        '1',
        'zh-CN',
        '中文',
        Uri.parse('https://fixture.hdslb.com/sub'),
      ),
    ];
  }

  @override
  Future<List<int>> bytes(
    Uri uri, {
    CancelToken? token,
    int maxBytes = 32 * 1024 * 1024,
  }) async => utf8.encode('{"body":[{"from":0,"to":1,"content":"合成测试字幕"}]}');
  void close() {
    dio.close(force: true);
    account.dispose();
  }
}

Job task(
  String id, {
  VideoInfo info = video,
  bool media = true,
  bool subs = true,
  Map<String, dynamic> prefs = const {},
}) => Job(
  id: id,
  video: info,
  part: part,
  height: 1080,
  downloadVideo: media,
  downloadAudio: media,
  downloadDanmaku: media,
  downloadSubtitles: subs,
  downloadCover: true,
  preferences: prefs,
);
Future<void> waitFor(JobQueue q, Job j, String state) async {
  final until = DateTime.now().add(const Duration(seconds: 20));
  while (DateTime.now().isBefore(until)) {
    if (j.state == state && !q.busy) {
      await q.persist();
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
  fail('Timed out: ${j.state}, errors ${j.errors}');
}

Future<void> ffmpeg(List<String> args) async {
  final r = await Process.run('ffmpeg', [
    '-hide_banner',
    '-loglevel',
    'error',
    '-y',
    ...args,
  ]);
  expect(r.exitCode, 0, reason: r.stderr.toString());
}

void main() {
  test(
    'whole queue: valid MP4 mux, accessory failure isolation, retry, naming export, restore',
    () async {
      final root = await Directory.systemTemp.createTemp('danma-integration');
      final videoFile = File('${root.path}/v.mp4'),
          audioFile = File('${root.path}/a.m4a');
      await ffmpeg([
        '-f',
        'lavfi',
        '-i',
        'color=c=green:s=160x90:r=10:d=1',
        '-an',
        '-c:v',
        'libx264',
        '-pix_fmt',
        'yuv420p',
        '-movflags',
        'frag_keyframe+empty_moov',
        videoFile.path,
      ]);
      await ffmpeg([
        '-f',
        'lavfi',
        '-i',
        'anullsrc=r=44100:cl=mono',
        '-t',
        '1',
        '-c:a',
        'aac',
        '-movflags',
        'frag_keyframe+empty_moov',
        audioFile.path,
      ]);
      final api = FixtureApi(
        await videoFile.readAsBytes(),
        await audioFile.readAsBytes(),
      );
      final queue = JobQueue(Directory('${root.path}/app'), api, NativeMuxer());
      JobQueue? restored;
      try {
        await queue.load();
        final j = task(
          'fixture-1',
          prefs: {
            'defaultDirectory': true,
            'directory': '${root.path}/export',
            'template': '{视频标题}/{序号}-{画质}-{视频编码}',
            'indexFormat': 'two',
            'codec': 'avc',
            'audioQuality': 30280,
          },
        );
        await queue.add([j]);
        await waitFor(queue, j, 'partial');
        expect(queue.completedBatch, 0);
        expect(j.errors.single, contains('字幕'));
        expect(j.progress, lessThan(1));
        final out = queue.outputDir(j);
        final probe = await Process.run('ffprobe', [
          '-v',
          'error',
          '-show_entries',
          'stream=codec_type',
          '-of',
          'csv=p=0',
          '${out.path}/video.mp4',
        ]);
        expect(probe.exitCode, 0);
        expect(probe.stdout.toString(), contains('video'));
        expect(probe.stdout.toString(), contains('audio'));
        expect(
          await File('${out.path}/danmaku.xml').readAsString(),
          contains('A&amp;B'),
        );
        expect(await File('${out.path}/cover.jpg').exists(), true);
        expect(j.exportedPath, isEmpty);
        api.failSubtitle = false;
        await queue.retry(j);
        await waitFor(queue, j, 'done');
        expect(j.errors, isEmpty);
        expect(queue.completedBatch, 1);
        expect(api.requests.where((p) => p == '/v').length, 1);
        expect(
          await File('${j.exportedPath}/01-1080p-H.264.mp4').exists(),
          true,
        );
        expect(
          await File('${j.exportedPath}/subtitles/zh-CN-1.srt').readAsString(),
          contains('合成测试字幕'),
        );
        restored = JobQueue(queue.root, api, NativeMuxer());
        await restored.load();
        expect(restored.items.single.state, 'done');
        expect(restored.items.single.exportedPath, j.exportedPath);
        expect(restored.items.single.resolvedCodec, 'H.264');
      } finally {
        restored?.dispose();
        queue.dispose();
        api.close();
        await root.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'pausing a running task persists recovery state and prevents completion action',
    () async {
      final root = await Directory.systemTemp.createTemp('danma-pause');
      final api = FixtureApi([], [])..coverGate = Completer<void>();
      final q = JobQueue(root, api, NativeMuxer());
      JobQueue? resumed;
      try {
        await q.load();
        final j = task('paused', media: false, subs: false);
        await q.add([j]);
        for (var i = 0; i < 100 && !api.requests.contains('/cover'); i++)
          await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(api.requests, contains('/cover'));
        await q.pause(j);
        api.coverGate!.complete();
        await waitFor(q, j, 'paused');
        expect(q.completedBatch, 0);
        resumed = JobQueue(root, api, NativeMuxer());
        await resumed.load();
        final restored = resumed.items.single;
        expect(restored.state, 'paused');
        api.coverGate = null;
        await resumed.retry(restored);
        await waitFor(resumed, restored, 'done');
        expect(resumed.completedBatch, 1);
        expect(
          await File('${resumed.outputDir(restored).path}/cover.jpg').exists(),
          true,
        );
      } finally {
        resumed?.dispose();
        q.dispose();
        api.close();
        await root.delete(recursive: true);
      }
    },
  );
  test('invalid or restricted batch is rejected atomically', () async {
    final root = await Directory.systemTemp.createTemp('danma-atomic');
    final api = FixtureApi([], []), q = JobQueue(root, api, NativeMuxer());
    try {
      await q.load();
      await expectLater(
        q.add([task('valid'), task('blocked', info: blocked)]),
        throwsA(isA<ApiFailure>()),
      );
      expect(q.items, isEmpty);
      expect(api.requests, isEmpty);
      await expectLater(q.add([task('../escape')]), throwsA(isA<ApiFailure>()));
      expect(q.items, isEmpty);
    } finally {
      q.dispose();
      api.close();
      await root.delete(recursive: true);
    }
  });
}
