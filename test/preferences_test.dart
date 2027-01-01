import 'dart:io';
import 'package:danmasnag/core/models.dart';
import 'package:danmasnag/core/preferences.dart';
import 'package:danmasnag/core/jobs.dart';
import 'package:danmasnag/core/export.dart';
import 'package:flutter_test/flutter_test.dart';

const video = VideoInfo(
  bvid: 'BV1Sample001',
  aid: 123,
  title: '../演示/片段',
  author: '测试',
  description: '',
  cover: '',
  parts: [],
  restricted: false,
  authorId: 42,
  chapter: '章节',
  pubdate: 1798761600,
  category: '科技',
);
const part = Part(9, 2, 60, '分P');
void main() {
  test('preferences persist, restore defaults and disarm shutdown', () async {
    final dir = await Directory.systemTemp.createTemp('danma-prefs');
    try {
      final first = Preferences(dir);
      await first.update({
        'codec': 'hevc',
        'height': 2160,
        'autoParse': true,
        'completion': 'shutdown',
      });
      final second = Preferences(dir);
      await second.load();
      expect(second.get<String>('codec'), 'hevc');
      expect(second.get<int>('height'), 2160);
      expect(second.get<bool>('autoParse'), true);
      expect(second.get<String>('completion'), 'none');
      expect(second.get<bool>('cover'), true);
      first.dispose();
      second.dispose();
    } finally {
      await dir.delete(recursive: true);
    }
  });
  test(
    'naming formats use safe literal metadata and actual selected quality',
    () {
      final fields = renderName(
        {
          'template': '../{视频标题}/{序号}-{bvid}-{画质}-{视频编码}-{视频发布时间}',
          'indexFormat': 'three',
          'dateFormat': 'yyyyMMdd',
        },
        video,
        part,
        quality: '720p',
        codec: 'H.265',
      );
      expect(fields.length, 2);
      expect(fields.first.contains('/'), false);
      expect(fields.last, startsWith('002-BV1Sample001-720p-H.265-'));
      expect(fields.any((p) => p == '..' || p == '.'), false);
    },
  );
  test('preferred codec and audio fall back only to compatible tracks', () {
    Map<String, dynamic> track(int id, int h, String codec, {int drm = 0}) => {
      'id': id,
      'height': h,
      'codecs': codec,
      'baseUrl': 'https://a.bilivideo.com/v',
      'drm_type': drm,
      'bandwidth': id,
    };
    final plan = MediaPlan.fromJson({
      'dash': {
        'video': [
          track(80, 1080, 'avc1'),
          track(80, 1080, 'hev1'),
          track(80, 1080, 'av01', drm: 1),
          track(64, 720, 'av01'),
        ],
        'audio': [track(30280, 0, 'mp4a'), track(30216, 0, 'mp4a')],
      },
    });
    const supported = {'avc', 'hevc', 'av1'};
    expect(
      plan.chooseVideo(1080, codec: 'hevc', supported: supported)?.family,
      'hevc',
    );
    expect(
      plan.chooseVideo(720, codec: 'av1', supported: supported)?.family,
      'av1',
    );
    expect(
      plan.chooseVideo(1080, codec: 'av1', supported: supported)?.family,
      isNot('av1'),
    );
    expect(plan.chooseAudio(30232)?.id, 30216);
  });
  test('old jobs restore with new preferences backward compatibility', () {
    final j = Job(
      id: 'x',
      video: video,
      part: part,
      height: 1080,
      downloadVideo: true,
      downloadAudio: false,
      downloadDanmaku: true,
      downloadSubtitles: false,
      downloadCover: true,
    );
    final json = j.toJson()
      ..remove('preferences')
      ..remove('resolvedQuality');
    final restored = Job.fromJson(json);
    expect(restored.preferences, isEmpty);
    expect(restored.resolvedQuality, '');
    expect(restored.downloadVideo, true);
  });
  test(
    'export creates named files without overwriting existing copies',
    () async {
      final dir = await Directory.systemTemp.createTemp('danma-export');
      try {
        final src = Directory('${dir.path}/src');
        await src.create();
        await File('${src.path}/video.mp4').writeAsBytes([1, 2, 3]);
        await File('${src.path}/cover.jpg').writeAsBytes([9]);
        await File('${src.path}/.legacy-done').writeAsString('marker');
        final j = Job(
          id: 'x',
          video: video,
          part: part,
          height: 1080,
          downloadVideo: true,
          downloadAudio: false,
          downloadDanmaku: false,
          downloadSubtitles: false,
          downloadCover: true,
          resolvedCodec: 'H.265',
          resolvedQuality: '720p',
        );
        final prefs = {
          'template': '{序号}-{画质}',
          'indexFormat': 'two',
          'directory': dir.path,
        };
        final a = await exportJob(j, src, prefs),
            b = await exportJob(j, src, prefs);
        expect(a, isNot(b));
        expect(await File('$a/02-720p.mp4').readAsBytes(), [1, 2, 3]);
        expect(await File('$b/02-720p.cover.jpg').readAsBytes(), [9]);
        expect(await File('$a/.legacy-done').exists(), false);
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );
}
