import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/masks/dab_generator.dart';
import '../../core/masks/mask_model.dart';
import '../../core/project/project.dart';
import '../../engine/engine_api.dart';
import '../editor/editor_controller.dart';

enum MaskTool { none, brush, radial, linear }

class BrushSettings {
  const BrushSettings({
    this.size = 0.06, // diameter, image-width units
    this.feather = 0.5,
    this.flow = 1.0,
    this.opacity = 1.0,
    this.erase = false,
  });
  final double size, feather, flow, opacity;
  final bool erase;

  BrushSettings copyWith(
          {double? size,
          double? feather,
          double? flow,
          double? opacity,
          bool? erase}) =>
      BrushSettings(
        size: size ?? this.size,
        feather: feather ?? this.feather,
        flow: flow ?? this.flow,
        opacity: opacity ?? this.opacity,
        erase: erase ?? this.erase,
      );
}

const Object _keep = Object();

class MaskToolState {
  const MaskToolState({
    this.tool = MaskTool.none,
    this.brush = const BrushSettings(),
    this.overlayOpacity = 0.55,
    this.overlayVisible = true,
    this.activeMaskId,
    this.selectedComponentId,
    this.newOp = MaskOp.add,
    this.notice,
    this.rev = 0,
  });

  final MaskTool tool;
  final BrushSettings brush;
  final double overlayOpacity;
  final bool overlayVisible;
  final String? activeMaskId;
  final String? selectedComponentId;
  final MaskOp newOp;
  final String? notice;

  /// Bumped on transient (uncommitted) edits so widgets rebuild.
  final int rev;

  MaskToolState copyWith({
    MaskTool? tool,
    BrushSettings? brush,
    double? overlayOpacity,
    bool? overlayVisible,
    Object? activeMaskId = _keep,
    Object? selectedComponentId = _keep,
    MaskOp? newOp,
    Object? notice = _keep,
    bool bump = false,
  }) =>
      MaskToolState(
        tool: tool ?? this.tool,
        brush: brush ?? this.brush,
        overlayOpacity: overlayOpacity ?? this.overlayOpacity,
        overlayVisible: overlayVisible ?? this.overlayVisible,
        activeMaskId:
            identical(activeMaskId, _keep) ? this.activeMaskId : activeMaskId as String?,
        selectedComponentId: identical(selectedComponentId, _keep)
            ? this.selectedComponentId
            : selectedComponentId as String?,
        newOp: newOp ?? this.newOp,
        notice: identical(notice, _keep) ? this.notice : notice as String?,
        rev: bump ? rev + 1 : rev,
      );
}

/// Drives mask creation/editing. Live interaction (drawing, dragging,
/// slider scrubbing) is "transient": it reaches the GPU immediately but
/// only becomes ONE history entry when the gesture ends.
class MaskController extends StateNotifier<MaskToolState> {
  MaskController(this._ref) : super(const MaskToolState());
  final Ref _ref;

  MaskModel? _transient;

  // What the engine's brush layer currently holds.
  String? _syncedMaskId;
  List<BrushStroke>? _syncedStrokes;

  // Brush gesture.
  DabGenerator? _gen;
  List<StrokePoint> _pts = [];
  BrushSettings? _strokeSettings;
  bool _drawing = false;

  // Shape gesture.
  Offset? _shapeStart;
  String? _shapeId;
  MaskModel? _shapeBase;

  RenderEngine get _engine => _ref.read(engineProvider);
  EditProject? get _project => _ref.read(editorProvider).project;
  EngineImageInfo? get _img => _ref.read(editorProvider).image;
  double get aspect {
    final i = _img;
    return i == null ? 1.0 : i.width / i.height;
  }

  MaskModel? get effectiveMask {
    if (_transient != null) return _transient;
    final id = state.activeMaskId;
    if (id == null) return null;
    for (final m in _project?.graph.masks ?? const <MaskModel>[]) {
      if (m.id == id) return m;
    }
    return null;
  }

  MaskComponent? get selectedComponent =>
      effectiveMask?.component(state.selectedComponentId);

  // ---------- simple state ----------
  void selectTool(MaskTool t) => state = state.copyWith(tool: t, notice: null);
  void setBrush(BrushSettings b) => state = state.copyWith(brush: b);
  void setNewOp(MaskOp op) => state = state.copyWith(newOp: op);

  void setOverlay({double? opacity, bool? visible}) {
    state = state.copyWith(overlayOpacity: opacity, overlayVisible: visible);
    syncEngine();
  }

  void selectComponent(String? id) {
    state = state.copyWith(selectedComponentId: id);
  }

  void newMask() {
    _transient = null;
    state = state.copyWith(
        activeMaskId: null, selectedComponentId: null, bump: true);
    syncEngine();
  }

