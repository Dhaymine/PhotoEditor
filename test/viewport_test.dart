import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:masking_editor/features/editor/viewport_math.dart';

void main() {
  const image = Size(4000, 3000);
  const view = Size(400, 800);

  test('fit centers image', () {
    final v = ViewportState.fit(image, view);
    expect(v.scale, closeTo(0.1, 1e-9));
    expect(v.viewToNormalized(v.normalizedToView(const Offset(.3, .7))).dx,
        closeTo(.3, 1e-9));
  });

  test('zoom keeps focal point fixed in image space', () {
    var v = ViewportState.fit(image, view);
    const focal = Offset(200, 400);
    final before = v.viewToNormalized(focal);
    v = v.zoomAround(focal, 8);
    final after = v.viewToNormalized(focal);
    expect(after.dx, closeTo(before.dx, 1e-9));
    expect(after.dy, closeTo(before.dy, 1e-9));
  });

  test('zoom is clamped to 32x over fit', () {
    var v = ViewportState.fit(image, view);
    v = v.zoomAround(const Offset(200, 400), 1e6);
    expect(v.scale, closeTo(v.fitScale * 32, 1e-9));
  });

  test('pan cannot leave image empty', () {
    var v = ViewportState.fit(image, view)
        .zoomAround(const Offset(200, 400), 8)
        .panBy(const Offset(1e6, 1e6));
    expect(v.offset.dx, lessThanOrEqualTo(0));
    expect(v.offset.dy, lessThanOrEqualTo(0));
  });
}
