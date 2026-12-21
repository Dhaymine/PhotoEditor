import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/masks/mask_adjustments.dart';
import '../../core/masks/mask_math.dart';
import '../../core/masks/mask_model.dart';
import '../editor/editor_controller.dart';
import 'mask_controller.dart';

const double kPanelHeight = 300;
const _panelBg = Color(0xFF151517);
const _dim = Color(0xFF8E8E93);

class MaskPanel extends ConsumerWidget {
  const MaskPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final st = ref.watch(maskProvider);
    ref.watch(editorProvider); // rebuild on project changes (undo/redo)
    final c = ref.read(maskProvider.notifier);
    final mask = c.effectiveMask;
    final sel = c.selectedComponent;

    return Container(
      height: kPanelHeight,
      color: _panelBg,
      child: Column(
        children: [
          _tabRow(st, c),
          if (st.tab == PanelTab.mask) ...[
            _toolRow(st, c),
            _componentRow(mask, st, c),
          ],
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              children: [
                if (st.notice != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(st.notice!,
                        style: const TextStyle(
                            color: Colors.orangeAccent, fontSize: 12)),
                  ),
                if (st.tab == PanelTab.light)
                  ..._adjustmentControls(mask, c, color: false)
                else if (st.tab == PanelTab.color)
                  ..._adjustmentControls(mask, c, color: true)
                else ...[
                  if (st.tool == MaskTool.brush)
                    ..._brushControls(st, c)
                  else if (sel is RadialComponent)
                    ..._radialControls(sel, c)
                  else if (sel is LinearComponent)
                    ..._linearControls(sel, c)
                  else
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                          'Pick Brush, Radial or Linear, then touch the photo. '
                          'Use two fingers to pan and zoom.',
                          style: TextStyle(color: _dim, fontSize: 12)),
                    ),
                  ParamSlider(
                    label: 'Overlay',
                    value: st.overlayOpacity * 100,
                    min: 0,
                    max: 100,
                    onChanged: (v) => c.setOverlay(opacity: v / 100),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabRow(MaskToolState st, MaskController c) {
    Widget tab(String label, PanelTab t) => TextButton(
          onPressed: () => c.selectTab(t),
          child: Text(label,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: st.tab == t ? FontWeight.w600 : FontWeight.normal,
                  color: st.tab == t ? Colors.white : _dim)),
        );
    return SizedBox(
      height: 44,
      child: Row(
        children: [
          const SizedBox(width: 8),
          tab('Mask', PanelTab.mask),
          tab('Light', PanelTab.light),
          tab('Color', PanelTab.color),
          const Spacer(),
          IconButton(
            tooltip: 'New mask',
            icon: const Icon(Icons.add_circle_outline),
            onPressed: c.newMask,
          ),
          IconButton(
            tooltip: st.overlayVisible ? 'Hide overlay' : 'Show overlay',
            icon: Icon(st.overlayVisible
                ? Icons.visibility
                : Icons.visibility_off_outlined),
            onPressed: () => c.setOverlay(visible: !st.overlayVisible),
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  /// Sliders for the active mask. Double-tap a label to reset that slider.
  List<Widget> _adjustmentControls(MaskModel? mask, MaskController c,
      {required bool color}) {
    if (mask == null) {
      return const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Text(
              'Create a mask first (Mask tab), then adjust it here. '
              'Adjustments only affect the selected area.',
              style: TextStyle(color: _dim, fontSize: 12)),
        ),
      ];
    }
    final a = mask.adjustments;

    Widget adj(String label, double value, double lo, double hi,
        MaskAdjustments Function(MaskAdjustments, double) apply,
        {int decimals = 0, double scale = 100}) {
      return ParamSlider(
        label: label,
        value: value * scale,
        min: lo,
        max: hi,
        decimals: decimals,
        onStart: c.beginEdit,
        onEnd: c.endEdit,
        onChanged: (v) => c.updateAdjustments((x) => apply(x, v / scale)),
        onReset: () async {
          c.beginEdit();
          c.updateAdjustments((x) => apply(x, 0));
          await c.endEdit();
        },
      );
    }

    final reset = Align(
      alignment: Alignment.centerRight,
      child: TextButton(
        onPressed: a.isIdentity ? null : () => c.resetAdjustments(color: color),
        child: Text(color ? 'Reset color' : 'Reset light',
            style: const TextStyle(fontSize: 12)),
      ),
    );

    if (color) {
      return [
        adj('Saturation', a.saturation, -100, 100,
            (x, v) => x.copyWith(saturation: v)),
        reset,
      ];
    }
    return [
      adj('Exposure', a.exposure, -5, 5, (x, v) => x.copyWith(exposure: v),
          decimals: 2, scale: 1),
      adj('Brightness', a.brightness, -100, 100,
          (x, v) => x.copyWith(brightness: v)),
      adj('Contrast', a.contrast, -100, 100, (x, v) => x.copyWith(contrast: v)),
      adj('Highlights', a.highlights, -100, 100,
          (x, v) => x.copyWith(highlights: v)),
      adj('Shadows', a.shadows, -100, 100, (x, v) => x.copyWith(shadows: v)),
      adj('Whites', a.whites, -100, 100, (x, v) => x.copyWith(whites: v)),
      adj('Blacks', a.blacks, -100, 100, (x, v) => x.copyWith(blacks: v)),
      adj('Black Point', a.blackPoint, -100, 100,
          (x, v) => x.copyWith(blackPoint: v)),
      reset,
    ];
  }

  Widget _toolRow(MaskToolState st, MaskController c) {
    Widget tool(IconData i, String label, MaskTool t) => _ToolButton(
        icon: i, label: label, active: st.tool == t, onTap: () => c.selectTool(t));
    Widget op(String label, MaskOp o) => Padding(
          padding: const EdgeInsets.only(left: 4),
          child: ChoiceChip(
            label: Text(label),
            selected: st.newOp == o,
            visualDensity: VisualDensity.compact,
            onSelected: (_) => c.setNewOp(o),
          ),
        );
    return SizedBox(
      height: 56,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        children: [
          tool(Icons.pan_tool_alt_outlined, 'Move', MaskTool.none),
          tool(Icons.brush, 'Brush', MaskTool.brush),
          tool(Icons.radio_button_unchecked, 'Radial', MaskTool.radial),
          tool(Icons.gradient, 'Linear', MaskTool.linear),
          const SizedBox(width: 8),
          Center(child: Text('New:', style: TextStyle(color: _dim, fontSize: 12))),
          op('Add', MaskOp.add),
          op('Subtract', MaskOp.subtract),
          op('Intersect', MaskOp.intersect),
        ],
      ),
    );
  }

  Widget _componentRow(MaskModel? mask, MaskToolState st, MaskController c) {
    if (mask == null || mask.components.isEmpty) {
      return const SizedBox(height: 8);
    }
    final sel = c.selectedComponent;
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          Center(
              child: Text(mask.name,
                  style: const TextStyle(color: _dim, fontSize: 12))),
          const SizedBox(width: 8),
          for (final comp in mask.components)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: ChoiceChip(
                visualDensity: VisualDensity.compact,
                label: Text(
                    '${_opSign(comp.op)}${comp.invert ? '~' : ''} ${_name(comp)}'),
                selected: comp.id == st.selectedComponentId,
                onSelected: (_) {
                  c.selectComponent(comp.id);
                  if (comp is RadialComponent) c.selectTool(MaskTool.radial);
                  if (comp is LinearComponent) c.selectTool(MaskTool.linear);
                  if (comp is BrushComponent) c.selectTool(MaskTool.brush);
                },
              ),
            ),
          if (sel != null) ...[
            const SizedBox(width: 4),
            for (final o in MaskOp.values)
              Padding(
                padding: const EdgeInsets.only(right: 2),
                child: TextButton(
                  onPressed: () => c.setSelectedOp(o),
                  child: Text(_opSign(o),
                      style: TextStyle(
                          fontWeight:
                              sel.op == o ? FontWeight.bold : FontWeight.normal,
                          color: sel.op == o ? Colors.white : _dim)),
                ),
              ),
            TextButton(
                onPressed: c.toggleSelectedInvert,
                child: Text('Invert',
                    style: TextStyle(color: sel.invert ? Colors.white : _dim))),
            IconButton(
                tooltip: 'Delete component',
                icon: const Icon(Icons.delete_outline, size: 20),
                onPressed: c.deleteSelected),
          ],
        ],
      ),
    );
  }

  static String _opSign(MaskOp o) =>
      o == MaskOp.add ? '+' : (o == MaskOp.subtract ? '−' : '∩');
  static String _name(MaskComponent c) =>
      c is RadialComponent ? 'Radial' : (c is LinearComponent ? 'Linear' : 'Brush');

  List<Widget> _brushControls(MaskToolState st, MaskController c) {
    final b = st.brush;
    return [
      ParamSlider(
          label: 'Size',
          value: b.size * 100,
          min: 0.5,
          max: 40,
          decimals: 1,
          onChanged: (v) => c.setBrush(b.copyWith(size: v / 100))),
      ParamSlider(
          label: 'Feather',
          value: b.feather * 100,
          min: 0,
          max: 100,
          onChanged: (v) => c.setBrush(b.copyWith(feather: v / 100))),
      ParamSlider(
          label: 'Flow',
          value: b.flow * 100,
          min: 1,
          max: 100,
          onChanged: (v) => c.setBrush(b.copyWith(flow: v / 100))),
      ParamSlider(
          label: 'Opacity',
          value: b.opacity * 100,
          min: 1,
          max: 100,
          onChanged: (v) => c.setBrush(b.copyWith(opacity: v / 100))),
      SizedBox(
        height: 36,
        child: Row(children: [
          const Text('Erase', style: TextStyle(fontSize: 13)),
          const Spacer(),
          Switch(
              value: b.erase,
              onChanged: (v) => c.setBrush(b.copyWith(erase: v))),
        ]),
      ),
    ];
  }

  List<Widget> _radialControls(RadialComponent r, MaskController c) {
    void live(RadialComponent Function(RadialComponent) f) =>
        c.updateSelected((x) => f(x as RadialComponent));
    ParamSlider s(String l, double v, double lo, double hi,
            RadialComponent Function(RadialComponent, double) f,
            {int decimals = 0}) =>
        ParamSlider(
            label: l,
            value: v,
            min: lo,
            max: hi,
            decimals: decimals,
            onStart: c.beginEdit,
            onEnd: c.endEdit,
            onChanged: (nv) => live((x) => f(x, nv)));
    return [
      s('Width', r.radiusX * 200, 1, 200, (x, v) => x.copyWith(radiusX: v / 200)),
      s('Height', r.radiusY * 200, 1, 200, (x, v) => x.copyWith(radiusY: v / 200)),
      s('Rotation', r.rotation * 180 / math.pi, -180, 180,
          (x, v) => x.copyWith(rotation: v * math.pi / 180)),
      s('Feather', r.feather * 100, 0, 100, (x, v) => x.copyWith(feather: v / 100)),
      s('X', r.center.dx * 100, 0, 100,
          (x, v) => x.copyWith(center: Offset(v / 100, x.center.dy)), decimals: 1),
      s('Y', r.center.dy * 100, 0, 100,
          (x, v) => x.copyWith(center: Offset(x.center.dx, v / 100)), decimals: 1),
    ];
  }

  List<Widget> _linearControls(LinearComponent l, MaskController c) {
    final a = c.aspect;
    final center = linearCenter(l);
    final angle = linearAngle(l, a);
    final len = linearLength(l, a);
    void live(LinearComponent Function(LinearComponent) f) =>
        c.updateSelected((x) => f(x as LinearComponent));
    ParamSlider s(String label, double v, double lo, double hi,
            LinearComponent Function(LinearComponent, double) f,
            {int decimals = 0}) =>
        ParamSlider(
            label: label,
            value: v,
            min: lo,
            max: hi,
            decimals: decimals,
            onStart: c.beginEdit,
            onEnd: c.endEdit,
            onChanged: (nv) => live((x) => f(x, nv)));
    LinearComponent geo(LinearComponent x,
            {Offset? center, double? angle, double? length}) =>
        linearFromGeometry(x,
            center: center ?? linearCenter(x),
            angle: angle ?? linearAngle(x, a),
            length: length ?? linearLength(x, a),
            aspect: a);
    return [
      s('Rotation', angle * 180 / math.pi, -180, 180,
          (x, v) => geo(x, angle: v * math.pi / 180)),
      s('Width', len * 100, 1, 200, (x, v) => geo(x, length: v / 100)),
      s('Feather', l.feather * 100, 0, 100, (x, v) => x.copyWith(feather: v / 100)),
      s('X', center.dx * 100, 0, 100,
          (x, v) => geo(x, center: Offset(v / 100, linearCenter(x).dy)),
          decimals: 1),
      s('Y', center.dy * 100, 0, 100,
          (x, v) => geo(x, center: Offset(linearCenter(x).dx, v / 100)),
          decimals: 1),
    ];
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton(
      {required this.icon,
      required this.label,
      required this.active,
      required this.onTap});
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = active ? Colors.white : _dim;
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        width: 62,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(color: color, fontSize: 11)),
          ],
        ),
      ),
    );
  }
}

/// Slider with a precise numeric readout.
class ParamSlider extends StatelessWidget {
  const ParamSlider({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.onStart,
    this.onEnd,
    this.onReset,
    this.decimals = 0,
  });

  final String label;
  final double value, min, max;
  final int decimals;
  final ValueChanged<double> onChanged;
  final VoidCallback? onStart;
  final VoidCallback? onEnd;
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 36,
      child: Row(
        children: [
          GestureDetector(
            onDoubleTap: onReset,
            behavior: HitTestBehavior.opaque,
            child: SizedBox(
                width: 78,
                child: Text(label, style: const TextStyle(fontSize: 13))),
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 2,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              ),
              child: Slider(
                value: value.clamp(min, max),
                min: min,
                max: max,
                onChangeStart: onStart == null ? null : (_) => onStart!(),
                onChanged: onChanged,
                onChangeEnd: onEnd == null ? null : (_) => onEnd!(),
              ),
            ),
          ),
          SizedBox(
            width: 48,
            child: Text(value.toStringAsFixed(decimals),
                textAlign: TextAlign.right,
                style: const TextStyle(fontSize: 13, color: _dim)),
          ),
        ],
      ),
    );
  }
}
