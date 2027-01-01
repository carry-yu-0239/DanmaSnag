import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/services/download/cache_mp4_guard.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:path/path.dart' as p;
import 'package:saver_gallery/saver_gallery.dart';

/// Export operates on the upstream completed cache only; it never requests
/// stream URLs, fetches media, alters the downloader or modifies the inputs.
abstract final class CacheExport {
  static const _channel = MethodChannel('danmasnag/cache_export');
  static final Set<String> _running = {};

  static bool get supported =>
      Platform.isAndroid ||
      Platform.isWindows ||
      Platform.isLinux ||
      Platform.isMacOS;

  static bool available(BiliDownloadEntryInfo entry) =>
      supported &&
      entry.isCompleted &&
      !entry.audioOnly &&
      entry.ep == null &&
      entry.seasonId == null &&
      entry.pageData != null;

  static bool get supportsMkv => !Platform.isAndroid && supported;

  static String safeName(String name, int cid) {
    var safe = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_').trim();
    safe = safe.replaceFirst(RegExp(r'[. ]+$'), '');
    if (safe.isEmpty ||
        RegExp(
          r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$',
          caseSensitive: false,
        ).hasMatch(safe)) {
      safe = '视频';
    }
    final chars = safe.runes.take(80);
    return '${String.fromCharCodes(chars)}_$cid';
  }

