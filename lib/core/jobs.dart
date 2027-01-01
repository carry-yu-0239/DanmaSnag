// SPDX-License-Identifier: GPL-3.0-only
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import 'bili_api.dart';
import 'formats.dart';
import 'models.dart';
import 'preferences.dart';
import 'export.dart';
import 'transfer.dart';

class Job {
  final String id;
  final VideoInfo video;
  final Part part;
  final int height;
  final bool downloadVideo,
      downloadAudio,
      downloadDanmaku,
      downloadSubtitles,
      downloadCover;
  final Map<String, dynamic> preferences;
  String resolvedQuality, resolvedCodec, resolvedAudio, exportedPath;
  String state, stage;
  double progress;
  List<String> errors;
  Job({
    required this.id,
    required this.video,
    required this.part,
    required this.height,
    required this.downloadVideo,
    required this.downloadAudio,
    required this.downloadDanmaku,
    required this.downloadSubtitles,
    required this.downloadCover,
    this.preferences = const {},
    this.resolvedQuality = '',
    this.resolvedCodec = '',
    this.resolvedAudio = '',
    this.exportedPath = '',
    this.state = 'queued',
    this.stage = '',
    this.progress = 0,
    List<String>? errors,
  }) : errors = errors ?? [];
  factory Job.fromJson(Map<String, dynamic> j) => Job(
    id: j['id'],
    video: VideoInfo.restore(Map<String, dynamic>.from(j['video'])),
    part: Part.fromJson(Map<String, dynamic>.from(j['part'])),
    height: j['height'],
    downloadVideo: j['downloadVideo'] == true,
    downloadAudio: j['downloadAudio'] == true,
    downloadDanmaku: j['downloadDanmaku'] == true,
    downloadSubtitles: j['downloadSubtitles'] == true,
    downloadCover: j['downloadCover'] == true,
    preferences: Map<String, dynamic>.from(j['preferences'] as Map? ?? {}),
    resolvedQuality: j['resolvedQuality']?.toString() ?? '',
    resolvedCodec: j['resolvedCodec']?.toString() ?? '',
    resolvedAudio: j['resolvedAudio']?.toString() ?? '',
    exportedPath: j['exportedPath']?.toString() ?? '',
    state: j['state'] == 'running' ? 'paused' : j['state'],
    stage: j['stage'] ?? '',
    progress:
        j['state'] == 'partial' &&
            ((j['progress'] as num?)?.toDouble() ?? 0) >= 1
        ? .99
        : (j['progress'] as num?)?.toDouble() ?? 0,
    errors: [
      ...List<String>.from(j['errors'] ?? []),
      if (j['state'] == 'running')
        '上次进程退出，已保留任务和临时文件（阶段：${j['stage'] ?? '未知'}）',
    ],
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'video': video.toJson(),
    'part': part.toJson(),
    'height': height,
    'downloadVideo': downloadVideo,
    'downloadAudio': downloadAudio,
    'downloadDanmaku': downloadDanmaku,
    'downloadSubtitles': downloadSubtitles,
    'downloadCover': downloadCover,
    'preferences': preferences,
    'resolvedQuality': resolvedQuality,
    'resolvedCodec': resolvedCodec,
    'resolvedAudio': resolvedAudio,
    'exportedPath': exportedPath,
    'state': state,
    'stage': stage,
    'progress': progress,
    'errors': errors,
  };
  String get name =>
      '${safeName(video.title)} · P${part.index} ${safeName(part.title)}';
}

abstract interface class MediaMuxer {
  Future<void> mux(File video, File? audio, File output);
}

class NativeMuxer implements MediaMuxer {
  static const channel = MethodChannel('io.danmasnag/media');
  static Future<void> ffmpeg(List<String> args, File output) async {
    final full = [
      '-hide_banner',
      '-loglevel',
      'error',
      '-nostdin',
      '-y',
      ...args,
      output.path,
    ];
    if (Platform.isAndroid) {
      await channel.invokeMethod<void>('ffmpeg', {'args': full});
    } else {
      final bundled = path.join(
        path.dirname(Platform.resolvedExecutable),
        'ffmpeg.exe',
      );
      final exe = Platform.isWindows && File(bundled).existsSync()
          ? bundled
          : 'ffmpeg';
      final result = await Process.run(exe, full);
      if (result.exitCode != 0) throw const ApiFailure('媒体封装失败，原始轨道已保留');
    }
    if (!await output.exists() || await output.length() == 0)
      throw const ApiFailure('封装未生成有效文件');
  }

