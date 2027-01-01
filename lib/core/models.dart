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

class Track {
  final int id, width, height, bandwidth;
  final String codec, mime;
  final Uri url;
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
  });
  factory Track.fromJson(Map j) => Track(
    id: (j['id'] as num?)?.toInt() ?? 0,
    width: (j['width'] as num?)?.toInt() ?? 0,
    height: (j['height'] as num?)?.toInt() ?? 0,
    bandwidth: (j['bandwidth'] as num?)?.toInt() ?? 0,
    codec: j['codecs']?.toString() ?? '',
    mime: (j['mimeType'] ?? j['mime_type'] ?? '').toString(),
    url: Uri.parse((j['baseUrl'] ?? j['base_url']).toString()),
    drm: [
      j['drmType'],
      j['drm_type'],
      j['dashDrmType'],
      j['dash_drm_type'],
      j['is_drm'],
    ].any((v) => v != null && v != 0 && v != false && v != '0'),
  );
  String get label => '${height}p · ${codec.split('.').first}';
  String get family => codec.startsWith('avc')
      ? 'avc'
      : codec.startsWith('hev') || codec.startsWith('hvc')
      ? 'hevc'
      : codec.startsWith('av01')
      ? 'av1'
      : '';
  bool get compatibleVideo => family.isNotEmpty && !drm;
  bool get compatibleAudio => codec.startsWith('mp4a') && !drm;
}

class MediaPlan {
  final List<Track> videos, audios;
  final List<Uri> segments;
  final bool restricted;
  final String format;
  const MediaPlan(
    this.videos,
    this.audios,
    this.segments,
    this.restricted,
    this.format,
  );
  factory MediaPlan.fromJson(Map j) {
    final dash = j['dash'] as Map?;
    List<Track> tracks(String k) => (dash?[k] as List? ?? [])
        .map((e) => Track.fromJson(e as Map))
        .where((t) => !t.drm)
        .toList();
    return MediaPlan(
      tracks('video'),
      tracks('audio'),
      (j['durl'] as List? ?? [])
          .map((x) => Uri.parse((x as Map)['url'].toString()))
          .toList(),
      [
            j['is_drm'],
            j['drm_type'],
            j['drmType'],
            j['need_vip'],
            j['need_login'],
          ].any((v) => v != null && v != 0 && v != false && v != '0') ||
          j['is_preview'] == 1,
      j['format']?.toString() ?? '',
    );
  }
  // Prefer actual quality first, then the selected codec; fall back to supported tracks.
  // Selection order follows PiliPlus VideoUtils.findTargetVideo/findTargetAudio.
  Track? chooseVideo(
    int maxHeight, {
    String codec = 'avc',
    Set<String> supported = const {'avc'},
  }) {
    final all =
        videos
            .where(
              (t) =>
                  t.compatibleVideo &&
                  supported.contains(t.family) &&
                  t.height <= maxHeight,
            )
            .toList()
          ..sort((a, b) {
            final quality = b.height.compareTo(a.height);
            if (quality != 0) return quality;
            final preferred = (b.family == codec ? 1 : 0).compareTo(
              a.family == codec ? 1 : 0,
            );
            if (preferred != 0) return preferred;
            return b.bandwidth.compareTo(a.bandwidth);
          });
    return all.isEmpty ? null : all.first;
  }

  Track? chooseAudio(int preferred) {
    final all = audios.where((t) => t.compatibleAudio).toList()
      ..sort((a, b) => b.bandwidth.compareTo(a.bandwidth));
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
