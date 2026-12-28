# MixStudio Desktop (Variant A Hybrid — Tauri v2)

This folder wraps the existing `apps/mixstudio-web` React + TypeScript UI into a lightweight native desktop app (`MixStudio.exe` / `.dmg` / AppImage) with zero browser tabs.

## Start the full Hybrid backend stack (MediaMTX + Control Plane + Replay + LiveKit)
```bash
docker compose --profile replay --profile intercom up -d
```

## Build `MixStudio.exe` locally (requires Rust + Tauri CLI)
```bash
cd apps/mixstudio-web
pnpm install
npx @tauri-apps/cli dev     # live desktop preview
npx @tauri-apps/cli build   # builds native MixStudio.exe / MSI installer
```

## Future GPU engine plug-in (no UI rewrite needed)
Place a `libobs` or `GStreamer` sidecar binary in `src-tauri/binaries/` and update `get_engine_status()` in `src-tauri/src/lib.rs` to report `"libobs"` or `"gstreamer"` — `videoEngineAdapter.ts` detects it automatically.
