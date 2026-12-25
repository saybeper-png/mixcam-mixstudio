# ADR-006: Clean-Room UX Benchmark & Extension Seams

- **Status:** Accepted (Prototype Implemented in MixStudio Web)
- **Date:** 2026-12-25
- **Context:** While finalizing Stage 1 prototypes, we evaluated publicly documented broadcast workflows from **TopDirector**, **Mavis Camera**, and **Mavis Studio** using strict **clean-room UX benchmarking** (no binary reverse engineering, no copied code, assets, or trade dress).

## Decision

Keep MixCam + MixStudio's original UI/UX and protocol, while reserving 5 lightweight extension seams so advanced broadcast features can be added incrementally without rewriting the core:

1. **`ISourceAdapter` (Slots `1..9`):** Common abstraction for `srt`, `whep`, `ndi`, `uvc`, `media_clip`, and `html5` inputs.
2. **`OverlayStack` / DSK (Downstream Keyer):** Independent z-ordered layers (`scoreboard`, `logo`, `lower_third`, `pip`, `telestration`) with per-layer `visible` flag and global **Clean Feed** toggle.
3. **`camera.control` (WS v0.2 seam):** Context Control Wheel targeting active `PVW` or `PGM` camera (`zoom`, `focus`, `iso`, `ev`, `wb`, and future PTZ pan/tilt). Prototype lives in `StudioProDock.tsx` (local state + UI readout until WS v0.2 schema bump).
4. **`ProgressiveChunkUploader` (C2C seam):** Background upload queue for closed 1-second fMP4 segments during live recording.
5. **`HardwareControlMap`:** Unified shortcut map for keyboard (`1–4`, `Space`, `Enter`, `G`, `D`) and future MIDI / Bluetooth T-bar / Stream Deck controllers.

## Consequences

- Operators immediately gain tactile hotkeys, context camera control, and DSK Clean Feed in `MixStudio Web`.
- Existing `mixcam-control-v0.1` Draft 2020-12 schema stays strictly backward-compatible (no unvalidated v0.2 frames are sent over WS yet).
