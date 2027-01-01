// Run using the pinned Dart SDK; the media fixtures are generated locally
// from color and silence. No account credentials or remote media are used.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../lib/models_new/video/video_detail/rights.dart';
import '../lib/services/download/cache_mp4_guard.dart';

int checks = 0;
void check(bool value, String label) {
  if (!value) throw StateError(label);
  checks++;
  stdout.writeln('PASS $label');
}

void reject(File file, String label) {
  var rejected = false;
  try {
    CacheMp4Guard.inspect(file);
  } on CacheExportException {
    rejected = true;
  }
  check(rejected, label);
}

Future<void> cmd(String executable, List<String> args) async {
  final result = await Process.run(executable, args);
  if (result.exitCode != 0) throw StateError('$executable: ${result.stderr}');
}

Future<Set<String>> streams(File file) async {
  final result = await Process.run('ffprobe', [
    '-v',
    'error',
    '-show_entries',
    'stream=codec_type',
    '-of',
    'json',
    file.path,
  ]);
  if (result.exitCode != 0) throw StateError('ffprobe failed');
  return ((jsonDecode(result.stdout)['streams'] as List).map(
    (x) => x['codec_type'] as String,
  )).toSet();
}

Future<void> main(List<String> args) async {
  final directory = await Directory.systemTemp.createTemp(
    'cache-export-check-',
  );
  try {
    final video = File('${directory.path}/video.mp4');
    final audio = File('${directory.path}/audio.m4a');
    final combined = File('${directory.path}/combined.mp4');
    final mkv = File('${directory.path}/combined.mkv');
    await cmd('ffmpeg', [
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
      '-f',
      'lavfi',
      '-i',
      'color=c=green:s=90x160:r=10:d=1',
      '-an',
      '-c:v',
      'libx264',
      '-pix_fmt',
      'yuv420p',
      '-movflags',
      'frag_keyframe+empty_moov',
      video.path,
    ]);
    await cmd('ffmpeg', [
      '-hide_banner',
      '-loglevel',
      'error',
      '-y',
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
      audio.path,
    ]);
    final originalVideo = await video.readAsBytes();
    final originalAudio = await audio.readAsBytes();
    final infoV = CacheMp4Guard.inspect(video);
    check(infoV.video && !infoV.audio, 'fragmented portrait video');
    final infoA = CacheMp4Guard.inspect(audio);
    check(!infoA.video && infoA.audio, 'fragmented AAC');
    final base = [
      '-hide_banner',
      '-loglevel',
      'error',
      '-nostdin',
      '-y',
      '-protocol_whitelist',
      'file,pipe',
      '-i',
      video.path,
      '-protocol_whitelist',
      'file,pipe',
      '-i',
      audio.path,
      '-map',
      '0:v:0',
      '-map',
      '1:a:0',
      '-c',
      'copy',
    ];
    await cmd('ffmpeg', [...base, '-movflags', '+faststart', combined.path]);
    await cmd('ffmpeg', [...base, mkv.path]);
    final info = CacheMp4Guard.inspect(combined);
    check(info.video && info.audio, 'MP4 combined container');
    check(
      (await streams(combined)).containsAll(['video', 'audio']),
      'MP4 tracks via ffprobe',
    );
    check(
      (await streams(mkv)).containsAll(['video', 'audio']),
      'MKV tracks via ffprobe',
    );
    check(
      originalVideo.toString() == (await video.readAsBytes()).toString(),
      'video unchanged',
    );
    check(
      originalAudio.toString() == (await audio.readAsBytes()).toString(),
      'audio unchanged',
    );

    final bad = File('${directory.path}/bad.mp4');
    await bad.writeAsBytes([...originalVideo, 0, 0, 0, 8, ...'pssh'.codeUnits]);
    reject(bad, 'protected metadata rejected');
    final encryptedSample = Uint8List.fromList(originalVideo);
    final marker = 'avc1'.codeUnits;
    // Locate the avc1 sample entry by matching the tag after a box size.
    var found = false;
    for (var i = 4; i < encryptedSample.length - 4; i++) {
      if (List.generate(4, (j) => encryptedSample[i + j]).toString() ==
          marker.toString()) {
        final size = ByteData.sublistView(
          encryptedSample,
          i - 4,
          i,
        ).getUint32(0);
        if (size >= 86 && size <= encryptedSample.length - i + 4) {
          encryptedSample.setRange(i, i + 4, 'encv'.codeUnits);
          found = true;
          break;
        }
      }
    }
    check(found, 'synthetic protected sample entry fixture');
    await bad.writeAsBytes(encryptedSample);
    reject(bad, 'encrypted sample entry rejected');
    await bad.writeAsBytes(originalVideo.sublist(0, originalVideo.length - 50));
    reject(bad, 'truncated video rejected');
    await bad.writeAsBytes([]);
    reject(bad, 'empty media rejected');

    check(
      Rights.fromJson({'download': 1, 'pay': 0}).allowsLocalExport,
      'explicit download allowed',
    );
    check(
      !Rights.fromJson({'download': 0}).allowsLocalExport,
      'download prohibited',
    );
    check(
      !Rights.fromJson({'download': 1, 'ugc_pay': 1}).allowsLocalExport,
      'paid video blocked',
    );
    check(
      !Rights.fromJson({'download': 1, 'is_drm': true}).allowsLocalExport,
      'DRM flag blocked',
    );
    check(!Rights.fromJson({}).allowsLocalExport, 'missing permission blocked');
    stdout.writeln('OK ($checks checks)');
  } finally {
    await directory.delete(recursive: true);
  }
}
