import 'dart:typed_data';
import 'dart:ui';

import '../core/masks/mask_adjustments.dart';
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

/// View transform: maps image pixels to viewport pixels. Flutter owns
/// gestures; the engine owns rendering. Mask geometry is always stored in
/// image-normalized space, so it cannot drift when the view changes.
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

/// One mask that changes pixels (enabled, non-identity adjustments).
class SceneMask {
  const SceneMask({
    required this.id,
    required this.components,
    required this.adjustments,
  });
  final String id;
  final List<MaskComponent> components;
  final MaskAdjustments adjustments;
}

/// Everything the engine draws, other than the image and brush layers.
/// Masks are applied in list order.
class SceneState {
  const SceneState({
    this.masks = const [],
    this.overlayMaskId,
    this.overlayComponents = const [],
    this.overlayOpacity = 0.55,
    this.showOverlay = false,
  });
  final List<SceneMask> masks;

  /// The mask whose selection is shown in red (display only, never exported).
  final String? overlayMaskId;
  final List<MaskComponent> overlayComponents;
  final double overlayOpacity;
  final bool showOverlay;
}

/// Contract implemented natively (GLES on Android; Metal on iOS later).
/// The engine is a stateless renderer of an edit graph; Dart owns state.
abstract class RenderEngine {
  /// Decode [path] (honoring EXIF), upload to GPU, return texture.
  Future<EngineImageInfo> openImage(String path);

  /// Resize the output texture to the viewport (physical pixels).
  Future<void> resizeViewport(int widthPx, int heightPx);

  /// Update pan/zoom. Fire-and-forget; must not block the UI thread.
  void setViewTransform(ViewTransform t);

  /// Show the image without any edits or overlay (before/after).
  void setShowOriginal(bool value);

  void setScene(SceneState state);

  /// Brush layers are per mask id. A stroke is: beginStroke, addDabs*,
  /// endStroke (or cancelStroke). Dabs are packed [x, y, radius, alpha].
  void beginStroke({
    required String maskId,
    required bool erase,
    required double opacity,
    required double feather,
  });
  void addDabs(Float32List dabs);
  void endStroke();
  void cancelStroke();

  /// Empty (and create if needed) the brush layer of [maskId].
  void clearBrush(String maskId);

  /// Free the brush layer of [maskId].
  void dropBrush(String maskId);

  Future<void> close();
}