  // ---------- engine sync ----------
  void resetEngineCache() {
    _syncedMaskId = null;
    _syncedStrokes = null;
  }

  /// Pushes the effective mask to the GPU, replaying brush strokes only when
  /// the engine's brush layer is out of date.
  void syncEngine() {
    final img = _img;
    if (img == null) return;
    final mask = effectiveMask;
    final strokes = mask?.brush?.strokes;
    final id = mask?.id;
    if (_syncedMaskId != id || !identical(_syncedStrokes, strokes)) {
      _engine.clearBrush();
      if (strokes != null) {
        for (final s in strokes) {
          _replay(s);
        }
      }
      _syncedMaskId = id;
      _syncedStrokes = strokes;
    }
    _engine.setMaskState(MaskRenderState(
      components: (mask != null && mask.enabled) ? mask.components : const [],
      overlayOpacity: state.overlayOpacity,
      showOverlay: state.overlayVisible && mask != null,
    ));
  }

  void _replay(BrushStroke s) {
    final dabs = DabGenerator.generate(s, aspect);
    _engine.beginStroke(erase: s.erase, opacity: s.opacity, feather: s.feather);
    const chunk = 4096;
    for (var i = 0; i < dabs.length; i += chunk) {
      _engine.addDabs(packDabs(dabs.sublist(i, math.min(i + chunk, dabs.length))));
    }
    _engine.endStroke();
  }

  // ---------- helpers ----------
  MaskModel _baseMask() {
    final existing = effectiveMask;
    if (existing != null) return existing;
    final n = (_project?.graph.masks.length ?? 0) + 1;
    return MaskModel(id: newId(), name: 'Mask $n');
  }

  Future<void> _commitMask(MaskModel m) async {
    final p = _project;
    if (p == null) return;
    final masks = [...p.graph.masks];
    final i = masks.indexWhere((x) => x.id == m.id);
    if (i >= 0) {
      masks[i] = m;
    } else {
      masks.add(m);
    }
    _transient = null;
    state = state.copyWith(activeMaskId: m.id, bump: true);
    await _ref
        .read(editorProvider.notifier)
        .commit(p.copyWith(graph: p.graph.copyWith(masks: masks)));
  }

  void _setTransient(MaskModel m) {
    _transient = m;
    state = state.copyWith(activeMaskId: m.id, bump: true);
    syncEngine();
  }

  bool _hasRoom(MaskModel m, {required bool newComponent}) {
    if (newComponent && m.components.length >= kMaxMaskComponents) {
      state = state.copyWith(
          notice: 'A mask can hold at most $kMaxMaskComponents components.');
      return false;
    }
    return true;
  }

  // ---------- gestures (uv = image-normalized point) ----------
  void gestureStart(Offset uv) {
    switch (state.tool) {
      case MaskTool.brush:
        _brushStart(uv);
      case MaskTool.radial:
      case MaskTool.linear:
        _shapeBegin(uv);
      case MaskTool.none:
        break;
    }
  }

  void gestureMove(Offset uv) {
    if (_drawing) {
      _pts.add(StrokePoint(uv.dx, uv.dy));
      final d = _gen!.add(uv);
      if (d.isNotEmpty) _engine.addDabs(packDabs(d));
    } else if (_shapeStart != null) {
      _shapeUpdate(uv);
    }
  }

  Future<void> gestureEnd() async {
    if (_drawing) {
      await _brushEnd();
    } else if (_shapeStart != null) {
      await _shapeEnd();
    }
  }

  /// A second finger landed: abandon the in-progress gesture.
  void gestureCancel() {
    if (_drawing) {
      _engine.cancelStroke();
      _drawing = false;
      _transient = null;
      state = state.copyWith(bump: true);
      syncEngine();
    }
    if (_shapeStart != null) {
      _shapeStart = null;
      _transient = null;
      state = state.copyWith(bump: true);
      syncEngine();
    }
  }

  // ---------- brush ----------
  void _brushStart(Offset uv) {
    var m = _baseMask();
    if (m.brush == null) {
      if (!_hasRoom(m, newComponent: true)) return;
      m = m.upsert(BrushComponent(id: newId()));
    }
    _transient = m;
    state = state.copyWith(
        activeMaskId: m.id, selectedComponentId: m.brush!.id, bump: true);
    syncEngine(); // replays brush if needed, BEFORE the stroke begins

    final b = state.brush;
    _strokeSettings = b;
    _gen = DabGenerator(diameter: b.size, flow: b.flow, aspect: aspect);
    _pts = [StrokePoint(uv.dx, uv.dy)];
    _drawing = true;
    _engine.beginStroke(erase: b.erase, opacity: b.opacity, feather: b.feather);
    _engine.addDabs(packDabs(_gen!.add(uv)));
  }

