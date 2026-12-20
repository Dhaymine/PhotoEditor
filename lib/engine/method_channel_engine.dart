import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'engine_api.dart';

/// Dart side of the native bridge.
///
/// Channel `masking_editor/engine` is implemented by the iOS (Swift/Metal)
/// and Android (Kotlin/GLES) plugins. Brush-point batches in Phase 2 will use
/// FFI instead of this channel to avoid per-event message overhead.
class MethodChannelEngine implements RenderEngine {
  static const _ch = MethodChannel('masking_editor/engine');

  @override
  Future<EngineImageInfo> openImage(String path) async {
    final r = await _ch.invokeMapMethod<String, Object?>(
        'openImage', {'path': path});
    if (r == null) throw PlatformException(code: 'open_failed');
    return EngineImageInfo(
      textureId: r['textureId'] as int,
      width: r['width'] as int,
      height: r['height'] as int,
      orientation: r['orientation'] as int,
      colorSpaceName: (r['colorSpace'] as String?) ?? 'unknown',
    );
  }

  @override
  Future<void> resizeViewport(int w, int h) =>
      _ch.invokeMethod('resizeViewport', {'w': w, 'h': h});

  @override
  void setViewTransform(ViewTransform t) {
    _ch.invokeMethod('setViewTransform', t.toMap());
  }

  @override
  void setShowOriginal(bool value) {
    _ch.invokeMethod('setShowOriginal', {'value': value});
  }

  @override
  void setMaskState(MaskRenderState s) {
    _ch.invokeMethod('setMaskState', {
      'components': [for (final c in s.components) c.toEngine()],
      'overlay': s.overlayOpacity,
      'showOverlay': s.showOverlay,
    });
  }

  @override
  void beginStroke(
      {required bool erase, required double opacity, required double feather}) {
    _ch.invokeMethod('beginStroke',
        {'erase': erase, 'opacity': opacity, 'feather': feather});
  }

  @override
  void addDabs(Float32List dabs) {
    _ch.invokeMethod('addDabs', {'data': dabs});
  }

  @override
  void endStroke() {
    _ch.invokeMethod('endStroke');
  }

  @override
  void cancelStroke() {
    _ch.invokeMethod('cancelStroke');
  }

  @override
  void clearBrush() {
    _ch.invokeMethod('clearBrush');
  }

  @override
  Future<void> close() => _ch.invokeMethod('close');
}
