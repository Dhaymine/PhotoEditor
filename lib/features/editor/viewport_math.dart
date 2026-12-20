import 'dart:math' as math;
import 'dart:ui';

import '../../engine/engine_api.dart';

/// Pan/zoom state expressed so that mask geometry (image-normalized) stays
/// exact at every zoom level.
class ViewportState {
  const ViewportState({
    required this.imageSize,
    required this.viewportSize,
    required this.scale,
    required this.offset,
  });

  final Size imageSize;
  final Size viewportSize;
  final double scale; // viewport px per image px
  final Offset offset; // viewport position of image top-left

  static const double maxZoomOverFit = 32.0;

  double get fitScale => math.min(viewportSize.width / imageSize.width,
      viewportSize.height / imageSize.height);

  factory ViewportState.fit(Size image, Size viewport) {
    final s = math.min(viewport.width / image.width, viewport.height / image.height);
    final off = Offset((viewport.width - image.width * s) / 2,
        (viewport.height - image.height * s) / 2);
    return ViewportState(
        imageSize: image, viewportSize: viewport, scale: s, offset: off);
  }

  /// Zoom around [focal] (viewport px) by [factor], clamped.
  ViewportState zoomAround(Offset focal, double factor) {
    final target = (scale * factor).clamp(fitScale, fitScale * maxZoomOverFit);
    final f = target / scale;
    final next = Offset(focal.dx - (focal.dx - offset.dx) * f,
        focal.dy - (focal.dy - offset.dy) * f);
    return _clamped(target, next);
  }

  ViewportState panBy(Offset delta) => _clamped(scale, offset + delta);

  ViewportState _clamped(double s, Offset o) {
    final w = imageSize.width * s, h = imageSize.height * s;
    double clampAxis(double v, double content, double view) => content <= view
        ? (view - content) / 2
        : v.clamp(view - content, 0.0);
    return ViewportState(
      imageSize: imageSize,
      viewportSize: viewportSize,
      scale: s,
      offset: Offset(clampAxis(o.dx, w, viewportSize.width),
          clampAxis(o.dy, h, viewportSize.height)),
    );
  }

  /// Viewport px -> image-normalized (0..1). Mask tools use this.
  Offset viewToNormalized(Offset p) => Offset(
      (p.dx - offset.dx) / (imageSize.width * scale),
      (p.dy - offset.dy) / (imageSize.height * scale));

  Offset normalizedToView(Offset n) => Offset(
      offset.dx + n.dx * imageSize.width * scale,
      offset.dy + n.dy * imageSize.height * scale);

  ViewTransform toTransform() =>
      ViewTransform(scale: scale, offset: offset, viewportSize: viewportSize);
}