  static Future<String?> export(
    BiliDownloadEntryInfo entry, {
    bool mkv = false,
  }) async {
    if (!available(entry) || (mkv && !supportsMkv)) {
      throw const CacheExportException('此缓存或导出格式暂不支持');
    }
    final key = entry.entryDirPath;
    if (!_running.add(key)) throw const CacheExportException('正在导出这条缓存');
    Directory? temp;
    try {
      if (entry.localExportAllowed == false) {
        throw const CacheExportException('当前资源未开放本地导出');
      }
      if (entry.localExportAllowed == null) {
        // Existing caches may predate the permission marker. Only check the
        // ordinary upstream video metadata; no play URL or alternative route.
        final detail = (await VideoHttp.videoIntro(bvid: entry.bvid))
            .dataOrNull;
        if (detail == null) {
          throw const CacheExportException('暂时无法确认缓存的导出权限，请稍后重试');
        }
        if (detail.rights?.allowsLocalExport != true ||
            detail.isUpowerExclusive == true ||
            detail.aid != entry.avid ||
            !(detail.pages?.any((page) => page.cid == entry.cid) ?? false)) {
          throw const CacheExportException('当前资源未开放本地导出');
        }
      }
      final tag = entry.typeTag;
      if (tag == null || !RegExp(r'^\d+$').hasMatch(tag)) {
        throw const CacheExportException('缓存目录记录不完整');
      }
      final root = await Directory(downloadPath).resolveSymbolicLinks();
      final parent = await Directory(entry.entryDirPath).resolveSymbolicLinks();
      final dir = await Directory(p.join(parent, tag)).resolveSymbolicLinks();
      if (!p.isWithin(root, parent) || !p.isWithin(parent, dir)) {
        throw const CacheExportException('缓存目录不合法');
      }

      Future<File> localFile(String name) async {
        final file = File(p.join(dir, name));
        if (!await file.exists() || await file.length() == 0) {
          throw const CacheExportException('缓存轨道缺失或未完成');
        }
        final resolved = await file.resolveSymbolicLinks();
        if (!p.isWithin(dir, resolved)) {
          throw const CacheExportException('缓存轨道路径不合法');
        }
        return File(resolved);
      }

      final indexFile = await localFile('index.json');
      if (await indexFile.length() > 1024 * 1024) {
        throw const CacheExportException('缓存索引异常');
      }
      final index = jsonDecode(await indexFile.readAsString());
      if (index is! Map) throw const CacheExportException('缓存索引异常');
      bool protected(Object? value) =>
          value != null &&
          value != false &&
          value != 0 &&
          value != '0' &&
          value != '';
      if ([
        'need_vip',
        'need_login',
        'marlin_token',
        'drm_type',
        'is_drm',
        'is_preview',
      ].any((key) => protected(index[key]))) {
        throw const CacheExportException('此缓存具有访问限制，不能导出');
      }

      late final File video;
      File? audio;
      if (entry.mediaType == 1) {
        final segments = index['segment_list'];
        if (segments is! List || segments.length != 1) {
          throw const CacheExportException('旧式分段缓存暂不支持导出');
        }
        video = await localFile(PathUtils.videoNameType1);
      } else if (entry.mediaType == 2) {
        final videos = index['video'];
        final audios = index['audio'];
        bool clearTracks(Object? tracks) =>
            tracks is List &&
            tracks.length == 1 &&
            tracks.single is Map &&
            tracks.single['dash_drm_type'] == 0;
        if (!clearTracks(videos) ||
            (entry.hasDashAudio && !clearTracks(audios)) ||
            (audios is List &&
                audios.isNotEmpty &&
                (!entry.hasDashAudio || !clearTracks(audios)))) {
          throw const CacheExportException('缓存轨道记录不完整或包含受保护轨道');
        }
        video = await localFile(PathUtils.videoNameType2);
        if (entry.hasDashAudio)
          audio = await localFile(PathUtils.audioNameType2);
      } else {
        throw const CacheExportException('未知缓存类型');
      }
      if (entry.totalBytes > 0 && await video.length() != entry.totalBytes) {
        throw const CacheExportException('视频缓存大小与完成记录不符');
      }
      final videoPath = video.path;
      final vi = await Isolate.run(
        () => CacheMp4Guard.inspect(File(videoPath)),
      );
      if (!vi.video) throw const CacheExportException('缓存中没有视频轨道');
      if (audio != null) {
        final audioPath = audio.path;
        final ai = await Isolate.run(
          () => CacheMp4Guard.inspect(File(audioPath)),
        );
        if (!ai.audio || ai.video)
          throw const CacheExportException('缓存中的独立音轨格式异常');
      }

      final name =
          '${safeName(entry.showTitle, entry.cid)}.${mkv ? 'mkv' : 'mp4'}';
      temp = await Directory(tmpDirPath).createTemp('danmasnag-export-');
      final output = File(p.join(temp.path, name));
      if (!mkv && audio == null && (entry.mediaType == 1 || vi.audio)) {
        // One already multiplexed ordinary MP4: direct byte-for-byte copy.
        await video.copy(output.path);
      } else if (Platform.isAndroid) {
        await _channel.invokeMethod<void>('mux', {
          'video': video.path,
          'audio': audio?.path,
          'output': output.path,
        });
      } else {
        final bundled = p.join(
          p.dirname(Platform.resolvedExecutable),
          Platform.isWindows ? 'ffmpeg.exe' : 'ffmpeg',
        );
        final executable = await File(bundled).exists() ? bundled : 'ffmpeg';
        final args = [
          '-hide_banner',
          '-loglevel',
          'error',
          '-nostdin',
          '-y',
          '-protocol_whitelist',
          'file,pipe',
          '-i',
          video.path,
          if (audio != null) ...[
            '-protocol_whitelist',
            'file,pipe',
            '-i',
            audio.path,
          ],
          '-map',
          '0:v:0',
          '-map',
          audio != null ? '1:a:0' : '0:a:0?',
          '-c',
          'copy',
          if (!mkv) ...['-movflags', '+faststart'],
          output.path,
        ];
        ProcessResult result;
        try {
          result = await Process.run(executable, args);
        } on ProcessException {
          throw const CacheExportException(
            '未找到 FFmpeg，请使用内置 FFmpeg 的发行包或安装本机 FFmpeg',
          );
        }
        if (result.exitCode != 0) {
          throw const CacheExportException('媒体封装失败，原缓存未改变');
        }
      }

      if (!await output.exists() || await output.length() == 0) {
        throw const CacheExportException('没有生成有效的导出文件');
      }
      if (!mkv) {
        final outputPath = output.path;
        final info = await Isolate.run(
          () => CacheMp4Guard.inspect(File(outputPath)),
        );
        if (!info.video || ((audio != null || vi.audio) && !info.audio)) {
          throw const CacheExportException('导出文件缺少媒体轨道');
        }
      }
      if (Platform.isAndroid) {
        final result = await SaverGallery.saveFile(
          filePath: output.path,
          fileName: name,
          albumPath: 'Movies/DanmaSnag',
          skipIfExists: false,
        );
        if (!result.isSuccess)
          throw const CacheExportException('保存失败，请检查存储空间和媒体权限');
        return '已导出至 Movies/DanmaSnag/$name';
      }
      final target = await FilePicker.pickDirectory();
      if (target == null) return null;
      final targetParent = await Directory(target.toFilePath())
          .resolveSymbolicLinks();
      if (targetParent == root || p.isWithin(root, targetParent)) {
        throw const CacheExportException('请选择缓存目录之外的保存位置');
      }
      // Never truncate an existing file: use an exclusive reservation.
      File? destination;
      for (var i = 0; i < 1000; i++) {
        final fileName = i == 0
            ? name
            : '${p.basenameWithoutExtension(name)}_$i${p.extension(name)}';
        final file = File(p.join(targetParent, fileName));
        try {
          await file.create(exclusive: true);
          destination = file;
          break;
        } on PathExistsException {
          continue;
        }
      }
      if (destination == null) throw const CacheExportException('无法生成不重复的文件名');
      try {
        await output.openRead().pipe(destination.openWrite());
        if (await destination.length() != await output.length()) {
          throw const CacheExportException('保存不完整');
        }
      } catch (_) {
        try {
          await destination.delete();
        } catch (_) {}
        rethrow;
      }
      return '已导出：${destination.path}';
    } on PlatformException catch (error) {
      throw CacheExportException(error.message ?? '媒体封装失败，原缓存未改变');
    } finally {
      _running.remove(key);
      if (temp != null) {
        try {
          await temp.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  static Future<void> showExport(
    BiliDownloadEntryInfo entry, {
    bool mkv = false,
  }) async {
    SmartDialog.showLoading(msg: '正在封装本地缓存…');
    try {
      final message = await export(entry, mkv: mkv);
      SmartDialog.dismiss();
      SmartDialog.showToast(message ?? '已取消导出');
    } catch (e) {
      SmartDialog.dismiss();
      SmartDialog.showToast(
        e is CacheExportException ? e.message : '导出失败，原缓存未改变',
      );
    }
  }
}
