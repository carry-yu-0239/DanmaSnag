// SPDX-License-Identifier: GPL-3.0-only
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'formats.dart';
import 'models.dart';

const namingFields = [
  '序号',
  '视频章节',
  '视频标题',
  '分P标题',
  '视频分区',
  '音质',
  '画质',
  '视频编码',
  '视频发布时间',
  'avid',
  'bvid',
  'cid',
  'UP主ID',
  'UP主昵称',
];
const defaultTemplate = '{视频标题}/{视频章节}/{序号}-{分P标题}-{画质}-{视频编码}';
const heights = [2160, 1440, 1080, 720, 480, 360];
const codecs = {'avc': 'H.264 / AVC', 'hevc': 'H.265 / HEVC', 'av1': 'AV1'};
const audioQualities = {
  30280: '高质量 · 192 kb/s',
  30232: '标准 · 132 kb/s',
  30216: '省流 · 64 kb/s',
};
const scopes = {
  'none': '无',
  'selected': '解析选中项',
  'current': '解析当前页视频',
  'all': '解析所有视频',
};
const completionActions = {'none': '无', 'close': '关闭程序', 'shutdown': '关闭计算机'};

class Preferences extends ChangeNotifier {
  final Directory root;
  Preferences(this.root);
  final Map<String, dynamic> _data = {};
  Future<void> _writing = Future.value();
  static const defaults = <String, dynamic>{
    'theme': 'system',
    'dynamicColor': true,
    'seed': 0xff136638,
    'clipboard': false,
    'autoParse': false,
    'scope': 'current',
    'autoDownload': false,
    'completion': 'none',
    'codec': 'avc',
    'height': 1080,
    'audioQuality': 30280,
    'convertFlv': false,
    'defaultDirectory': false,
    'directory': '',
    'video': true,
    'audio': false,
    'danmaku': true,
    'subtitles': true,
    'cover': true,
    'template': defaultTemplate,
    'dateFormat': 'yyyy-MM-dd',
    'indexFormat': 'natural',
  };
  T get<T>(String key) {
    final value = _data[key];
    return (value is T ? value : defaults[key]) as T;
  }

  Future<void> load() async {
    final f = File(p.join(root.path, 'preferences.json'));
    if (await f.exists()) {
      final json = jsonDecode(await f.readAsString());
      if (json is! Map) throw const FormatException('设置文件格式错误');
      for (final k in defaults.keys) {
        if (json[k]?.runtimeType == defaults[k].runtimeType) _data[k] = json[k];
      }
    }
    for (final entry in <String, Iterable<Object>>{
      'theme': ['system', 'light', 'dark'],
      'seed': [
        0xff136638,
        0xff297c80,
        0xff6750a4,
        0xff3367ad,
        0xff66774a,
        0xffa74945,
      ],
      'codec': codecs.keys,
      'height': heights,
      'audioQuality': audioQualities.keys,
      'scope': scopes.keys,
      'completion': completionActions.keys,
      'dateFormat': ['yyyy-MM-dd', 'yyyyMMdd', 'yyyy-MM-dd_HHmm'],
      'indexFormat': ['natural', 'two', 'three'],
    }.entries) {
      if (!entry.value.contains(_data[entry.key])) _data.remove(entry.key);
    }
    // Never arm shutdown following an app restart.
    if (get<String>('completion') == 'shutdown') _data['completion'] = 'none';
    notifyListeners();
  }

  Future<void> set(String key, Object value) => update({key: value});
  Future<void> update(Map<String, Object> values) {
    _data.addAll(values);
    notifyListeners();
    final snapshot = jsonEncode({...defaults, ..._data});
    _writing = _writing.catchError((_) {}).then((_) async {
      await root.create(recursive: true);
      final tmp = File(p.join(root.path, 'preferences.json.tmp'));
      await tmp.writeAsString(snapshot, flush: true);
      await tmp.rename(p.join(root.path, 'preferences.json'));
    });
    return _writing;
  }

  Map<String, dynamic> snapshot() => {...defaults, ..._data};
}

String qualityLabel(int h) => h == 2160
    ? '4K 超清'
    : h == 1440
    ? '2K 超清'
    : '${h}p';
String codecLabel(String c) => codecs[c]?.split(' / ').first ?? c;
String releaseDate(int seconds, String format) {
  if (seconds <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(
    seconds * 1000,
    isUtc: true,
  ).add(const Duration(hours: 8));
  String two(int n) => n.toString().padLeft(2, '0');
  final y = d.year.toString(), m = two(d.month), day = two(d.day);
  return switch (format) {
    'yyyyMMdd' => '$y$m$day',
    'yyyy-MM-dd_HHmm' => '$y-$m-${day}_${two(d.hour)}${two(d.minute)}',
    _ => '$y-$m-$day',
  };
}

List<String> renderName(
  Map<String, dynamic> prefs,
  VideoInfo video,
  Part part, {
  String quality = '',
  String codec = '',
  String audio = '',
}) {
  final index = part.index.toString().padLeft(switch (prefs['indexFormat']) {
    'two' => 2,
    'three' => 3,
    _ => 1,
  }, '0');
  final fields = <String, String>{
    '序号': index,
    '视频章节': video.chapter,
    '视频标题': video.title,
    '分P标题': part.title,
    '视频分区': video.category,
    '音质': audio,
    '画质': quality,
    '视频编码': codec,
    '视频发布时间': releaseDate(
      video.pubdate,
      prefs['dateFormat']?.toString() ?? 'yyyy-MM-dd',
    ),
    'avid': '${video.aid}',
    'bvid': video.bvid,
    'cid': '${part.cid}',
    'UP主ID': video.authorId == 0 ? '' : '${video.authorId}',
    'UP主昵称': video.author,
  };
  final template = (prefs['template']?.toString() ?? defaultTemplate);
  final result = <String>[];
  for (final section in template.split('/').take(6)) {
    final raw = section
        .replaceAllMapped(RegExp(r'\{([^{}]+)\}'), (m) => fields[m[1]] ?? '')
        .trim();
    if (raw.isEmpty || raw == '.' || raw == '..') continue;
    final clean = safeName(raw);
    if (clean != '.' && clean != '..') result.add(clean);
  }
  return result.isEmpty ? [safeName(video.bvid), 'P$index'] : result;
}
