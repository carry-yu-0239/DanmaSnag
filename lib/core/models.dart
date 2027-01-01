// SPDX-License-Identifier: GPL-3.0-only
// Model structure adapted from PiliPlus (see NOTICE.md).
class Part {
  final int cid, index, duration;
  final String title;
  const Part(this.cid, this.index, this.duration, this.title);
  factory Part.fromJson(Map<String, dynamic> j) => Part(
    (j['cid'] as num).toInt(),
    (j['page'] as num?)?.toInt() ?? 1,
    (j['duration'] as num?)?.toInt() ?? 0,
    j['part']?.toString() ?? '',
  );
  Map<String, dynamic> toJson() => {
    'cid': cid,
    'page': index,
    'duration': duration,
    'part': title,
  };
}

class VideoInfo {
  final String bvid, title, author, description, cover;
  final int aid;
  final int authorId, pubdate;
  final String category, chapter;
  final List<Part> parts;
  final bool restricted;
  const VideoInfo({
    required this.bvid,
    required this.aid,
    required this.title,
    required this.author,
    required this.description,
    required this.cover,
    required this.parts,
    required this.restricted,
    this.authorId = 0,
    this.pubdate = 0,
    this.category = "",
    this.chapter = "",
  });
  factory VideoInfo.fromJson(Map<String, dynamic> j) {
    final rights = j['rights'] as Map? ?? {};
    return VideoInfo(
      bvid: j['bvid'] as String,
      aid: (j['aid'] as num).toInt(),
      title: j['title']?.toString() ?? '',
      author: (j['owner'] as Map?)?['name']?.toString() ?? '',
      description: j['desc']?.toString() ?? '',
      cover: j['pic']?.toString() ?? '',
      authorId: ((j['owner'] as Map?)?['mid'] as num?)?.toInt() ?? 0,
      pubdate: (j['pubdate'] as num?)?.toInt() ?? 0,
      category: j['tname']?.toString() ?? '',
      chapter: (j['ugc_season'] as Map?)?['title']?.toString() ?? '',
      parts: (j['pages'] as List? ?? [])
          .map((e) => Part.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      restricted:
          rights['download'] == 0 ||
          rights['pay'] == 1 ||
          rights['ugc_pay'] == 1 ||
          j['is_upower_exclusive'] == true,
    );
  }
  factory VideoInfo.restore(Map<String, dynamic> j) => VideoInfo(
    bvid: j['bvid'],
    aid: j['aid'],
    title: j['title'],
    author: j['author'],
    description: j['description'],
    cover: j['cover'],
    parts: (j['parts'] as List)
        .map((e) => Part.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList(),
    restricted: j['restricted'] == true,
    authorId: (j['authorId'] as num?)?.toInt() ?? 0,
    pubdate: (j['pubdate'] as num?)?.toInt() ?? 0,
    category: j['category']?.toString() ?? '',
    chapter: j['chapter']?.toString() ?? '',
  );
  Map<String, dynamic> toJson() => {
    'bvid': bvid,
    'aid': aid,
    'title': title,
    'author': author,
    'description': description,
    'cover': cover,
    'parts': parts.map((p) => p.toJson()).toList(),
    'restricted': restricted,
    'authorId': authorId,
    'pubdate': pubdate,
    'category': category,
    'chapter': chapter,
  };
}

// Nominal resolution comes from Bilibili's quality ID (PiliPlus VideoQuality),
// not encoded height: 1080×1920 portrait is still 1080p.
int _int(Object? value) =>
    value is num ? value.toInt() : int.tryParse(value?.toString() ?? '') ?? 0;
bool _flag(Object? v) =>
    v != null && v != false && v != 0 && v != '0' && v != 'false' && v != '';
int qualityHeightFor(int id) => switch (id) {
  129 || 127 => 4320,
  126 || 125 || 120 => 2160,
  116 || 112 || 100 || 80 => 1080,
  74 || 64 => 720,
  32 => 480,
  16 => 360,
  6 => 240,
  _ => 0,
};
List<Uri> _mediaUrls(Map j, {bool legacy = false}) {
  final list = <Object?>[legacy ? j['url'] : j['baseUrl'] ?? j['base_url']];
  final backup = j['backupUrl'] ?? j['backup_url'];
  if (backup is List) list.addAll(backup);
  return list
      .whereType<String>()
      .where((x) => x.isNotEmpty)
      .map((x) {
        final raw = x.startsWith('//') ? 'https:$x' : x;
        final u = Uri.tryParse(raw);
        return u?.scheme == 'http' ? u!.replace(scheme: 'https') : u;
      })
      .whereType<Uri>()
      .where(
        (u) => u.scheme == 'https' && u.host.isNotEmpty && u.userInfo.isEmpty,
      )
      .toSet()
      .toList();
}

class Track {
  final int id, width, height, bandwidth, codecid;
  final String codec, mime;
  final Uri url;
  final List<Uri> backups;
  final bool drm;
  const Track({
    required this.id,
    required this.width,
    required this.height,
    required this.bandwidth,
    required this.codec,
    required this.mime,
    required this.url,
    required this.drm,
    this.codecid = 0,
    this.backups = const [],
  });
  factory Track.fromJson(Map j) {
    final urls = _mediaUrls(j);
    return Track(
      id: _int(j['id']),
      width: _int(j['width']),
      height: _int(j['height']),
      bandwidth: _int(j['bandwidth'] ?? j['bandWidth']),
      codec: (j['codecs'] ?? j['codec'] ?? '').toString(),
      mime: (j['mimeType'] ?? j['mime_type'] ?? '').toString(),
      url: urls.isNotEmpty ? urls.first : Uri(),
      backups: urls.skip(1).toList(),
      codecid: _int(j['codecid'] ?? j['codec_id']),
      drm: [
        j['drmType'],
        j['drm_type'],
        j['dashDrmType'],
        j['dash_drm_type'],
        j['is_drm'],
      ].any(_flag),
    );
  }
  List<Uri> get playUrls => [
    url,
    ...backups,
  ].where((u) => u.scheme == 'https' && u.host.isNotEmpty).toList();
  int get qualityHeight {
    final known = qualityHeightFor(id);
    if (known != 0) return known;
    if (width > 0 && height > 0) return width < height ? width : height;
    return height > 0 ? height : width;
  }

  String get label => '${qualityHeight}p · ${codec.split('.').first}';
  String get family {
    final c = codec.toLowerCase();
    if (c.startsWith('avc') || c.startsWith('h264')) return 'avc';
    if (c.startsWith('hev') || c.startsWith('hvc') || c.startsWith('h265'))
      return 'hevc';
    if (c.startsWith('av01') || c.startsWith('av1')) return 'av1';
    return switch (codecid) {
      7 => 'avc',
      12 => 'hevc',
      13 => 'av1',
      _ => '',
    };
  }

  bool get compatibleVideo => family.isNotEmpty && !drm && playUrls.isNotEmpty;
  bool get compatibleAudio =>
      (codec.toLowerCase().startsWith('mp4a') ||
          codec.toLowerCase() == 'aac' ||
          (codec.isEmpty && [30216, 30232, 30280].contains(id))) &&
      !drm &&
      playUrls.isNotEmpty;
}

class MediaPlan {
  final List<Track> videos, audios;
  final List<Uri> segments;
  final List<List<Uri>> segmentBackups;
  final bool restricted;
  final String format;
  final int excludedVideoTracks;
  const MediaPlan(
    this.videos,
    this.audios,
    this.segments,
    this.restricted,
    this.format, {
    this.segmentBackups = const [],
    this.excludedVideoTracks = 0,
  });
  factory MediaPlan.fromJson(Map j) {
    final dash = j['dash'] as Map?;
    List<Track> all(String key) => (dash?[key] as List? ?? [])
        .whereType<Map>()
        .map(Track.fromJson)
        .toList();
    final videos = all('video');
    final audios = all('audio');
    final rawSegments = (j['durl'] as List? ?? []).whereType<Map>().toList()
      ..sort((a, b) => _int(a['order']).compareTo(_int(b['order'])));
    final legacy = rawSegments.map((x) => _mediaUrls(x, legacy: true)).toList();
    if (legacy.any((e) => e.isEmpty)) legacy.clear();
    final restricted = [
      j['is_drm'],
      j['drm_type'],
      j['drmType'],
      j['need_vip'],
      j['need_login'],
      j['is_preview'],
      dash?['is_drm'],
      dash?['drm_type'],
    ].any(_flag);
    return MediaPlan(
      videos.where((t) => !t.drm).toList(),
      audios.where((t) => !t.drm).toList(),
      legacy.where((e) => e.isNotEmpty).map((e) => e.first).toList(),
      restricted,
      j['format']?.toString() ?? '',
      segmentBackups: legacy
          .where((e) => e.isNotEmpty)
          .map((e) => e.skip(1).toList())
          .toList(),
      excludedVideoTracks: videos.where((t) => t.drm).length,
    );
  }
  // Adapted from PiliPlus's quality-ID based fallback, constrained to server-returned,
  // non-DRM media only. A preference is not a hard cap; choose the lowest above
  // it if the server returned no available lower quality.
  Track? chooseVideo(
    int preferredHeight, {
    String codec = 'avc',
    Set<String> supported = const {'avc'},
  }) {
    if (restricted) return null;
    final all = videos
        .where((t) => t.compatibleVideo && supported.contains(t.family))
        .toList();
    if (all.isEmpty) return null;
    final below = all
        .where((t) => t.qualityHeight > 0 && t.qualityHeight <= preferredHeight)
        .toList();
    final candidates = below.isNotEmpty ? below : all;
    candidates.sort((a, b) {
      final quality = below.isNotEmpty
          ? b.qualityHeight.compareTo(a.qualityHeight)
          : a.qualityHeight.compareTo(b.qualityHeight);
      if (quality != 0) return quality;
      final grade = b.id.compareTo(a.id);
      if (grade != 0) return grade;
      final preferred = (b.family == codec ? 1 : 0).compareTo(
        a.family == codec ? 1 : 0,
      );
      return preferred != 0 ? preferred : b.bandwidth.compareTo(a.bandwidth);
    });
    return candidates.first;
  }

  String get videoFailure => excludedVideoTracks > 0 && videos.isEmpty
      ? '服务仅返回受保护视频轨道'
      : videos.isEmpty
      ? '服务未返回可用视频轨道'
      : '服务返回 ${videos.length} 个视频轨道，但编码或资源地址不兼容';
  Track? chooseAudio(int preferred) {
    if (restricted) return null;
    final all = audios.where((t) => t.compatibleAudio).toList()
      ..sort((a, b) => b.id.compareTo(a.id));
    for (final t in all) {
      if (t.id == preferred) return t;
    }
    final lower = all.where((t) => t.id <= preferred).toList();
    return lower.isNotEmpty
        ? lower.first
        : all.isEmpty
        ? null
        : all.last;
  }

  Track? get audio => chooseAudio(30280);
}

class SubtitleTrack {
  final String id, language, label;
  final Uri url;
  const SubtitleTrack(this.id, this.language, this.label, this.url);
  factory SubtitleTrack.fromJson(Map j) {
    final raw = j['subtitle_url'].toString();
    return SubtitleTrack(
      j['id'].toString(),
      j['lan']?.toString() ?? 'und',
      j['lan_doc']?.toString() ?? '',
      Uri.parse(raw.startsWith('//') ? 'https:$raw' : raw),
    );
  }
}
