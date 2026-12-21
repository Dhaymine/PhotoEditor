# Phase 3 status

Android only. **Nothing has been compiled or run** (Phases 1-3). The first CI
run is the first compile.

## Added
- Per-mask: Exposure (-5..+5 EV), Brightness, Contrast, Highlights, Shadows,
  Whites, Blacks, Black Point, Saturation
- Linear-light pipeline: sRGB texture -> RGBA16F passes, one per mask, at
  viewport resolution -> sRGB + dither. Pixels where the mask is 0 are copied.
- Panel tabs Mask / Light / Color; double-tap a slider label to reset it;
  group reset; one undo step per scrub; red overlay hidden while scrubbing
- Brush layers per mask; adjustments of several masks stack in creation order
- Tests: `test/adjust_math_test.dart` (CPU reference of the shader math)

## Limitations
- CPU tests check the Dart reference, not the GLSL. A GPU-vs-CPU comparison on
  device is still to be written.
- Masks can be created (+) but not yet reselected/managed: that is Phase 5.
  Max 8 masks; each brush layer can use ~25 MB of GPU memory.
- Temperature, Tint, Vibrance and Curves are not shown because they are not
  implemented yet.
- sRGB working gamut; wide-gamut photos are clipped.
- Highlights/Shadows are global tone curves (not edge-aware local tone mapping).
- No export yet (Phase 6). No iOS engine.

## Device checks
1. Radial mask, Exposure +2: only the circle brightens, soft edge, no banding.
2. Outside the mask must not change when toggling compare.
3. Two masks with different adjustments both stay applied.
4. Undo after a slider scrub restores exactly the previous value.
5. Time a slider scrub with 3 or more masks on your phone.
