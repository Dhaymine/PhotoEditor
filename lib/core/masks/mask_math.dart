/// CPU reference of the shader math. The GLSL in GlEngine/Shaders.kt must
/// stay numerically identical to this file; tests pin the behavior here.
library;

import 'dart:math' as math;
import 'dart:ui';

import 'mask_model.dart';

double smoothstep(double e0, double e1, double x) {
  final t = ((x - e0) / (e1 - e0)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

/// 1 inside, fading to 0 at e == 1. Feather is the fraction of the radius
/// that fades. A tiny minimum keeps hard edges anti-aliased and defined.
double softEdge(double e, double feather) {
  final lo = 1.0 - math.max(feather, 1e-3);
  return 1.0 - smoothstep(lo, 1.0, e);
}

double evalRadial(RadialComponent c, Offset uv, Size img) {
  final k = img.height / img.width;
  final dx = uv.dx - c.center.dx;
  final dy = (uv.dy - c.center.dy) * k;
  final cs = math.cos(c.rotation), sn = math.sin(c.rotation);
  final rx = cs * dx + sn * dy;
  final ry = -sn * dx + cs * dy;
  final ex = rx / math.max(c.radiusX, 1e-5);
  final ey = ry / math.max(c.radiusY, 1e-5);
  return softEdge(math.sqrt(ex * ex + ey * ey), c.feather.clamp(0.0, 1.0));
}

double evalLinear(LinearComponent c, Offset uv, Size img) {
  final k = img.height / img.width;
  final dirx = c.end.dx - c.start.dx;
  final diry = (c.end.dy - c.start.dy) * k;
  final len2 = math.max(dirx * dirx + diry * diry, 1e-10);
  final t = ((uv.dx - c.start.dx) * dirx + (uv.dy - c.start.dy) * k * diry) / len2;
  return softEdge(t, c.feather.clamp(0.0, 1.0));
}

double combine(MaskOp op, double acc, double c) {
  switch (op) {
    case MaskOp.add:
      return acc + c - acc * c;
    case MaskOp.subtract:
      return acc * (1 - c);
    case MaskOp.intersect:
      return acc * c;
  }
}

/// Evaluate a whole mask at [uv]. [brush] supplies the rasterized brush layer.
double evalMask(MaskModel m, Offset uv, Size img,
    {double Function(Offset uv)? brush}) {
  var acc = 0.0;
  final n = math.min(m.components.length, kMaxMaskComponents);
  for (var i = 0; i < n; i++) {
    final comp = m.components[i];
    var c = 0.0;
    if (comp is RadialComponent) {
      c = evalRadial(comp, uv, img);
    } else if (comp is LinearComponent) {
      c = evalLinear(comp, uv, img);
    } else if (comp is BrushComponent) {
      c = brush?.call(uv) ?? 0.0;
    }
    if (comp.invert) c = 1.0 - c;
    acc = combine(comp.op, acc, c);
  }
  return acc.clamp(0.0, 1.0);
}

// ---- Linear gradient geometry helpers (for position/rotation sliders) ----

Offset linearCenter(LinearComponent c) =>
    Offset((c.start.dx + c.end.dx) / 2, (c.start.dy + c.end.dy) / 2);

/// Length of start->end in image-width units. [aspect] = width / height.
double linearLength(LinearComponent c, double aspect) {
  final dx = c.end.dx - c.start.dx;
  final dy = (c.end.dy - c.start.dy) / aspect;
  return math.sqrt(dx * dx + dy * dy);
}

/// Direction angle in radians (0 = left->right, +pi/2 = top->bottom).
double linearAngle(LinearComponent c, double aspect) {
  final dx = c.end.dx - c.start.dx;
  final dy = (c.end.dy - c.start.dy) / aspect;
  return math.atan2(dy, dx);
}

LinearComponent linearFromGeometry(
  LinearComponent base, {
  required Offset center,
  required double angle,
  required double length,
  required double aspect,
}) {
  final dx = math.cos(angle) * length / 2;
  final dy = math.sin(angle) * length / 2 * aspect;
  return base.copyWith(
    start: Offset(center.dx - dx, center.dy - dy),
    end: Offset(center.dx + dx, center.dy + dy),
  );
}
