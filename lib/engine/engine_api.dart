import 'dart:typed_data';
import 'dart:ui';

import '../core/masks/mask_model.dart';

/// Result of opening an image in the native engine.
class EngineImageInfo {
  const EngineImageInfo({
    required this.textureId,
    required this.width,
    required this.height,
    required this.orientation,
    this.colorSpaceName = 'unknown',
  });

  /// Flutter external-texture id to show with a [Texture] widget.
  final int textureId;

  /// Oriented pixel size of the source (EXIF applied).
  final int width;
  final int height;
  final int orientation;
  final String colorSpaceName;
}

/// View transform: maps image-normalized coordinates (0..1) to viewport
/// pixels. Flutter owns gestures; the engine owns rendering. Mask geometry
/// is always stored in image-normalized space, so it cannot drift when the
/// view changes.
class ViewTransform {
  const ViewTransform({
    required this.scale,
    required this.offset,
    required this.viewportSize,
  });

  /// Viewport pixels per source image pixel.
  final double scale;

  /// Viewport position of the image's top-left corner, in pixels.
  final Offset offset;
  final Size viewportSize;

  Map<String, Object> toMap() => {
        'scale': scale,
        'offsetX': offset.dx,
        'offsetY': offset.dy,
        'viewportW': viewportSize.width,
        'viewportH': viewportSize.height,
      };
}

/// What the engine needs to draw the active mask's overlay.
class MaskRenderState {
  const MaskRenderState({
    this.components = const [],
    this.overlayOpacity = 0.55,
    this.showOverlay = false,
  });
  final List<MaskComponent> components;
  final double overlayOpacity;
  final bool showOverlay;
}

/// Contract implemented natively (Metal on iOS, GLES 3.1 on Android).
/// The engine is a stateless renderer of an edit graph; Dart owns state.
abstract class RenderEngine {
  /// Decode [path] (honoring ICC + EXIF), upload to GPU, return texture.
  Future<EngineImageInfo> openImage(String path);

  /// Resize the output texture to the viewport (physical pixels).
  Future<void> resizeViewport(int widthPx, int heightPx);

  /// Update pan/zoom. Fire-and-forget; must not block the UI thread.
  void setViewTransform(ViewTransform t);

  /// Show the unedited original (before/after). Phase 1: only state.
  void setShowOriginal(bool value);

  /// Active mask (shapes are evaluated analytically in the shader).
  void setMaskState(MaskRenderState state);

  /// Brush layer. A stroke is: beginStroke, addDabs*, endStroke (or cancel).
  /// Dabs are packed [x, y, radius, alpha] floats (see packDabs).
  void beginStroke(
      {required bool erase, required double opacity, required double feather});
  void addDabs(Float32List dabs);
  void endStroke();
  void cancelStroke();
  void clearBrush();

  Future<void> close();
}
