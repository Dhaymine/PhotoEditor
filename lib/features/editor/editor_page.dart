import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../masks/mask_controller.dart';
import '../masks/mask_panel.dart';
import 'editor_controller.dart';
import 'viewport_math.dart';

class EditorPage extends ConsumerStatefulWidget {
  const EditorPage({super.key});
  @override
  ConsumerState<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends ConsumerState<EditorPage> {
  ViewportState? _vp;

  // Pointer bookkeeping: one finger = active tool (or pan), two = pan/zoom.
  final Map<int, Offset> _pointers = {};
  bool _toolActive = false;
  bool _locked = false; // a 2nd finger touched: no tool until all lift
  Offset _lastFocal = Offset.zero;
  double _lastDist = 0;

  Future<void> _pick() async {
    final f = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (f != null) {
      _vp = null;
      await ref.read(editorProvider.notifier).importImage(f.path);
    }
  }

  void _setVp(ViewportState vp) {
    _vp = vp;
    ref.read(engineProvider).setViewTransform(vp.toTransform());
  }

  void _baseline() {
    final ps = _pointers.values.take(2).toList();
    _lastFocal = (ps[0] + ps[1]) / 2;
    _lastDist = (ps[0] - ps[1]).distance;
  }

  void _down(PointerDownEvent e) {
    final vp = _vp;
    if (vp == null) return;
    _pointers[e.pointer] = e.localPosition;
    final masks = ref.read(maskProvider.notifier);
    final tool = ref.read(maskProvider).tool;
    if (_pointers.length == 1 && !_locked && tool != MaskTool.none) {
      _toolActive = true;
      masks.gestureStart(vp.viewToNormalized(e.localPosition));
    } else if (_pointers.length >= 2) {
      if (_toolActive) {
        _toolActive = false;
        masks.gestureCancel();
      }
      _locked = true;
      _baseline();
    }
  }

  void _move(PointerMoveEvent e) {
    final vp = _vp;
    if (vp == null || !_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length >= 2) {
      final ps = _pointers.values.take(2).toList();
      final focal = (ps[0] + ps[1]) / 2;
      final dist = (ps[0] - ps[1]).distance;
      var next = vp.panBy(focal - _lastFocal);
      if (_lastDist > 0 && dist > 0) {
        next = next.zoomAround(focal, dist / _lastDist);
      }
      _lastFocal = focal;
      _lastDist = dist;
      _setVp(next);
    } else if (_toolActive) {
      ref
          .read(maskProvider.notifier)
          .gestureMove(vp.viewToNormalized(e.localPosition));
    } else {
      _setVp(vp.panBy(e.delta));
    }
  }

  void _up(PointerEvent e) {
    _pointers.remove(e.pointer);
    if (_pointers.length == 2) _baseline();
    if (_pointers.isEmpty) {
      if (_toolActive) {
        _toolActive = false;
        ref.read(maskProvider.notifier).gestureEnd();
      }
      _locked = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(editorProvider);
    final c = ref.read(editorProvider.notifier);
    final engine = ref.read(engineProvider);

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        toolbarHeight: 44,
        actions: [
          IconButton(
              tooltip: 'Open photo',
              icon: const Icon(Icons.add_photo_alternate_outlined),
              onPressed: _pick),
          IconButton(
              tooltip: 'Undo',
              icon: const Icon(Icons.undo),
              onPressed: s.canUndo ? c.undo : null),
          IconButton(
              tooltip: 'Redo',
              icon: const Icon(Icons.redo),
              onPressed: s.canRedo ? c.redo : null),
          // Hold to see the image without the overlay.
          Listener(
            onPointerDown: (_) => c.setShowOriginal(true),
            onPointerUp: (_) => c.setShowOriginal(false),
            onPointerCancel: (_) => c.setShowOriginal(false),
            child: const Padding(
                padding: EdgeInsets.all(12), child: Icon(Icons.compare)),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: s.loading
                  ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                  : s.image == null
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (s.error != null)
                                Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Text(s.error!,
                                      style: const TextStyle(
                                          color: Colors.redAccent)),
                                ),
                              OutlinedButton(
                                  onPressed: _pick,
                                  child: const Text('Open photo')),
                            ],
                          ),
                        )
                      : LayoutBuilder(builder: (context, box) {
                          final img = s.image!;
                          final imageSize =
                              Size(img.width.toDouble(), img.height.toDouble());
                          final viewport = Size(box.maxWidth, box.maxHeight);
                          if (_vp == null || _vp!.viewportSize != viewport) {
                            _vp = ViewportState.fit(imageSize, viewport);
                            final dpr = MediaQuery.of(context).devicePixelRatio;
                            engine.resizeViewport(
                                (viewport.width * dpr).round(),
                                (viewport.height * dpr).round());
                            engine.setViewTransform(_vp!.toTransform());
                          }
                          return Listener(
                            behavior: HitTestBehavior.opaque,
                            onPointerDown: _down,
                            onPointerMove: _move,
                            onPointerUp: _up,
                            onPointerCancel: _up,
                            child: Texture(textureId: img.textureId),
                          );
                        }),
            ),
            if (s.image != null) const MaskPanel(),
          ],
        ),
      ),
    );
  }
}
