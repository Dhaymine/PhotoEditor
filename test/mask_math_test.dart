import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:masking_editor/core/masks/mask_math.dart';
import 'package:masking_editor/core/masks/mask_model.dart';

void main() {
  const square = Size(1000, 1000);
  const wide = Size(2000, 1000);

  group('radial', () {
    const base = RadialComponent(
        id: 'r', center: Offset(.5, .5), radiusX: .2, radiusY: .2, feather: .5);

    test('full inside, zero outside, partial in feather band', () {
      expect(evalRadial(base, const Offset(.5, .5), square), 1.0);
      expect(evalRadial(base, const Offset(.9, .5), square), 0.0);
      final mid = evalRadial(base, const Offset(.5 + .15, .5), square);
      expect(mid, inInclusiveRange(0.05, 0.95));
    });

    test('feather falls off monotonically with distance', () {
      var prev = 1.0;
      for (var d = 0.0; d <= .25; d += .01) {
        final v = evalRadial(base, Offset(.5 + d, .5), square);
        expect(v, lessThanOrEqualTo(prev + 1e-12));
        prev = v;
      }
    });

    test('rotation turns an ellipse', () {
      const e = RadialComponent(
          id: 'e',
          center: Offset(.5, .5),
          radiusX: .2,
          radiusY: .05,
          feather: 0);
      expect(evalRadial(e, const Offset(.5, .6), square), 0.0);
      final rot = e.copyWith(rotation: math.pi / 2);
      expect(evalRadial(rot, const Offset(.5, .6), square), 1.0);
    });

    test('is a true circle in pixels on a non-square image', () {
      const c = RadialComponent(
          id: 'c', center: Offset(.5, .5), radiusX: .1, radiusY: .1, feather: 0);
      // 0.05 width units right, and 0.05 width units down (= 0.1 in uv y).
      expect(evalRadial(c, const Offset(.55, .5), wide), 1.0);
      expect(evalRadial(c, const Offset(.5, .6), wide), 1.0);
      expect(evalRadial(c, const Offset(.5, .8), wide), 0.0);
    });
  });

  group('linear', () {
    const l = LinearComponent(
        id: 'l', start: Offset(.5, .2), end: Offset(.5, .6), feather: 1);

    test('full before start, zero after end, half at the middle', () {
      expect(evalLinear(l, const Offset(.5, .1), square), 1.0);
      expect(evalLinear(l, const Offset(.5, .7), square), 0.0);
      expect(evalLinear(l, const Offset(.5, .4), square), closeTo(.5, 1e-9));
    });

    test('is constant along the perpendicular', () {
      final a = evalLinear(l, const Offset(.1, .35), square);
      final b = evalLinear(l, const Offset(.9, .35), square);
      expect(a, closeTo(b, 1e-9));
    });

    test('geometry helpers round-trip', () {
      const a = 1.5;
      final c = linearFromGeometry(l,
          center: linearCenter(l),
          angle: linearAngle(l, a),
          length: linearLength(l, a),
          aspect: a);
      expect(c.start.dx, closeTo(l.start.dx, 1e-9));
      expect(c.end.dy, closeTo(l.end.dy, 1e-9));
    });
  });

  group('combine', () {
    test('add / subtract / intersect', () {
      expect(combine(MaskOp.add, .5, .5), closeTo(.75, 1e-12));
      expect(combine(MaskOp.subtract, .5, .5), closeTo(.25, 1e-12));
      expect(combine(MaskOp.intersect, .5, .5), closeTo(.25, 1e-12));
    });

    test('a mask value of 0 never changes outside the selection', () {
      const r = RadialComponent(
          id: 'r', center: Offset(.2, .2), radiusX: .05, radiusY: .05, feather: 0);
      const m = MaskModel(id: 'm', name: 'm', components: [r]);
      expect(evalMask(m, const Offset(.9, .9), square), 0.0);
    });

    test('invert, subtract and brush stub', () {
      const r = RadialComponent(
          id: 'r', center: Offset(.5, .5), radiusX: .2, radiusY: .2, feather: 0);
      final inv = r.copyWith(invert: true);
      expect(
          evalMask(MaskModel(id: 'm', name: 'm', components: [inv]),
              const Offset(.5, .5), square),
          0.0);

      final m = MaskModel(id: 'm', name: 'm', components: [
        const LinearComponent(
            id: 'l', start: Offset(0, 0), end: Offset(0, 1), feather: 0),
        r.copyWith(op: MaskOp.subtract),
      ]);
      // Top edge is fully selected by the linear; the circle carves the center.
      expect(evalMask(m, const Offset(.5, .05), square), 1.0);
      expect(evalMask(m, const Offset(.5, .5), square), 0.0);

      final withBrush = MaskModel(
          id: 'b', name: 'b', components: [BrushComponent(id: 'br')]);
      expect(
          evalMask(withBrush, const Offset(.3, .3), square, brush: (_) => .6),
          closeTo(.6, 1e-12));
    });
  });
}
