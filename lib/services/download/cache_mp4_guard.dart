import 'dart:io';
import 'dart:typed_data';

/// Inspection of the local ISO BMFF container only. No URLs, keys or decoding.
/// A cache with encryption metadata, unknown sample entries or malformed
/// structure is deliberately ineligible for export.
final class CacheMp4Info {
  const CacheMp4Info(this.video, this.audio);
  final bool video;
  final bool audio;
}

class CacheExportException implements Exception {
  const CacheExportException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract final class CacheMp4Guard {
  static const _encrypted = {
    'encv',
    'enca',
    'encs',
    'pssh',
    'sinf',
    'schm',
    'schi',
    'tenc',
    'senc',
    'saio',
    'saiz',
    'uuid',
    'drms',
    'drmi',
  };
  static const _containers = {
    'moov',
    'trak',
    'mdia',
    'minf',
    'stbl',
    'moof',
    'traf',
    'mvex',
  };
  static const _video = {
    'avc1',
    'avc3',
    'hvc1',
    'hev1',
    'av01',
    'vp09',
    'mp4v',
  };
  static const _audio = {'mp4a', 'ac-3', 'ec-3', 'Opus', 'fLaC', 'alac'};

  static CacheMp4Info inspect(File file) {
    final handle = file.openSync();
    var boxes = 0;
    var hasFtyp = false, hasMoov = false, hasMedia = false;
    var video = false, audio = false;
    Never malformed() => throw const CacheExportException('缓存的 MP4 结构不完整或不受支持');
    Uint8List read(int offset, int count) {
      handle.setPositionSync(offset);
      final bytes = handle.readSync(count);
      if (bytes.length != count) malformed();
      return bytes;
    }

    (int, int, String) header(int offset, int end) {
      if (end - offset < 8 || ++boxes > 1000000) malformed();
      final data = read(offset, 8);
      final tag = String.fromCharCodes(data.sublist(4));
      var size = ByteData.sublistView(data).getUint32(0);
      var headerSize = 8;
      if (size == 1) {
        if (end - offset < 16) malformed();
        size = ByteData.sublistView(read(offset + 8, 8)).getUint64(0);
        headerSize = 16;
      } else if (size == 0) {
        size = end - offset;
      }
      if (size < headerSize || size > end - offset) malformed();
      if (_encrypted.contains(tag)) {
        throw const CacheExportException('缓存包含加密或受保护的媒体标记，不能导出');
      }
      return (offset + headerSize, offset + size, tag);
    }

    void walk(int start, int end, int depth) {
      if (depth > 16) malformed();
      for (var pos = start; pos < end;) {
        final (body, stop, tag) = header(pos, end);
        if (depth == 0) {
          if (tag == 'ftyp') hasFtyp = true;
          if (tag == 'moov') hasMoov = true;
          if (tag == 'mdat' && stop > body) hasMedia = true;
        }
        if (_containers.contains(tag)) {
          walk(body, stop, depth + 1);
        } else if (tag == 'stsd') {
          if (stop - body < 8) malformed();
          final count = ByteData.sublistView(read(body + 4, 4)).getUint32(0);
          if (count == 0 || count > 128) malformed();
          var samplePos = body + 8;
          for (var i = 0; i < count; i++) {
            final (sampleBody, sampleEnd, sampleType) = header(samplePos, stop);
            if (_video.contains(sampleType)) {
              video = true;
              // ISO visual sample entry has 78 bytes of fixed fields.
              if (sampleEnd - sampleBody < 78) malformed();
              walk(sampleBody + 78, sampleEnd, depth + 1);
            } else if (_audio.contains(sampleType)) {
              audio = true;
              // The normal V0 audio sample entry is 28 bytes; QuickTime
              // extensions are intentionally unsupported in this cache path.
              if (sampleEnd - sampleBody < 28) malformed();
              final version = ByteData.sublistView(read(sampleBody + 8, 2))
                  .getUint16(0);
              final fixed = switch (version) {
                0 => 28,
                1 => 44,
                2 => 64,
                _ => -1,
              };
              if (fixed < 0 || sampleEnd - sampleBody < fixed) malformed();
              walk(sampleBody + fixed, sampleEnd, depth + 1);
            } else {
              throw const CacheExportException('缓存使用了暂不支持的媒体编码');
            }
            samplePos = sampleEnd;
          }
          if (samplePos != stop) malformed();
        }
        pos = stop;
      }
    }

    try {
      walk(0, handle.lengthSync(), 0);
      if (!hasFtyp || !hasMoov || !hasMedia || (!video && !audio)) malformed();
      return CacheMp4Info(video, audio);
    } finally {
      handle.closeSync();
    }
  }
}
