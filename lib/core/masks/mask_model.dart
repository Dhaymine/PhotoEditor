/// Mask definitions. Everything here is parameters only (no pixels), stored
/// in image-normalized coordinates (0..1, origin top-left) and lengths in
/// "image-width units" so geometry is resolution independent.
library;

import 'dart:ui' show Offset;

import 'mask_adjustments.dart';

enum MaskOp { add, subtract, intersect }

/// The shader evaluates at most this many components per mask.
const int kMaxMaskComponents = 8;

int _idCounter = 0;
String newId() =>
    '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${(_idCounter++).toRadixString(36)}';

double _d(Object? v) => (v as num).toDouble();
Map<String, dynamic> _pt(Offset o) => {'x': o.dx, 'y': o.dy};
Offset _off(Object? j) {
  final m = j as Map;
  return Offset(_d(m['x']), _d(m['y']));
}

abstract class MaskComponent {
  const MaskComponent(
      {required this.id, required this.op, required this.invert});
  final String id;
  final MaskOp op;
  final bool invert;

  String get type;
  MaskComponent withCommon({MaskOp? op, bool? invert});
  Map<String, dynamic> toJson();

  /// Flat description consumed by the native shader.
  Map<String, Object> toEngine();

  Map<String, dynamic> _base() =>
      {'id': id, 'type': type, 'op': op.name, 'invert': invert};

  static MaskComponent fromJson(Map<String, dynamic> j) {
    switch (j['type'] as String) {
      case 'radial':
        return RadialComponent.fromJson(j);
      case 'linear':
        return LinearComponent.fromJson(j);
      case 'brush':
        return BrushComponent.fromJson(j);
    }
    throw UnsupportedError('Unknown mask component type ${j['type']}');
  }
}

MaskOp _opFrom(Object? v) =>
    MaskOp.values.firstWhere((o) => o.name == v, orElse: () => MaskOp.add);

class RadialComponent extends MaskComponent {
  const RadialComponent({
    required super.id,
    super.op = MaskOp.add,
    super.invert = false,
    required this.center,
    required this.radiusX,
    required this.radiusY,
    this.rotation = 0,
    this.feather = 0.35,
  });

  final Offset center; // normalized
  final double radiusX; // image-width units
  final double radiusY; // image-width units
  final double rotation; // radians
  final double feather; // 0..1 (fraction of radius that fades)

  @override
  String get type => 'radial';

  RadialComponent copyWith({
    Offset? center,
    double? radiusX,
    double? radiusY,
    double? rotation,
    double? feather,
    MaskOp? op,
    bool? invert,
  }) =>
      RadialComponent(
        id: id,
        op: op ?? this.op,
        invert: invert ?? this.invert,
        center: center ?? this.center,
        radiusX: radiusX ?? this.radiusX,
        radiusY: radiusY ?? this.radiusY,
        rotation: rotation ?? this.rotation,
        feather: feather ?? this.feather,
      );

  @override
  MaskComponent withCommon({MaskOp? op, bool? invert}) =>
      copyWith(op: op, invert: invert);

  @override
  Map<String, dynamic> toJson() => {
        ..._base(),
        'center': _pt(center),
        'rx': radiusX,
        'ry': radiusY,
        'rotation': rotation,
        'feather': feather,
      };

  factory RadialComponent.fromJson(Map<String, dynamic> j) => RadialComponent(
        id: j['id'] as String,
        op: _opFrom(j['op']),
        invert: j['invert'] as bool? ?? false,
        center: _off(j['center']),
        radiusX: _d(j['rx']),
        radiusY: _d(j['ry']),
        rotation: _d(j['rotation']),
        feather: _d(j['feather']),
      );

  @override
  Map<String, Object> toEngine() => {
        'type': 1,
        'op': op.index,
        'invert': invert ? 1 : 0,
        'p0': [center.dx, center.dy, radiusX, radiusY],
        'p1': [rotation, feather.clamp(0.0, 1.0), 0.0, 0.0],
      };
}

class LinearComponent extends MaskComponent {
  const LinearComponent({
    required super.id,
    super.op = MaskOp.add,
    super.invert = false,
    required this.start,
    required this.end,
    this.feather = 1.0,
  });

  /// Full effect at [start]; effect reaches zero at [end].
  /// [feather] 1 = smooth across the whole start..end span, 0 = hard edge at [end].
  final Offset start;
  final Offset end;
  final double feather;

  @override
  String get type => 'linear';

  LinearComponent copyWith({
    Offset? start,
    Offset? end,
    double? feather,
    MaskOp? op,
    bool? invert,
  }) =>
      LinearComponent(
        id: id,
        op: op ?? this.op,
        invert: invert ?? this.invert,
        start: start ?? this.start,
        end: end ?? this.end,
        feather: feather ?? this.feather,
      );

  @override
  MaskComponent withCommon({MaskOp? op, bool? invert}) =>
      copyWith(op: op, invert: invert);

  @override
  Map<String, dynamic> toJson() => {
        ..._base(),
        'start': _pt(start),
        'end': _pt(end),
        'feather': feather,
      };

  factory LinearComponent.fromJson(Map<String, dynamic> j) => LinearComponent(
        id: j['id'] as String,
        op: _opFrom(j['op']),
        invert: j['invert'] as bool? ?? false,
        start: _off(j['start']),
        end: _off(j['end']),
        feather: _d(j['feather']),
      );

