// SPDX-License-Identifier: GPL-3.0-only
import 'dart:io';
import 'package:path/path.dart' as p;
import 'jobs.dart';
import 'preferences.dart';
import 'formats.dart';

Future<String> exportJob(
  Job j,
  Directory source,
  Map<String, dynamic> prefs, {
  String? directory,
}) async {
  final parts = renderName(
    prefs,
    j.video,
    j.part,
    quality: j.resolvedQuality,
    codec: j.resolvedCodec,
    audio: j.resolvedAudio,
  );
  final stem = parts.last, folders = parts.take(parts.length - 1).toList();
  if (Platform.isAndroid) {
    final root = directory ?? prefs['directory']?.toString() ?? '';
    final name = [
      if (root.isNotEmpty) safeName(root),
      ...folders,
      stem,
    ].join('/');
    final receipt = await NativeMuxer.channel.invokeMapMethod<String, dynamic>(
      'export',
      {'directory': source.path, 'name': name, 'stem': stem},
    );
    return '${receipt?['path'] ?? '下载/DanmaSnag/$name'} · ${receipt?['count'] ?? 0} 个文件';
  }
  final root = directory ?? prefs['directory']?.toString() ?? '';
  if (root.isEmpty) throw const FileSystemException('请选择默认下载目录');
  final parent = Directory(p.joinAll([root, ...folders]));
  await parent.create(recursive: true);
  var dest = Directory(p.join(parent.path, stem));
  var n = 1;
  while (await dest.exists()) {
    dest = Directory(p.join(parent.path, '$stem (${++n})'));
  }
  await dest.create();
  try {
    await for (final f in source.list(recursive: true, followLinks: false)) {
      if (f is! File ||
          p.basename(f.path).startsWith('.') ||
          f.path.endsWith('.part') ||
          f.path.endsWith('.resume.json'))
        continue;
      final rel = p.relative(f.path, from: source.path);
      final leaf = p.basename(rel);
      final mapped = p.dirname(rel) == '.'
          ? switch (p.basenameWithoutExtension(leaf)) {
              'video' || 'audio' => stem + p.extension(leaf),
              'cover' => '$stem.cover' + p.extension(leaf),
              'danmaku' => '$stem.danmaku' + p.extension(leaf),
              'info' => '$stem.info' + p.extension(leaf),
              _ => leaf,
            }
          : p.join(p.dirname(rel), leaf);
      final target = File(p.join(dest.path, mapped));
      await target.parent.create(recursive: true);
      await f.copy(target.path);
    }
    return dest.path;
  } catch (_) {
    await dest.delete(recursive: true);
    rethrow;
  }
}