  @override
  Future<void> mux(File video, File? audio, File output) async {
    if (Platform.isAndroid) {
      await channel.invokeMethod<void>('mux', {
        'video': video.path,
        'audio': audio?.path,
        'output': output.path,
      });
      if (!await output.exists() || await output.length() == 0)
        throw const ApiFailure('合并未生成有效文件');
      return;
    }
    await ffmpeg([
      '-i',
      video.path,
      if (audio != null) ...['-i', audio.path],
      '-map',
      '0:v:0',
      if (audio != null) ...['-map', '1:a:0'],
      '-c',
      'copy',
      '-movflags',
      '+faststart',
    ], output);
  }

  static Future<void> legacy(List<File> files, File output) async {
    final List<String> inputs;
    if (files.length == 1) {
      inputs = ['-i', files.first.path];
    } else {
      final listing = File(path.join(files.first.parent.path, 'concat.txt'));
      await listing.writeAsString(
        files.map((f) => "file '${path.basename(f.path)}'").join('\n'),
      );
      inputs = ['-f', 'concat', '-safe', '1', '-i', listing.path];
    }
    final base = [...inputs, '-map', '0:v:0', '-map', '0:a:0?'];
    try {
      await ffmpeg([...base, '-c', 'copy', '-movflags', '+faststart'], output);
    } catch (_) {
      // Legacy formats which cannot fit MP4 are transcoded using LGPL codecs.
      if (await output.exists()) await output.delete();
      await ffmpeg([
        ...base,
        '-c:v',
        'mpeg4',
        '-q:v',
        '3',
        '-c:a',
        'aac',
        '-movflags',
        '+faststart',
      ], output);
    }
  }
}