  @override
  Map<String, Object> toEngine() => {
        'type': 2,
        'op': op.index,
        'invert': invert ? 1 : 0,
        'p0': [start.dx, start.dy, end.dx, end.dy],
        'p1': [feather.clamp(0.0, 1.0), 0.0, 0.0, 0.0],
      };
}

/// One point of a brush stroke. [pressure] is stored for future use; Phase 2
/// does not use it for size or flow (touch pressure is unreliable on Android).
class StrokePoint {
  const StrokePoint(this.x, this.y, [this.pressure = 1.0]);
  final double x;
  final double y;
  final double pressure;
}

class BrushStroke {
  const BrushStroke({
    required this.erase,
    required this.size,
    required this.feather,
    required this.flow,
    required this.opacity,
    required this.points,
  });

  final bool erase;
  final double size; // diameter, image-width units
  final double feather; // 0..1
  final double flow; // 0..1 per-dab alpha
  final double opacity; // 0..1 stroke cap/scale
  final List<StrokePoint> points;

  Map<String, dynamic> toJson() => {
        'erase': erase,
        'size': size,
        'feather': feather,
        'flow': flow,
        'opacity': opacity,
        'pts': [for (final p in points) ...[p.x, p.y, p.pressure]],
      };

  factory BrushStroke.fromJson(Map<String, dynamic> j) {
    final flat = (j['pts'] as List).map(_d).toList();
    return BrushStroke(
      erase: j['erase'] as bool,
      size: _d(j['size']),
      feather: _d(j['feather']),
      flow: _d(j['flow']),
      opacity: _d(j['opacity']),
      points: [
        for (var i = 0; i + 2 < flat.length; i += 3)
          StrokePoint(flat[i], flat[i + 1], flat[i + 2]),
      ],
    );
  }
}

/// Freehand layer. Stored as vector strokes and replayed by the engine, so
/// it can be re-rasterized at any resolution.
class BrushComponent extends MaskComponent {
  const BrushComponent({
    required super.id,
    super.op = MaskOp.add,
    super.invert = false,
    this.strokes = const [],
  });

  final List<BrushStroke> strokes;

  @override
  String get type => 'brush';

  BrushComponent copyWith(
          {List<BrushStroke>? strokes, MaskOp? op, bool? invert}) =>
      BrushComponent(
        id: id,
        op: op ?? this.op,
        invert: invert ?? this.invert,
        strokes: strokes ?? this.strokes,
      );

  @override
  MaskComponent withCommon({MaskOp? op, bool? invert}) =>
      copyWith(op: op, invert: invert);

  @override
  Map<String, dynamic> toJson() =>
      {..._base(), 'strokes': strokes.map((s) => s.toJson()).toList()};

  factory BrushComponent.fromJson(Map<String, dynamic> j) => BrushComponent(
        id: j['id'] as String,
        op: _opFrom(j['op']),
        invert: j['invert'] as bool? ?? false,
        strokes: ((j['strokes'] as List?) ?? const [])
            .map((e) => BrushStroke.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(growable: false),
      );

  @override
  Map<String, Object> toEngine() => {
        'type': 3,
        'op': op.index,
        'invert': invert ? 1 : 0,
        'p0': [0.0, 0.0, 0.0, 0.0],
        'p1': [0.0, 0.0, 0.0, 0.0],
      };
}

class MaskModel {
  const MaskModel({
    required this.id,
    required this.name,
    this.enabled = true,
    this.components = const [],
    this.adjustments = const MaskAdjustments(),
  });

  final String id;
  final String name;
  final bool enabled;
  final List<MaskComponent> components;

  /// Local adjustments applied through this mask's grayscale map.
  final MaskAdjustments adjustments;

  BrushComponent? get brush {
    for (final c in components) {
      if (c is BrushComponent) return c;
    }
    return null;
  }

  MaskComponent? component(String? id) {
    if (id == null) return null;
    for (final c in components) {
      if (c.id == id) return c;
    }
    return null;
  }

  MaskModel copyWith({
    String? name,
    bool? enabled,
    List<MaskComponent>? components,
    MaskAdjustments? adjustments,
  }) =>
      MaskModel(
        id: id,
        name: name ?? this.name,
        enabled: enabled ?? this.enabled,
        components: components ?? this.components,
        adjustments: adjustments ?? this.adjustments,
      );

  /// Replace the component with the same id, or append it.
  MaskModel upsert(MaskComponent c) {
    final list = [...components];
    final i = list.indexWhere((x) => x.id == c.id);
    if (i >= 0) {
      list[i] = c;
    } else {
      list.add(c);
    }
    return copyWith(components: list);
  }

  MaskModel remove(String componentId) =>
      copyWith(components: components.where((c) => c.id != componentId).toList());

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'enabled': enabled,
        'components': components.map((c) => c.toJson()).toList(),
        'adjustments': adjustments.toJson(),
      };

  factory MaskModel.fromJson(Map<String, dynamic> j) => MaskModel(
        id: j['id'] as String,
        name: j['name'] as String,
        enabled: j['enabled'] as bool? ?? true,
        components: ((j['components'] as List?) ?? const [])
            .map((e) =>
                MaskComponent.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(growable: false),
        adjustments: MaskAdjustments.fromJson(j['adjustments'] == null
            ? null
            : Map<String, dynamic>.from(j['adjustments'] as Map)),
      );
}
