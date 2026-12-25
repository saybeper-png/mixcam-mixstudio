# Third-Party Notices — MixCam + MixStudio

Core repository code is licensed under the MIT License (`LICENSE`).

Planned or bundled ecosystem dependencies and their respective licenses:
- **FastAPI / Starlette / Pydantic / Uvicorn / Websockets / JSONSchema** — MIT / BSD licenses.
- **MediaMTX** (Docker image `bluenviron/mediamtx`) — MIT License.
- **libSRT** (planned for mobile native Stage 1 builds) — MPL-2.0 License.
- **libdatachannel / WebRTC** — BSD-3-Clause / MPL-2.0.
- **FFmpeg** (optional replay worker, Stage 1+) — MUST be built under **LGPL-2.1+** strictly WITHOUT `--enable-gpl` (no GPL `x264`/`x265` modules).
- **NDI 6.x SDK** (optional broadcast plugin, Stage 3) — Proprietary Vizrt NDI SDK License; NOT included in the MIT core.
