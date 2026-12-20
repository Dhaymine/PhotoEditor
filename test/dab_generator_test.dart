import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:masking_editor/core/masks/dab_generator.dart';
import 'package:masking_editor/core/masks/mask_model.dart';

BrushStroke stroke(List<Offset> pts, {double size = .1}) => BrushStroke(
      erase: false,
      size: size,
      feather: .5,
      flow: 1,
      opacity: 1,
      points: [for (final p in pts) StrokePoint(p.dx, p.dy)],
    );

void main() {
  test('a tap produces exactly one dab at the touch point', () {
    final d = DabGenerator.generate(stroke([const Offset(.3, .4)]), 1.0);
    expect(d.length, 1);
    expect(d.first.x, .3);
    expect(d.first.y, .4);
    expect(d.first.radius, closeTo(.05, 1e-12));
  });

  test('dabs are evenly spaced at spacing * diameter along a line', () {
    final d = DabGenerator.generate(
        stroke([const Offset(0, .5), const Offset(1, .5)]), 1.0);
    const step = .1 * .15;
    expect(d.first.x, 0);
    for (var i = 1; i < d.length; i++) {
      expect(d[i].x - d[i - 1].x, closeTo(step, 1e-9));
    }
    expect(d.length, closeTo(1 / step, 2));
  });

  test('spacing is measured in pixels on non-square images', () {
    // Vertical line on a 2:1 image. A uv-y step of s is s/2 width units.
    final d = DabGenerator.generate(
        stroke([const Offset(.5, 0), const Offset(.5, 1)]), 2.0);
    const stepW = .1 * .15;
    for (var i = 1; i < d.length; i++) {
      expect((d[i].y - d[i - 1].y) / 2.0, closeTo(stepW, 1e-9));
    }
  });

  test('deterministic: same stroke, same dabs', () {
    final s = stroke([
      const Offset(.1, .1),
      const Offset(.3, .5),
      const Offset(.5, .2),
      const Offset(.9, .8),
    ]);
    final a = DabGenerator.generate(s, 1.5);
    final b = DabGenerator.generate(s, 1.5);
    expect(a.length, b.length);
    for (var i = 0; i < a.length; i++) {
      expect(a[i].x, b[i].x);
      expect(a[i].y, b[i].y);
    }
  });

  test('live (incremental) generation equals replay', () {
    final pts = [
      const Offset(.1, .1),
      const Offset(.4, .6),
      const Offset(.7, .3),
    ];
    final g = DabGenerator(diameter: .1, flow: 1, aspect: 1.0);
    final live = <Dab>[];
    for (final p in pts) {
      live.addAll(g.add(p));
    }
    live.addAll(g.finish());
    final replay = DabGenerator.generate(stroke(pts), 1.0);
    expect(live.length, replay.length);
  });

  test('packDabs layout', () {
    final f = packDabs(const [Dab(.1, .2, .3, .4)]);
    expect(f.length, 4);
    expect(f[0], closeTo(.1, 1e-6));
    expect(f[3], closeTo(.4, 1e-6));
  });
}
