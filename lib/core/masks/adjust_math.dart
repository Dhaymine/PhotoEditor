/// CPU reference of the shader's adjustment math (linear-light, sRGB
/// primaries). GlEngine/Shaders.kt must stay numerically identical; tests pin
/// this file.
///
/// Order of operations per mask:
///   exposure (linear gain)
///   -> luminance to perceptual space (sRGB OETF)
///   -> black point -> brightness -> contrast -> shadows/highlights/blacks/whites
///   -> back to linear, applied to RGB as a luminance ratio (hue-preserving)
///   -> saturation (OKLab chroma)
/// The result is blended with the input by the mask value.
library;

import 'dart:math' as math;

import 'mask_adjustments.dart';
import 'mask_math.dart' show smoothstep;

double _pow(double a, double b) => math.pow(a, b).toDouble();

double oetf(double y) {
  y = math.max(y, 0.0);
  return y <= 0.0031308 ? 12.92 * y : 1.055 * _pow(y, 1.0 / 2.4) - 0.055;
}

double eotf(double t) {
  t = math.max(t, 0.0);
  return t <= 0.04045 ? t / 12.92 : _pow((t + 0.055) / 1.055, 2.4);
}

/// Tone curve on perceptual luminance. Monotone non-decreasing for all
/// parameter values (verified by tests); weights/amplitudes are chosen so the
/// overlapping additive terms can never fold the curve.
double toneCurve(double t, MaskAdjustments a) {
  final bp = a.blackPoint * 0.15;
  t = (t - bp) / (1.0 - bp);
  if (t > 0.0) t = _pow(t, _pow(2.0, -a.brightness * 0.8));
  if (t > 0.0 && t < 1.0) {
    final k = _pow(2.0, a.contrast);
    t = t < 0.5
        ? 0.5 * _pow(2.0 * t, k)
        : 1.0 - 0.5 * _pow(2.0 * (1.0 - t), k);
  }
  final ws = 1.0 - smoothstep(0.0, 0.5, t);
  final wh = smoothstep(0.5, 1.0, t);
  final wb = 1.0 - smoothstep(0.0, 0.25, t);
  final ww = smoothstep(0.75, 1.0, t);
  return t +
      0.20 * a.shadows * ws +
      0.22 * a.highlights * wh +
      0.08 * a.blacks * wb +
      0.07 * a.whites * ww;
}

double _cbrt(double x) => x < 0 ? -_pow(-x, 1 / 3) : _pow(x, 1 / 3);

List<double> toOklab(List<double> c) {
  final l = _cbrt(0.4122214708 * c[0] + 0.5363325363 * c[1] + 0.0514459929 * c[2]);
  final m = _cbrt(0.2119034982 * c[0] + 0.6806995451 * c[1] + 0.1073969566 * c[2]);
  final s = _cbrt(0.0883024619 * c[0] + 0.2817188376 * c[1] + 0.6299787005 * c[2]);
  return [
    0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
  ];
}

List<double> fromOklab(List<double> o) {
  final l_ = o[0] + 0.3963377774 * o[1] + 0.2158037573 * o[2];
  final m_ = o[0] - 0.1055613458 * o[1] - 0.0638541728 * o[2];
  final s_ = o[0] - 0.0894841775 * o[1] - 1.2914855480 * o[2];
  final l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_;
  return [
    4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
  ];
}

double luma(List<double> c) => 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];

/// Adjust one linear-light RGB pixel (before mask blending).
List<double> adjustLinear(List<double> rgb, MaskAdjustments a) {
  final gain = _pow(2.0, a.exposure);
  var c = [rgb[0] * gain, rgb[1] * gain, rgb[2] * gain];

  final y = luma(c);
  final y2 = eotf(toneCurve(oetf(y), a));
  const e = 1e-3;
  // Ratio keeps hue; the grey term makes the new luminance exact and lets
  // pure black lift (ratio alone cannot raise 0).
  final r = (y2 + e) / (y + e);
  final grey = y2 - y * r;
  c = [for (final v in c) math.max(v * r + grey, 0.0)];

  if (a.saturation != 0.0) {
    final lab = toOklab(c);
    final s = 1.0 + a.saturation;
    c = fromOklab([lab[0], lab[1] * s, lab[2] * s]);
    c = [for (final v in c) math.max(v, 0.0)];
  }
  return c;
}

/// Mask blend. A mask value of 0 returns the input untouched.
List<double> blendMasked(List<double> src, List<double> adjusted, double m) {
  if (m <= 0.0) return src;
  return [for (var i = 0; i < 3; i++) src[i] + (adjusted[i] - src[i]) * m];
}
