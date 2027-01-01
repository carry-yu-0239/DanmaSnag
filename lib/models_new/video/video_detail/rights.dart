class Rights {
  int? isSteinGate;
  final int? download;
  final bool localExportRestricted;

  Rights({this.isSteinGate, this.download, this.localExportRestricted = true});

  bool get allowsLocalExport => download == 1 && !localExportRestricted;

  factory Rights.fromJson(Map<String, dynamic> json) => Rights(
    isSteinGate: json['is_stein_gate'] as int?,
    download: json['download'] is int ? json['download'] : null,
    localExportRestricted:
        [
          'pay',
          'arc_pay',
          'ugc_pay',
          'ugc_pay_preview',
          'is_drm',
          'drm_type',
          'is_preview',
        ].any((key) {
          final value = json[key];
          return value != null && value != false && value != 0 && value != '0';
        }),
  );
}
