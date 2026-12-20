# Phase 2 status

Android only. Neither Flutter nor Android tooling was available where this was
written: NOTHING here has been compiled or run. The first CI run is the first
compile. Expect a few fix-up rounds; send me the failing log.

## How to build
1. Commit this folder to your repo root. 2. Push. The workflow bootstraps the
platform folders (`tools/bootstrap_platforms.sh`), runs analyze + tests, builds
`app-release.apk`, and uploads it as an artifact. Install it on an Android 10+ phone.

## Implemented
- Mask model (radial / linear / brush components, add/subtract/intersect, invert), JSON-persisted in the project
- CPU reference math (`mask_math.dart`) pinned by tests; GLSL mirrors it
- Brush: smooth dab generation, GPU accumulation (flow within stroke, opacity per stroke), add/erase, size, feather, flow, opacity, live preview while drawing, deterministic replay from stored vector strokes
- Radial (drag to create; width, height, rotation, feather, X, Y sliders) and linear (drag to create; rotation, width, feather, X, Y)
- Red overlay with adjustable opacity and hide/show; hold the compare button to hide it
- Two-finger pan/zoom up to 32x; a second finger cancels an in-progress stroke
- One history entry per gesture/scrub; undo/redo rebuilds the GPU brush layer

## Known limitations (real, not hidden)
- Brush layer resolution = decoded proxy (<= 4096 px long side). Radial/linear are analytic and exact at any zoom; brush edges soften at deep zoom. Re-rasterizing at view resolution is Phase 6.
- Pen pressure is stored but unused. Dabs cross the platform channel, not FFI; if brush latency is bad on-device, that's the first thing to change.
- Working space is sRGB 8-bit (wide-gamut sources are clipped to sRGB). Linear/RGBA16F pipeline arrives with Phase 3 adjustments.
- Mask overlay shows only the active mask. Multi-mask list/management is Phase 5.
- Max 8 components per mask.
- No iOS engine yet: the iOS app builds but cannot display images.
- Mask appearance on screen is untested on real devices.

## Test it (please report back)
Brush: tap = round dab; slow vs fast strokes have even spacing; flow < 100 builds
up inside one stroke but opacity caps it; erase removes; undo removes exactly one
stroke. Zoom to 8x and draw at the edge of the photo: the stroke must land under
your finger. Radial/linear: drag, then scrub every slider.
