import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/masks/dab_generator.dart';
import '../../core/masks/mask_adjustments.dart';
import '../../core/masks/mask_model.dart';
import '../../core/project/project.dart';
import '../../engine/engine_api.dart';
import '../editor/editor_controller.dart';

enum MaskTool { none, brush, radial, linear }

enum PanelTab { mask, light, color }

/// Each mask with a brush layer holds a GPU texture; keep the total bounded
/// until mask management (Phase 5) adds smarter memory handling.
const int kMaxMasks = 8;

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
    this.tab = PanelTab.mask,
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
  final PanelTab tab;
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
    PanelTab? tab,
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
        tab: tab ?? this.tab,
        brush: brush ?? this.brush,
        overlayOpacity: overlayOpacity ?? this.overlayOpacity,
        overlayVisible: overlayVisible ?? this.overlayVisible,
        activeMaskId: identical(activeMaskId, _keep)
            ? this.activeMaskId
            : activeMaskId as String?,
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
  bool _scrubHide = false; // hide the red overlay while scrubbing a slider

  /// What the engine's brush layer holds for each mask id
  /// (null = no brush layer). Identity comparison detects stale layers.
  final Map<String, List<BrushStroke>?> _synced = {};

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
  void selectTool(MaskTool t) =>
      state = state.copyWith(tool: t, tab: PanelTab.mask, notice: null);

  /// Light/Color tabs disable the drawing tools so a stray touch on the photo
  /// can't paint while you are adjusting.
  void selectTab(PanelTab t) => state = state.copyWith(
      tab: t, tool: t == PanelTab.mask ? state.tool : MaskTool.none, notice: null);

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
  void resetEngineCache() => _synced.clear();

  /// Pushes the whole scene to the GPU. Brush layers are replayed only for
  /// masks whose stored strokes differ from what the engine holds.
  void syncEngine() {
    final img = _img;
    if (img == null) return;
    final eff = effectiveMask;

    final masks = <MaskModel>[...(_project?.graph.masks ?? const <MaskModel>[])];
    if (eff != null) {
      final i = masks.indexWhere((m) => m.id == eff.id);
      if (i >= 0) {
        masks[i] = eff;
      } else {
        masks.add(eff);
      }
    }

    final ids = masks.map((m) => m.id).toSet();
    for (final id in _synced.keys.where((k) => !ids.contains(k)).toList()) {
      if (_synced[id] != null) _engine.dropBrush(id);
      _synced.remove(id);
    }

    for (final m in masks) {
      final strokes = m.brush?.strokes;
      final known = _synced.containsKey(m.id);
      if (!known || !identical(_synced[m.id], strokes)) {
        if (strokes == null) {
          if (known && _synced[m.id] != null) _engine.dropBrush(m.id);
        } else {
          _engine.clearBrush(m.id);
          for (final s in strokes) {
            _replay(m.id, s);
          }
        }
        _synced[m.id] = strokes;
      }
    }

    _engine.setScene(SceneState(
      masks: [
        for (final m in masks)
          if (m.enabled && m.components.isNotEmpty && !m.adjustments.isIdentity)
            SceneMask(
                id: m.id,
                components: m.components,
                adjustments: m.adjustments),
      ],
      overlayMaskId: eff?.id,
      overlayComponents:
          (eff != null && eff.enabled) ? eff.components : const [],
      overlayOpacity: state.overlayOpacity,
      showOverlay: state.overlayVisible && eff != null && !_scrubHide,
    ));
  }

  void _replay(String maskId, BrushStroke s) {
    final dabs = DabGenerator.generate(s, aspect);
    _engine.beginStroke(
        maskId: maskId,
        erase: s.erase,
        opacity: s.opacity,
        feather: s.feather);
    const chunk = 4096;
    for (var i = 0; i < dabs.length; i += chunk) {
      _engine
          .addDabs(packDabs(dabs.sublist(i, math.min(i + chunk, dabs.length))));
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

  bool _slotAvailable(MaskModel m) {
    final p = _project;
    if (p == null) return false;
    final exists = p.graph.masks.any((x) => x.id == m.id);
    if (!exists && p.graph.masks.length >= kMaxMasks) {
      state = state.copyWith(
          notice: 'Limit reached: at most $kMaxMasks masks for now.');
      return false;
    }
    return true;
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
    if (!_slotAvailable(m)) return;
    if (m.brush == null) {
      if (!_hasRoom(m, newComponent: true)) return;
      m = m.upsert(BrushComponent(id: newId()));
    }
    _transient = m;
    state = state.copyWith(
        activeMaskId: m.id, selectedComponentId: m.brush!.id, bump: true);
    syncEngine(); // creates/replays this mask's layer BEFORE the stroke begins

    final b = state.brush;
    _strokeSettings = b;
    _gen = DabGenerator(diameter: b.size, flow: b.flow, aspect: aspect);
    _pts = [StrokePoint(uv.dx, uv.dy)];
    _drawing = true;
    _engine.beginStroke(
        maskId: m.id,
        erase: b.erase,
        opacity: b.opacity,
        feather: b.feather);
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
    final next = mask.upsert(brush.copyWith(strokes: [...brush.strokes, stroke]));
    // The GPU already holds this stroke: mark synced so no replay happens.
    _synced[next.id] = next.brush!.strokes;
    await _commitMask(next);
  }

  // ---------- shapes ----------
  void _shapeBegin(Offset uv) {
    final base = _baseMask();
    if (!_slotAvailable(base)) return;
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
    var comp = (t != null && t.component(_shapeId) != null)
        ? t.component(_shapeId)!
        : _shapeFor(start, start, finalize: true);
    if (comp is RadialComponent && comp.radiusX <= 0.004) {
      comp = _shapeFor(start, start, finalize: true);
    } else if (comp is LinearComponent && _distW(comp.start, comp.end) < 0.01) {
      comp = _shapeFor(start, start, finalize: true);
    }
    final next = _shapeBase!.upsert(comp);
    _shapeStart = null;
    state = state.copyWith(selectedComponentId: comp.id);
    await _commitMask(next);
  }

  // ---------- editing the selected component ----------
  /// Call when a slider scrub begins (shape or adjustment).
  void beginEdit() {
    _transient ??= effectiveMask;
    if (state.tab != PanelTab.mask) {
      _scrubHide = true;
      syncEngine();
    }
  }

  /// Live edit (GPU only). Commit with [endEdit].
  void updateSelected(MaskComponent Function(MaskComponent) change) {
    final m = effectiveMask;
    final c = m?.component(state.selectedComponentId);
    if (m == null || c == null) return;
    _setTransient(m.upsert(change(c)));
  }

  /// Live adjustment edit (GPU only). Commit with [endEdit].
  void updateAdjustments(MaskAdjustments Function(MaskAdjustments) change) {
    final m = effectiveMask;
    if (m == null) return;
    _setTransient(m.copyWith(adjustments: change(m.adjustments)));
  }

  Future<void> endEdit() async {
    _scrubHide = false;
    final t = _transient;
    if (t == null) {
      syncEngine();
      return;
    }
    await _commitMask(t);
  }

  /// Reset a whole group of adjustments as one history step.
  Future<void> resetAdjustments({required bool color}) async {
    final m = effectiveMask;
    if (m == null) return;
    await _commitMask(m.copyWith(
        adjustments:
            color ? m.adjustments.resetColor() : m.adjustments.resetLight()));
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
