# Phase 1 status

## Done (Dart side, written but NOT yet compiled or run)
- Versioned non-destructive project model + bundle store (original copied once, SHA-256 verified on reopen, atomic save)
- Snapshot undo/redo
- Engine contract (`RenderEngine`) and MethodChannel bridge
- Pan/zoom math keeping image-normalized coordinates exact (focal-point zoom, 32x clamp)
- Dark editor workspace: import, texture view, gestures, undo/redo, hold-to-compare
- Unit tests: history, project/store, viewport

## NOT done
- Native engines: iOS (Swift/Metal) and Android (Kotlin/GLES 3.1). The channel
  `masking_editor/engine` has no native handler yet, so the app cannot display
  an image until these exist.
- Platform folders (`flutter create .` must be run), iOS/Android min versions.
- Shader cross-compile pipeline, RGBA16F linear decode, ICC handling.
- Before/after toggle currently only reaches the engine as a flag.

## Next: Phase 1b
1. iOS plugin: ImageIO decode (EXIF + ICC), MTLTexture RGBA16F, CVPixelBuffer-backed FlutterTexture, view-transform render pass.
2. Android plugin: ImageDecoder, GLES 3.1 RGBA16F, SurfaceProducer texture, same render pass.
