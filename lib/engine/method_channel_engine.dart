import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'engine_api.dart';

/// Dart side of the native bridge. Channel `masking_editor/engine` is
/// implemented by the Android plugin (iOS comes later). Calls are applied
/// natively in the order they are sent.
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
  void setScene(SceneState s) {
    _ch.invokeMethod('setScene', {
      'masks': [
        for (final m in s.masks)
          {
            'id': m.id,
            'components': [for (final c in m.components) c.toEngine()],
            'adj': m.adjustments.toEngine(),
          }
      ],
      'overlayId': s.overlayMaskId,
      'overlayComponents': [for (final c in s.overlayComponents) c.toEngine()],
      'overlay': s.overlayOpacity,
      'showOverlay': s.showOverlay,
    });
  }

  @override
  void beginStroke({
    required String maskId,
    required bool erase,
    required double opacity,
    required double feather,
  }) {
    _ch.invokeMethod('beginStroke', {
      'maskId': maskId,
      'erase': erase,
      'opacity': opacity,
      'feather': feather,
    });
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
  void clearBrush(String maskId) {
    _ch.invokeMethod('clearBrush', {'maskId': maskId});
  }

  @override
  void dropBrush(String maskId) {
    _ch.invokeMethod('dropBrush', {'maskId': maskId});
  }

  @override
  Future<void> close() => _ch.invokeMethod('close');
}