class JobQueue extends ChangeNotifier {
  final Directory root;
  final BiliApi api;
  final MediaMuxer muxer;
  final List<Job> items = [];
  CancelToken? _token;
  Job? _active;
  bool _disposed = false;
  int completedBatch = 0;
  final Set<String> _batch = {};
  bool _batchInterrupted = false;
  Future<void> _saving = Future.value();
  JobQueue(this.root, this.api, this.muxer);
  Directory jobDir(Job j) => Directory(path.join(root.path, 'jobs', j.id));
  Directory outputDir(Job j) => Directory(path.join(jobDir(j).path, 'output'));
  File get _journal => File(path.join(root.path, 'jobs.json'));
  bool get busy => _active != null;
  Future<void> load() async {
    await root.create(recursive: true);
    final f = _journal;
    if (await f.exists()) {
      final j = jsonDecode(await f.readAsString()) as List;
      final restored = j
          .map((e) => Job.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      if (restored.any((item) => !_safeId(item.id)) ||
          restored.map((item) => item.id).toSet().length != restored.length)
        throw const FormatException('任务记录包含无效标识');
      items.addAll(restored);
      for (final item in items) {
        if (item.state == 'queued') item.state = 'paused';
      }
    }
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> persist() {
    final snapshot = jsonEncode(items.map((j) => j.toJson()).toList());
    _saving = _saving.catchError((_) {}).then((_) async {
      final tmp = File('${_journal.path}.tmp');
      await tmp.writeAsString(snapshot, flush: true);
      await tmp.rename(_journal.path);
    });
    return _saving;
  }

  bool _safeId(String id) => RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id);
  Future<void> add(List<Job> jobs) async {
    // Validate the whole batch before changing the queue.
    if (jobs.any((job) => job.video.restricted || !_safeId(job.id)))
      throw const ApiFailure('存在未开放下载或无效的任务');
    for (final job in jobs) {
      if (!items.any((j) => j.id == job.id)) {
        items.add(job);
        _batch.add(job.id);
      }
    }
    await persist();
    _notify();
    unawaited(_pump());
  }

  Future<void> pause(Job j) async {
    if (j == _active) {
      j.state = 'paused';
      _batchInterrupted = true;
      _token?.cancel();
    } else if (j.state == 'queued') {
      j.state = 'paused';
      _batchInterrupted = true;
    }
    await persist();
    _notify();
  }

  Future<void> retry(Job j) async {
    if (j == _active ||
        !items.contains(j) ||
        !{'paused', 'failed', 'partial'}.contains(j.state))
      return;
    if (j.video.restricted) throw const ApiFailure('该视频未开放下载');
    j.state = 'queued';
    _batch.add(j.id);
    j.errors = [];
    await persist();
    _notify();
    unawaited(_pump());
  }

  Future<void> remove(Job j) async {
    if (j == _active || !items.contains(j)) return;
    if (_batch.contains(j.id)) _batchInterrupted = true;
    items.remove(j);
    await persist();
    final dir = jobDir(j);
    if (await dir.exists()) await dir.delete(recursive: true);
    _notify();
  }

  Future<void> _pump() async {
    if (_active != null || _disposed) return;
    final pending = items.where((j) => j.state == 'queued');
    if (pending.isEmpty) return;
    final j = pending.first;
    _active = j;
    _token = CancelToken();
    j.state = 'running';
    j.errors = [];
    try {
      await persist();
      _notify();
      await _run(j, _token!);
      if (j.state == 'running' &&
          j.errors.isEmpty &&
          j.preferences['defaultDirectory'] == true &&
          j.exportedPath.isEmpty) {
        j.stage = '导出文件';
        _notify();
        try {
          j.exportedPath = await exportJob(j, outputDir(j), j.preferences);
        } catch (e) {
          j.errors.add('导出：${_cleanError(e)}');
        }
      }
      if (j.state == 'running') j.state = j.errors.isEmpty ? 'done' : 'partial';
    } catch (e) {
      if (j.state != 'paused') {
        j.state = 'failed';
        j.errors.add(_cleanError(e));
      }
    } finally {
      if (j.state == 'done') j.progress = 1;
      _active = null;
      _token = null;
      try {
        await persist();
      } catch (_) {
        _batchInterrupted = true;
        j.errors.add('任务记录保存失败，请检查存储空间');
        if (j.state == 'done') j.state = 'partial';
      } finally {
        if (_batch.isNotEmpty &&
            !items.any((j) => j.state == 'queued' || j.state == 'running')) {
          final group = items.where((j) => _batch.contains(j.id)).toList();
          if (!_batchInterrupted &&
              group.isNotEmpty &&
              group.every((j) => j.state == 'done'))
            completedBatch++;
          _batch.clear();
          _batchInterrupted = false;
        }
        _notify();
        unawaited(_pump());
      }
    }
  }

  String _cleanError(Object e) {
    if (e is DioException)
      return e.type == DioExceptionType.cancel
          ? '已暂停'
          : e.response != null
          ? '请求失败（HTTP ${e.response?.statusCode}）'
          : '网络连接失败，请检查网络';
    if (e is ApiFailure) return e.message;
    if (e is PlatformException) return e.message ?? '系统媒体处理失败';
    return e.toString().split('\n').first;
  }

  Future<void> _run(Job j, CancelToken token) async {
    final out = outputDir(j);
    await out.create(recursive: true);
    final tmp = Directory(path.join(jobDir(j).path, 'tracks'));
    await tmp.create(recursive: true);
    final steps = <String, Future<void> Function()>{};
    int n = 0;
    int lastUpdate = 0;
    void update(double? value) {
      if (value == null || steps.isEmpty) return;
      j.progress = (n + value.clamp(0.0, 1.0)) / steps.length;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - lastUpdate > 150 || value == 1) {
        lastUpdate = now;
        _notify();
      }
    }

    void check() {
      if (token.isCancelled) throw const ApiFailure('已暂停');
    }

    final transfer = Transfer(api.dio);
    Future<void> fetchCandidates(
      List<Uri> candidates,
      File target,
      void Function(double?) onProgress,
      String key,
    ) async {
      Object? last;
      for (final uri in candidates.where(trustedMedia)) {
        check();
        try {
          await transfer.fetch(uri, target, token, onProgress, assetKey: key);
          return;
        } catch (e) {
          check();
          last = e;
        }
      }
      throw last ?? const ApiFailure('服务未返回受支持的资源地址');
    }

    if (j.downloadVideo || j.downloadAudio)
      steps['音视频'] = () async {
        final target = File(path.join(out.path, 'video.mp4')),
            audioOut = File(path.join(out.path, 'audio.m4a'));
        if ((!j.downloadVideo ||
                await target.exists() ||
                await File(path.join(out.path, '.legacy-done')).exists()) &&
            (!j.downloadAudio || await audioOut.exists()))
          return;
        final plan = await api.media(
          j.video,
          j.part,
          token: token,
          height: j.height,
        );
        check();
        final v = plan.chooseVideo(
              j.height,
              codec: j.preferences['codec']?.toString() ?? 'avc',
              supported: const {'avc', 'hevc', 'av1'},
            ),
            a = plan.chooseAudio(
              (j.preferences['audioQuality'] as int?) ?? 30280,
            );
        j.resolvedQuality = v == null ? '' : qualityLabel(v.qualityHeight);
        j.resolvedCodec = v == null ? '' : codecLabel(v.family);
        j.resolvedAudio = a == null
            ? ''
            : (audioQualities[a.id]?.split(' · ').first ?? 'AAC');
        if (j.downloadVideo && v == null) {
          if (plan.segments.isEmpty) {
            if (j.downloadAudio && a != null && !await audioOut.exists()) {
              j.stage = '下载独立音轨';
              await persist();
              _notify();
              final file = File(path.join(tmp.path, 'a_${a.id}.m4s'));
              await fetchCandidates(
                a.playUrls,
                file,
                update,
                '${j.part.cid}/a/${a.id}',
              );
              check();
              await file.copy(audioOut.path);
            }
            throw ApiFailure(plan.videoFailure);
          }
          final isFlv = plan.format.toLowerCase().contains('flv');
          final ext = isFlv ? 'flv' : 'mp4';
          final segments = <File>[];
          for (var i = 0; i < plan.segments.length; i++) {
            check();
            final f = File(path.join(tmp.path, 'segment_${i + 1}.$ext'));
            await fetchCandidates(
              [
                plan.segments[i],
                if (i < plan.segmentBackups.length) ...plan.segmentBackups[i],
              ],
              f,
              (v) => update(
                v == null ? null : (i + v) / plan.segments.length * .8,
              ),
              '${j.part.cid}/legacy/$i/$ext',
            );
            segments.add(f);
          }
          check();
          if (isFlv && j.preferences['convertFlv'] != true) {
            for (var i = 0; i < segments.length; i++)
              await segments[i].copy(
                path.join(
                  out.path,
                  segments.length == 1 ? 'video.flv' : 'video_${i + 1}.flv',
                ),
              );
            await File(
              path.join(out.path, '.legacy-done'),
            ).writeAsString('done');
          } else {
            final staging = File(path.join(tmp.path, 'legacy.mp4'));
            if (segments.length == 1 && !isFlv)
              await segments.first.copy(staging.path);
            else {
              try {
                await NativeMuxer.legacy(segments, staging);
              } catch (_) {
                for (var i = 0; i < segments.length; i++)
                  await segments[i].copy(
                    path.join(out.path, '原始分段_${i + 1}.$ext'),
                  );
                rethrow;
              }
            }
            check();
            await staging.rename(target.path);
            for (var i = 0; i < segments.length; i++) {
              final raw = File(path.join(out.path, '原始分段_${i + 1}.$ext'));
              if (await raw.exists()) await raw.delete();
            }
          }
          if (j.downloadAudio) throw const ApiFailure('这条资源没有独立音轨');
          return;
        }
        if (a == null && j.downloadAudio) throw const ApiFailure('暂无可用 AAC 音轨');
        File? af;
        if (a != null) {
          j.stage = '下载音轨';
          await persist();
          _notify();
          af = File(path.join(tmp.path, 'a_${a.id}.m4s'));
          await fetchCandidates(
            a.playUrls,
            af,
            (p) => update(p == null ? null : p * (j.downloadVideo ? 0.2 : 1)),
            '${j.part.cid}/a/${a.id}',
          );
          check();
          if (j.downloadAudio && !await audioOut.exists())
            await af.copy(audioOut.path);
        }
        if (j.downloadVideo && !await target.exists()) {
          j.stage = '下载视频';
          await persist();
          _notify();
          final vf = File(
            path.join(tmp.path, 'v_${v!.id}_${v.height}_${v.family}.m4s'),
          );
          await fetchCandidates(
            v.playUrls,
            vf,
            (p) => update(p == null ? null : 0.2 + p * 0.7),
            '${j.part.cid}/v/${v.id}/${v.codec}',
          );
          check();
          j.stage = '合并音视频';
          await persist();
          _notify();
          final staging = File(path.join(tmp.path, 'merged.mp4'));
          if (await staging.exists()) await staging.delete();
          try {
            await muxer.mux(vf, af, staging);
          } catch (_) {
            await vf.copy(path.join(out.path, '原始视频.m4s'));
            if (af != null) await af.copy(path.join(out.path, '原始音频.m4s'));
            rethrow;
          }
          check();
          await staging.rename(target.path);
          for (final name in ['原始视频.m4s', '原始音频.m4s']) {
            final original = File(path.join(out.path, name));
            if (await original.exists()) await original.delete();
          }
        }
      };
    if (j.downloadCover)
      steps['封面'] = () async {
        final file = File(path.join(out.path, 'cover.jpg'));
        if (await file.exists()) return;
        var u = j.video.cover;
        if (u.startsWith('//')) u = 'https:$u';
        if (u.startsWith('http://')) u = u.replaceFirst('http://', 'https://');
        await transfer.fetch(
          Uri.parse(u),
          file,
          token,
          update,
          assetKey: '${j.video.bvid}-cover',
        );
      };
    if (j.downloadDanmaku)
      steps['弹幕'] = () async {
        final xml = File(path.join(out.path, 'danmaku.xml')),
            ass = File(path.join(out.path, 'danmaku.ass'));
        if (await xml.exists() && await ass.exists()) return;
        final parts = max(1, (j.part.duration / danmakuSegmentSeconds).ceil());
        final all = <Danmaku>[], seen = <int>{};
        final pb = Directory(path.join(out.path, 'danmaku-pb'));
        await pb.create(recursive: true);
        for (int i = 1; i <= parts; i++) {
          check();
          j.stage = '弹幕 $i/$parts';
          _notify();
          final f = File(path.join(pb.path, '$i.pb'));
          final bytes = await f.exists()
              ? await f.readAsBytes()
              : await api.danmaku(j.part, i, token: token);
          final decoded = decodeDanmaku(bytes);
          if (!await f.exists()) await f.writeAsBytes(bytes, flush: true);
          update(i / parts);
          for (final d in decoded) {
            if (d.id == 0 || seen.add(d.id)) all.add(d);
          }
        }
        all.sort((a, b) => a.progress.compareTo(b.progress));
        await xml.writeAsString(danmakuXml(all, j.part.cid), flush: true);
        await ass.writeAsString(danmakuAss(all), flush: true);
      };
    if (j.downloadSubtitles)
      steps['字幕'] = () async {
        final subs = await api.subtitles(j.video, j.part, token: token);
        final folder = Directory(path.join(out.path, 'subtitles'));
        await folder.create(recursive: true);
        if (subs.isEmpty) {
          await File(
            path.join(folder.path, '无字幕.txt'),
          ).writeAsString('当前视频没有返回字幕轨道。');
          return;
        }
        for (final s in subs) {
          check();
          final stem = safeName('${s.language}-${s.id}');
          final raw = await api.bytes(s.url, token: token);
          final obj = jsonDecode(utf8.decode(raw));
          if (obj is! Map || obj['body'] is! List)
            throw const ApiFailure('字幕格式异常');
          final rows = obj['body'] as List;
          await File(path.join(folder.path, '$stem.json')).writeAsBytes(raw);
          await File(
            path.join(folder.path, '$stem.srt'),
          ).writeAsString(subtitleText(rows));
          await File(
            path.join(folder.path, '$stem.vtt'),
          ).writeAsString(subtitleText(rows, vtt: true));
        }
      };
    for (final step in steps.entries) {
      check();
      j.stage = step.key;
      j.progress = n / steps.length;
      _notify();
      await persist();
      try {
        await step.value();
        n++;
      } catch (e) {
        check();
        j.errors.add('${step.key}：${_cleanError(e)}');
      }
      j.progress = n / steps.length;
      _notify();
      await persist();
    }
    check();
    await File(path.join(out.path, 'info.json')).writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'video': j.video.toJson(),
        'part': j.part.toJson(),
        'errors': j.errors,
        'quality': j.resolvedQuality,
        'codec': j.resolvedCodec,
        'audioQuality': j.resolvedAudio,
        'savedAt': DateTime.now().toIso8601String(),
      }),
      flush: true,
    );
    if (j.errors.isNotEmpty &&
        j.errors.length == steps.length &&
        !await out.list().any(
          (f) => f is File && path.basename(f.path).startsWith('原始'),
        ))
      throw const ApiFailure('各项任务均未完成，可重试');
    if (j.errors.isEmpty && await tmp.exists())
      await tmp.delete(recursive: true);
  }

  @override
  void dispose() {
    _disposed = true;
    _token?.cancel();
    super.dispose();
  }
}