  Future<void> _brushEnd() async {
    final tail = _gen!.finish();
    if (tail.isNotEmpty) _engine.addDabs(packDabs(tail));
    _engine.endStroke();
    _drawing = false;

    final b = _strokeSettings!;
    final stroke = BrushStroke(
      erase: b.erase,
      size: b.size,
      feather: b.feather,
      flow: b.flow,
      opacity: b.opacity,
      points: List.unmodifiable(_pts),
    );
    final mask = _transient!;
    final brush = mask.brush!;
    final strokes = [...brush.strokes, stroke];
    final next = mask.upsert(brush.copyWith(strokes: strokes));
    // The GPU already holds this stroke: mark synced so no replay happens.
    final committedBrush = next.brush!.strokes;
    _syncedMaskId = next.id;
    _syncedStrokes = committedBrush;
    await _commitMask(next);
  }

  // ---------- shapes ----------
  void _shapeBegin(Offset uv) {
    final base = _baseMask();
    if (!_hasRoom(base, newComponent: true)) return;
    _shapeBase = base;
    _shapeStart = uv;
    _shapeId = newId();
  }

  double _distW(Offset a, Offset b) {
    final dx = b.dx - a.dx;
    final dy = (b.dy - a.dy) / aspect;
    return math.sqrt(dx * dx + dy * dy);
  }

  MaskComponent _shapeFor(Offset start, Offset uv, {required bool finalize}) {
    if (state.tool == MaskTool.radial) {
      var r = _distW(start, uv);
      if (finalize && r < 0.004) r = 0.12; // a tap makes a default-size shape
      r = math.max(r, 0.004);
      return RadialComponent(
          id: _shapeId!,
          op: state.newOp,
          center: start,
          radiusX: r,
          radiusY: r);
    }
    var end = uv;
    if (finalize && _distW(start, uv) < 0.01) {
      end = Offset(start.dx, start.dy + 0.2 * aspect); // default vertical ramp
    }
    return LinearComponent(
        id: _shapeId!, op: state.newOp, start: start, end: end);
  }

  void _shapeUpdate(Offset uv) {
    final start = _shapeStart!;
    if (state.tool == MaskTool.linear && _distW(start, uv) < 1e-4) return;
    _setTransient(_shapeBase!.upsert(_shapeFor(start, uv, finalize: false)));
  }

  Future<void> _shapeEnd() async {
    final start = _shapeStart!;
    final t = _transient;
    final comp = (t != null && t.component(_shapeId) != null)
        ? t.component(_shapeId)!
        : _shapeFor(start, start, finalize: true);
    var finalComp = comp;
    // Finalize tiny drags with default sizes.
    if (comp is RadialComponent && comp.radiusX <= 0.004) {
      finalComp = _shapeFor(start, start, finalize: true);
    } else if (comp is LinearComponent && _distW(comp.start, comp.end) < 0.01) {
      finalComp = _shapeFor(start, start, finalize: true);
    }
    final next = _shapeBase!.upsert(finalComp);
    _shapeStart = null;
    state = state.copyWith(selectedComponentId: finalComp.id);
    await _commitMask(next);
  }

  // ---------- editing the selected component ----------
  /// Call when a slider scrub begins.
  void beginEdit() {
    _transient ??= effectiveMask;
  }

  /// Live edit (GPU only). Commit with [endEdit].
  void updateSelected(MaskComponent Function(MaskComponent) change) {
    final m = effectiveMask;
    final c = m?.component(state.selectedComponentId);
    if (m == null || c == null) return;
    _setTransient(m.upsert(change(c)));
  }

  Future<void> endEdit() async {
    final t = _transient;
    if (t == null) return;
    await _commitMask(t);
  }

  Future<void> setSelectedOp(MaskOp op) async {
    final m = effectiveMask;
    final c = m?.component(state.selectedComponentId);
    if (m == null || c == null) return;
    await _commitMask(m.upsert(c.withCommon(op: op)));
  }

  Future<void> toggleSelectedInvert() async {
    final m = effectiveMask;
    final c = m?.component(state.selectedComponentId);
    if (m == null || c == null) return;
    await _commitMask(m.upsert(c.withCommon(invert: !c.invert)));
  }

  Future<void> deleteSelected() async {
    final m = effectiveMask;
    final id = state.selectedComponentId;
    if (m == null || id == null) return;
    state = state.copyWith(selectedComponentId: null);
    await _commitMask(m.remove(id));
  }
}

final maskProvider =
    StateNotifierProvider<MaskController, MaskToolState>((ref) {
  final c = MaskController(ref);
  ref.listen<EditProject?>(
      editorProvider.select((s) => s.project), (_, __) => c.syncEngine());
  ref.listen<EngineImageInfo?>(editorProvider.select((s) => s.image), (_, __) {
    c.resetEngineCache();
    c.syncEngine();
  });
  return c;
});
