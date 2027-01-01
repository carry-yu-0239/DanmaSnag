// SPDX-License-Identifier: GPL-3.0-only
// Subtitle conversion adapted from PiliPlus SubtitleUtils; segment duration from DmUtils.
import 'dart:convert';

const danmakuSegmentSeconds = 360;
String timecode(num seconds, {bool vtt = false}) {
  final ms = (seconds * 1000).round().clamp(0, 864000000);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(ms ~/ 3600000)}:${two(ms ~/ 60000 % 60)}:${two(ms ~/ 1000 % 60)}${vtt ? '.' : ','}${(ms % 1000).toString().padLeft(3, '0')}';
}

String subtitleText(List entries, {bool vtt = false}) {
  final b = StringBuffer(vtt ? 'WEBVTT\n\n' : '');
  int i = 0;
  for (final e in entries) {
    if (e is! Map ||
        e['from'] is! num ||
        e['to'] is! num ||
        e['to'] < e['from'])
      continue;
    if (!vtt) b.writeln(++i);
    b.writeln(
      '${timecode(e['from'], vtt: vtt)} --> ${timecode(e['to'], vtt: vtt)}',
    );
    b.writeln(e['content']?.toString().trim() ?? '');
    b.writeln();
  }
  return b.toString();
}

class Danmaku {
  int id = 0,
      progress = 0,
      mode = 1,
      font = 25,
      color = 0xffffff,
      ctime = 0,
      pool = 0;
  String text = '', mid = '';
}

class _Reader {
  final List<int> bytes;
  int i = 0;
  _Reader(this.bytes);
  int varint() {
    int n = 0;
    for (int shift = 0; shift < 70; shift += 7) {
      if (i >= bytes.length) throw const FormatException('截断的 protobuf');
      final b = bytes[i++];
      n |= (b & 127) << shift;
      if (b < 128) return n;
    }
    throw const FormatException('非法 varint');
  }

  List<int> blob() {
    final n = varint();
    if (n < 0 || i + n > bytes.length)
      throw const FormatException('截断的 protobuf');
    final v = bytes.sublist(i, i + n);
    i += n;
    return v;
  }

  void skip(int kind) {
    switch (kind) {
      case 0:
        varint();
      case 1:
        i += 8;
      case 2:
        blob();
      case 5:
        i += 4;
      default:
        throw const FormatException('未知 wire type');
    }
    if (i > bytes.length) throw const FormatException('截断的 protobuf');
  }
}

List<Danmaku> decodeDanmaku(List<int> bytes) {
  final r = _Reader(bytes), out = <Danmaku>[];
  while (r.i < bytes.length) {
    final tag = r.varint();
    if (tag == 10) {
      final e = _Reader(r.blob()), d = Danmaku();
      while (e.i < e.bytes.length) {
        final t = e.varint(), f = t >> 3, k = t & 7;
        if (k == 0) {
          final v = e.varint();
          switch (f) {
            case 1:
              d.id = v;
            case 2:
              d.progress = v;
            case 3:
              d.mode = v;
            case 4:
              d.font = v;
            case 5:
              d.color = v;
            case 8:
              d.ctime = v;
            case 11:
              d.pool = v;
          }
        } else if (k == 2 && (f == 6 || f == 7)) {
          final s = utf8.decode(e.blob(), allowMalformed: true);
          if (f == 6) {
            d.mid = s;
          } else {
            d.text = s;
          }
        } else {
          e.skip(k);
        }
      }
      out.add(d);
    } else {
      r.skip(tag & 7);
    }
  }
  return out;
}

String xmlEscape(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;')
    .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]'), '');
String danmakuXml(List<Danmaku> list, int cid) {
  final b = StringBuffer(
    '<?xml version="1.0" encoding="UTF-8"?>\n<i><chatid>$cid</chatid>\n',
  );
  for (final d in list) {
    b.writeln(
      '<d p="${d.progress / 1000},${d.mode},${d.font},${d.color},${d.ctime},${d.pool},${xmlEscape(d.mid)},${d.id}">${xmlEscape(d.text)}</d>',
    );
  }
  return '${b.toString()}</i>\n';
}

String _assTime(int ms) {
  final n = ms < 0 ? 0 : ms ~/ 10;
  String z(int v) => v.toString().padLeft(2, '0');
  return '${n ~/ 360000}:${z(n ~/ 6000 % 60)}:${z(n ~/ 100 % 60)}.${z(n % 100)}';
}

String danmakuAss(List<Danmaku> list) {
  final b = StringBuffer(
    '[Script Info]\nScriptType: v4.00+\nPlayResX: 1920\nPlayResY: 1080\nWrapStyle: 2\n\n[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\nStyle: Default,Arial,42,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,0,7,0,0,0,1\n\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n',
  );
  final stable = [...list]..sort((a, b) => a.progress.compareTo(b.progress));
  final laneEnds = List<int>.filled(16, 0);
  for (final d in stable) {
    if (![1, 4, 5, 6].contains(d.mode) || d.text.isEmpty) continue;
    final cs = d.color & 0xffffff,
        hex = ((cs & 255) << 16 | (cs & 0xff00) | (cs >> 16))
            .toRadixString(16)
            .padLeft(6, '0');
    final txt = d.text
        .replaceAll(RegExp(r'[{}\\]'), '')
        .replaceAll(RegExp(r'[\r\n]+'), ' ');
    final pos = d.mode == 5
        ? '\\an8\\pos(960,48)'
        : d.mode == 4
        ? '\\an2\\pos(960,1030)'
        : null;
    final duration = pos == null ? 8000 : 4000;
    int lane = laneEnds.indexWhere((e) => e <= d.progress);
    if (lane < 0) {
      lane = laneEnds.indexOf(laneEnds.reduce((a, b) => a < b ? a : b));
    }
    final y = 45 + lane * 58;
    laneEnds[lane] = d.progress + duration;
    final extent = txt.runes.length * 44;
    final motion =
        pos ??
        (d.mode == 6
            ? '\\move(-$extent,$y,1920,$y)'
            : '\\move(1920,$y,-$extent,$y)');
    b.writeln(
      'Dialogue: 0,${_assTime(d.progress)},${_assTime(d.progress + duration)},Default,,0,0,0,,{\\c&H$hex&$motion}$txt',
    );
  }
  return b.toString();
}

String safeName(String text) {
  var s = text
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
      .trim()
      .replaceAll(RegExp(r'[. ]+$'), '');
  if (s.isEmpty) s = 'untitled';
  if (RegExp(
    r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)',
    caseSensitive: false,
  ).hasMatch(s))
    s = '_$s';
  return String.fromCharCodes(s.runes.take(75));
}
