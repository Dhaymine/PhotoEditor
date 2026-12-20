import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:masking_editor/core/masks/mask_model.dart';
import 'package:masking_editor/core/project/project.dart';

void main() {
  final mask = MaskModel(id: 'm1', name: 'Sky', components: [
    const RadialComponent(
        id: 'a',
        center: Offset(.4, .5),
        radiusX: .2,
        radiusY: .1,
        rotation: .5,
        feather: .3,
        op: MaskOp.add),
    const LinearComponent(
        id: 'b',
        start: Offset(.5, 0),
        end: Offset(.5, .5),
        feather: .8,
        op: MaskOp.subtract,
        invert: true),
    const BrushComponent(id: 'c', op: MaskOp.intersect, strokes: [
      BrushStroke(
          erase: true,
          size: .05,
          feather: .4,
          flow: .7,
          opacity: .9,
          points: [StrokePoint(.1, .2), StrokePoint(.3, .4, .5)]),
    ]),
  ]);

  test('mask JSON round trip preserves everything', () {
    final back = MaskModel.fromJson(
        jsonDecode(jsonEncode(mask.toJson())) as Map<String, dynamic>);
    expect(back.name, 'Sky');
    expect(back.components.length, 3);
    final r = back.components[0] as RadialComponent;
    expect(r.radiusX, .2);
    expect(r.rotation, .5);
    final l = back.components[1] as LinearComponent;
    expect(l.invert, isTrue);
    expect(l.op, MaskOp.subtract);
    final b = back.components[2] as BrushComponent;
    expect(b.strokes.single.erase, isTrue);
    expect(b.strokes.single.points.length, 2);
    expect(b.strokes.single.points[1].pressure, .5);
  });

  test('project with masks survives save/load JSON', () {
    final p = EditProject(
      id: 'p',
      original: const OriginalImageRef(
          relativePath: 'o', sha256: 'h', width: 10, height: 10, orientation: 1),
      graph: EditGraph(masks: [mask]),
    );
    final back = EditProject.fromJson(
        jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>);
    expect(back.graph.masks.single.components.length, 3);
  });

  test('upsert replaces by id and appends new', () {
    final m = mask.upsert(const RadialComponent(
        id: 'a', center: Offset(.1, .1), radiusX: .1, radiusY: .1));
    expect(m.components.length, 3);
    expect((m.components[0] as RadialComponent).center, const Offset(.1, .1));
    expect(m.upsert(const BrushComponent(id: 'z')).components.length, 4);
    expect(m.remove('a').components.length, 2);
  });

  test('engine payload shape', () {
    final e = mask.components[0].toEngine();
    expect(e['type'], 1);
    expect((e['p0'] as List).length, 4);
    expect(mask.components[1].toEngine()['invert'], 1);
    expect(mask.components[2].toEngine()['op'], MaskOp.intersect.index);
  });
}
