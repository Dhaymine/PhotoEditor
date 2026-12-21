import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:masking_editor/core/masks/adjust_math.dart';
import 'package:masking_editor/core/masks/mask_adjustments.dart';
import 'package:masking_editor/core/masks/mask_model.dart';

void main() {
  const none = MaskAdjustments();
  const pixel = [0.1, 0.2, 0.3];

  void expectRgb(List<double> a, List<double> b, [double tol = 1e-6]) {
    for (var i = 0; i < 3; i++) {
      expect(a[i], closeTo(b[i], tol));
    }
  }

  test('neutral settings change nothing', () {
    expectRgb(adjustLinear(pixel, none), pixel);
    for (var t = 0.0; t <= 1.4; t += 0.05) {
      expect(toneCurve(t, none), closeTo(t, 1e-12));
    }
  });

  test('+1 EV doubles linear light', () {
    expectRgb(adjustLinear(pixel, none.copyWith(exposure: 1)), [0.2, 0.4, 0.6]);
  });

  test('tone curve never folds, even at extreme combinations', () {
    const v = [-1.0, 0.0, 1.0];
    final failures = <String>[];
    for (final br in v) {
      for (final co in v) {
        for (final hi in v) {
          for (final sh in v) {
            for (final wh in v) {
              for (final bl in v) {
                for (final bp in v) {
                  final a = MaskAdjustments(
                      brightness: br,
                      contrast: co,
                      highlights: hi,
                      shadows: sh,
                      whites: wh,
                      blacks: bl,
                      blackPoint: bp);
                  var prev = toneCurve(0, a);
                  for (var i = 1; i <= 600; i++) {
                    final y = toneCurve(i / 400, a);
                    if (y < prev - 1e-9) {
                      failures.add('$br $co $hi $sh $wh $bl $bp at ${i / 400}');
                      break;
                    }
                    prev = y;
                  }
                }
              }
            }
          }
        }
      }
    }
    expect(failures, isEmpty);
  });

  test('each light control moves its own tonal region', () {
    double out(MaskAdjustments a, double t) => toneCurve(t, a);
    expect(out(none.copyWith(shadows: 1), .1), greaterThan(.1));
    expect(out(none.copyWith(shadows: 1), .8), closeTo(.8, 1e-12));
    expect(out(none.copyWith(highlights: -1), .9), lessThan(.9));
    expect(out(none.copyWith(highlights: -1), .2), closeTo(.2, 1e-12));
    expect(out(none.copyWith(whites: 1), .95), greaterThan(.95));
    expect(out(none.copyWith(blacks: -1), .05), lessThan(.05));
    expect(out(none.copyWith(brightness: 1), .4), greaterThan(.4));
    expect(out(none.copyWith(contrast: 1), .25), lessThan(.25));
    expect(out(none.copyWith(contrast: 1), .75), greaterThan(.75));
    expect(out(none.copyWith(blackPoint: 1), .2), lessThan(.2));
  });

  test('negative black point lifts pure black to neutral grey', () {
    final o = adjustLinear([0, 0, 0], none.copyWith(blackPoint: -1));
    expect(o[0], greaterThan(0));
    expectRgb(o, [o[0], o[0], o[0]]);
  });

  test('saturation: -1 is grey, +0.5 increases chroma', () {
    const c = [0.5, 0.2, 0.1];
    final g = adjustLinear(c, none.copyWith(saturation: -1));
    expectRgb(g, [g[0], g[0], g[0]]);
    final s = adjustLinear(c, none.copyWith(saturation: .5));
    expect(s[0] - s[2], greaterThan(c[0] - c[2]));
  });

  test('mask value 0 leaves the pixel exactly untouched', () {
    final adj = adjustLinear(pixel, none.copyWith(exposure: 3));
    expect(blendMasked(pixel, adj, 0), pixel);
    expectRgb(blendMasked(pixel, adj, 1), adj);
  });

  test('adjustments persist with the mask; old files load as neutral', () {
    const m = MaskModel(
        id: 'm',
        name: 'm',
        adjustments: MaskAdjustments(exposure: 1.5, blackPoint: -.3));
    final back = MaskModel.fromJson(
        jsonDecode(jsonEncode(m.toJson())) as Map<String, dynamic>);
    expect(back.adjustments.exposure, 1.5);
    expect(back.adjustments.blackPoint, -.3);
    final old = MaskModel.fromJson({'id': 'o', 'name': 'o'});
    expect(old.adjustments.isIdentity, isTrue);
  });
}
