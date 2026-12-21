/// Per-mask local adjustments. Neutral = 0 for every field.
///
/// [exposure] is in EV stops (-5..5). Everything else is -1..1 (the UI shows
/// -100..100). These values are what the shader's `uAdj[9]` array receives,
/// in the order given by [toEngine].
library;

class MaskAdjustments {
  const MaskAdjustments({
    this.exposure = 0,
    this.brightness = 0,
    this.contrast = 0,
    this.highlights = 0,
    this.shadows = 0,
    this.whites = 0,
    this.blacks = 0,
    this.blackPoint = 0,
    this.saturation = 0,
  });

  final double exposure;
  final double brightness;
  final double contrast;
  final double highlights;
  final double shadows;
  final double whites;
  final double blacks;
  final double blackPoint;
  final double saturation;

  bool get isIdentity =>
      exposure == 0 &&
      brightness == 0 &&
      contrast == 0 &&
      highlights == 0 &&
      shadows == 0 &&
      whites == 0 &&
      blacks == 0 &&
      blackPoint == 0 &&
      saturation == 0;

  MaskAdjustments copyWith({
    double? exposure,
    double? brightness,
    double? contrast,
    double? highlights,
    double? shadows,
    double? whites,
    double? blacks,
    double? blackPoint,
    double? saturation,
  }) =>
      MaskAdjustments(
        exposure: exposure ?? this.exposure,
        brightness: brightness ?? this.brightness,
        contrast: contrast ?? this.contrast,
        highlights: highlights ?? this.highlights,
        shadows: shadows ?? this.shadows,
        whites: whites ?? this.whites,
        blacks: blacks ?? this.blacks,
        blackPoint: blackPoint ?? this.blackPoint,
        saturation: saturation ?? this.saturation,
      );

  MaskAdjustments resetLight() => MaskAdjustments(saturation: saturation);
  MaskAdjustments resetColor() => copyWith(saturation: 0);

  /// Order MUST match `uAdj` in the shader.
  List<double> toEngine() => [
        exposure,
        brightness,
        contrast,
        highlights,
        shadows,
        whites,
        blacks,
        blackPoint,
        saturation,
      ];

  Map<String, dynamic> toJson() => {
        'exposure': exposure,
        'brightness': brightness,
        'contrast': contrast,
        'highlights': highlights,
        'shadows': shadows,
        'whites': whites,
        'blacks': blacks,
        'blackPoint': blackPoint,
        'saturation': saturation,
      };

  factory MaskAdjustments.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const MaskAdjustments();
    double g(String k, double lo, double hi) =>
        ((j[k] as num?)?.toDouble() ?? 0.0).clamp(lo, hi);
    return MaskAdjustments(
      exposure: g('exposure', -5, 5),
      brightness: g('brightness', -1, 1),
      contrast: g('contrast', -1, 1),
      highlights: g('highlights', -1, 1),
      shadows: g('shadows', -1, 1),
      whites: g('whites', -1, 1),
      blacks: g('blacks', -1, 1),
      blackPoint: g('blackPoint', -1, 1),
      saturation: g('saturation', -1, 1),
    );
  }
}
