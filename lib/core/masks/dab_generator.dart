import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'mask_model.dart';

/// One brush stamp. Position in normalized image coords, radius in
/// image-width units, alpha = flow.
class Dab {
  const Dab(this.x, this.y, this.radius, this.alpha);
  final double x, y, radius, alpha;
}

/// Turns touch points into evenly spaced dabs along a smooth path.
///
/// The path is a chain of quadratic Beziers through the midpoints of
/// consecutive input points (the points act as control points). This is
/// smooth, needs no look-ahead (so it works live while drawing), and is
/// deterministic: replaying a stored stroke yields identical dabs.
class DabGenerator {
  DabGenerator({
    required this.diameter,
    required this.flow,
    required this.aspect,
    this.spacing = 0.15,
  });

  /// Brush diameter in image-width units.
  final double diameter;
  final double flow;

  /// Image width / height.
  final double aspect;

  /// Distance between dabs as a fraction of the diameter.
  final double spacing;

  final List<Offset> _pts = [];
  Offset? _segStart;
  double _carry = 0;

  double get _step => math.max(diameter * spacing, 1e-4);

  Offset _w(Offset uv) => Offset(uv.dx, uv.dy / aspect);

  static Offset _mid(Offset a, Offset b) =>
      Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);

  Dab _dab(Offset uv) => Dab(uv.dx, uv.dy, diameter / 2, flow);

  List<Dab> add(Offset p) {
    final out = <Dab>[];
    _pts.add(p);
    if (_pts.length == 1) {
      _segStart = p;
      out.add(_dab(p));
      return out;
    }
    final n = _pts.length;
    final control = n == 2 ? _pts[0] : _pts[n - 2];
    final end = _mid(_pts[n - 2], _pts[n - 1]);
    _quad(_segStart!, control, end, out);
    _segStart = end;
    return out;
  }

  /// Flush the final segment (last midpoint -> last point).
  List<Dab> finish() {
    final out = <Dab>[];
    if (_pts.isEmpty) return out;
    _walk(_segStart!, _pts.last, out);
    _segStart = _pts.last;
    return out;
  }

  void _quad(Offset a, Offset c, Offset e, List<Dab> out) {
    final len = (_w(c) - _w(a)).distance + (_w(e) - _w(c)).distance;
    final n = (len / _step).ceil().clamp(1, 64);
    var prev = a;
    for (var i = 1; i <= n; i++) {
      final t = i / n, u = 1 - t;
      final pt = Offset(
        u * u * a.dx + 2 * u * t * c.dx + t * t * e.dx,
        u * u * a.dy + 2 * u * t * c.dy + t * t * e.dy,
      );
      _walk(prev, pt, out);
      prev = pt;
    }
  }

  void _walk(Offset a, Offset b, List<Dab> out) {
    final seg = (_w(b) - _w(a)).distance;
    if (seg <= 0) return;
    var d = _step - _carry;
    while (d <= seg) {
      final t = d / seg;
      out.add(_dab(Offset(a.dx + (b.dx - a.dx) * t, a.dy + (b.dy - a.dy) * t)));
      d += _step;
    }
    _carry = seg - (d - _step);
  }

  /// All dabs for a stored stroke.
  static List<Dab> generate(BrushStroke s, double aspect) {
    final g = DabGenerator(
        diameter: s.size, flow: s.flow, aspect: aspect);
    final out = <Dab>[];
    for (final p in s.points) {
      out.addAll(g.add(Offset(p.x, p.y)));
    }
    out.addAll(g.finish());
    return out;
  }
}

/// Packs dabs as [x, y, radius, alpha] floats for the native engine.
Float32List packDabs(List<Dab> dabs) {
  final f = Float32List(dabs.length * 4);
  for (var i = 0; i < dabs.length; i++) {
    f[i * 4] = dabs[i].x;
    f[i * 4 + 1] = dabs[i].y;
    f[i * 4 + 2] = dabs[i].radius;
    f[i * 4 + 3] = dabs[i].alpha;
  }
  return f;
}
