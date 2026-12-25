#!/usr/bin/env python3
"""LGPL-safe FFmpeg Replay Worker for MixCam + MixStudio v1.5 (Stage 1).

Listens for `replay.trigger` on MixCam Control v0.1 (`/ws/v1`), cuts the last
`window_sec` seconds from MediaMTX crash-safe fMP4 segments in
`<recordings_dir>/cam<slot>/`, exports 16:9 (stream copy) or 9:16 (crop via
HW/libopenh264 encoder — strictly NO GPL libx264/libx265!), and emits
`replay.ready` with `simulated: false` and `export_url`.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import logging
import os
import re
import shutil
import subprocess
import time
import uuid
from pathlib import Path
from typing import Any

import websockets

logger = logging.getLogger("mixcam.replay_worker")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")

SAFE_CLIP_RE = re.compile(r"^[A-Za-z0-9._-]+$")
LGPL_ENCODER_PRIORITY = (
    "h264_nvenc",
    "h264_qsv",
    "h264_vaapi",
    "h264_videotoolbox",
    "libopenh264",
)
FORBIDDEN_ENCODERS = ("libx264", "libx265", "x264", "x265")


def verify_ffmpeg_lgpl(ffmpeg_bin: str = "ffmpeg", *, allow_gpl_dev: bool = False) -> tuple[bool, str]:
    """Ensure the FFmpeg binary is NOT compiled with --enable-gpl or --enable-nonfree."""
    if not shutil.which(ffmpeg_bin):
        return False, f"FFmpeg binary not found: {ffmpeg_bin}"
    proc = subprocess.run([ffmpeg_bin, "-buildconf"], capture_output=True, text=True, check=False)
    output = (proc.stdout or "") + "\n" + (proc.stderr or "")
    has_gpl = "--enable-gpl" in output
    has_nonfree = "--enable-nonfree" in output
    if (has_gpl or has_nonfree) and not allow_gpl_dev:
        flags = ", ".join(f for f, b in (("--enable-gpl", has_gpl), ("--enable-nonfree", has_nonfree)) if b)
        return False, f"FFmpeg contains forbidden license flags ({flags}); ADR-005 requires LGPL-2.1+ build"
    if has_gpl or has_nonfree:
        return True, "WARNING: GPL/nonfree FFmpeg allowed ONLY in dev override mode"
    return True, "LGPL-2.1+ clean build verified"


def pick_lgpl_h264_encoder(encoders_stdout: str) -> str | None:
    """Choose an allowed hardware or BSD libopenh264 encoder (never GPL x264/x265)."""
    for enc in LGPL_ENCODER_PRIORITY:
        if re.search(rf"\b{re.escape(enc)}\b", encoders_stdout):
            return enc
    return None


def probe_working_lgpl_encoder(ffmpeg_bin: str = "ffmpeg", encoders_stdout: str | None = None) -> str | None:
    """Verify at runtime which LGPL/HW H.264 encoder actually initializes on this host."""
    if encoders_stdout is None:
        enc_proc = subprocess.run([ffmpeg_bin, "-hide_banner", "-encoders"], capture_output=True, text=True, check=False)
        encoders_stdout = enc_proc.stdout or ""
    for enc in LGPL_ENCODER_PRIORITY:
        if not re.search(rf"\b{re.escape(enc)}\b", encoders_stdout):
            continue
        probe = subprocess.run(
            [
                ffmpeg_bin, "-hide_banner", "-loglevel", "error",
                "-f", "lavfi", "-i", "color=c=black:s=64x64:d=0.1",
                "-c:v", enc, "-f", "null", "-",
            ],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        if probe.returncode == 0:
            return enc
    return None


def find_latest_segment(recordings_dir: Path, slot: int) -> Path | None:
    """Find the newest non-empty fMP4/MP4 segment written by MediaMTX for cam<slot>."""
    cam_dir = recordings_dir / f"cam{int(slot)}"
    if not cam_dir.is_dir():
        return None
    candidates = [
        p for p in cam_dir.iterdir()
        if p.is_file() and p.suffix.lower() in (".mp4", ".fmp4", ".mov") and p.stat().st_size > 0
    ]
    if not candidates:
        return None
    candidates.sort(key=lambda p: p.stat().st_mtime, reverse=True)
    return candidates[0]


def make_clip_id(tag: str, slot: int) -> str:
    safe_tag = re.sub(r"[^a-z0-9]", "", tag.lower()) or "hl"
    stamp = time.strftime("%Y%m%d_%H%M%S", time.gmtime())
    return f"clip_{stamp}_{safe_tag}_cam{int(slot)}_{uuid.uuid4().hex[:6]}"


def build_ffmpeg_command(
    *,
    ffmpeg_bin: str,
    input_segment: Path,
    output_path: Path,
    window_sec: int,
    aspect: str,
    vertical_encoder: str | None = None,
) -> list[str]:
    """Build an LGPL-safe FFmpeg command for 16:9 stream copy or 9:16 crop."""
    win = max(3, min(30, int(window_sec)))
    if aspect == "16:9":
        return [
            ffmpeg_bin, "-hide_banner", "-loglevel", "error", "-y",
            "-sseof", f"-{win}",
            "-i", str(input_segment),
            "-c", "copy",
            "-movflags", "+faststart",
            str(output_path),
        ]

    if aspect == "9:16":
        if not vertical_encoder or vertical_encoder in FORBIDDEN_ENCODERS:
            raise ValueError(f"Vertical 9:16 export requires an LGPL/HW encoder, got: {vertical_encoder!r}")
        return [
            ffmpeg_bin, "-hide_banner", "-loglevel", "error", "-y",
            "-sseof", f"-{win}",
            "-i", str(input_segment),
            "-vf", "crop=ih*9/16:ih",
            "-c:v", vertical_encoder,
            "-b:v", "4500k",
            "-c:a", "copy",
            "-movflags", "+faststart",
            str(output_path),
        ]

    raise ValueError(f"Unsupported aspect ratio: {aspect}")


def process_replay_request(
    *,
    reply_to: str,
    payload: dict[str, Any],
    recordings_dir: Path,
    exports_dir: Path,
    ffmpeg_bin: str = "ffmpeg",
    allow_gpl_dev: bool = False,
) -> dict[str, Any]:
    """Cut a replay clip and return a schema-valid `replay.ready` payload."""
    t0 = time.perf_counter_ns()
    slot = int(payload["slot"])
    window_sec = int(payload["window_sec"])
    aspect = str(payload.get("aspect", "16:9"))
    tag = str(payload.get("tag", "HIGHLIGHT"))
    clip_id = make_clip_id(tag, slot)

    if not SAFE_CLIP_RE.match(clip_id):
        raise ValueError(f"Unsafe clip_id generated: {clip_id}")

    segment = find_latest_segment(recordings_dir, slot)
    if segment is None:
        return {
            "reply_to": reply_to,
            "status": "error",
            "clip_id": clip_id,
            "duration_ms": 0,
            "latency_ms": max(1, int((time.perf_counter_ns() - t0) / 1_000_000)),
            "aspect": aspect,
            "tag": tag,
            "simulated": False,
            "detail": f"No recorded fMP4 segments found in {recordings_dir / f'cam{slot}'}",
        }

    ok_lgpl, msg_lgpl = verify_ffmpeg_lgpl(ffmpeg_bin, allow_gpl_dev=allow_gpl_dev)
    if not ok_lgpl:
        return {
            "reply_to": reply_to,
            "status": "error",
            "clip_id": clip_id,
            "duration_ms": 0,
            "latency_ms": max(1, int((time.perf_counter_ns() - t0) / 1_000_000)),
            "aspect": aspect,
            "tag": tag,
            "simulated": False,
            "detail": msg_lgpl,
        }

    vertical_encoder = None
    if aspect == "9:16":
        vertical_encoder = probe_working_lgpl_encoder(ffmpeg_bin)
        if vertical_encoder is None:
            return {
                "reply_to": reply_to,
                "status": "error",
                "clip_id": clip_id,
                "duration_ms": 0,
                "latency_ms": max(1, int((time.perf_counter_ns() - t0) / 1_000_000)),
                "aspect": aspect,
                "tag": tag,
                "simulated": False,
                "detail": "No LGPL/HW H.264 encoder available (need HW or libopenh264)",
            }
        if vertical_encoder != "libopenh264":
            logger.info("GPU hardware offload active for 9:16 export: %s", vertical_encoder)
        else:
            logger.info("Using CPU libopenh264 fallback for 9:16 export (no HW GPU encoder available)")

    exports_dir.mkdir(parents=True, exist_ok=True)
    out_path = (exports_dir / f"{clip_id}.mp4").resolve()
    if exports_dir.resolve() not in out_path.parents:
        raise ValueError("Path traversal detected")

    cmd = build_ffmpeg_command(
        ffmpeg_bin=ffmpeg_bin,
        input_segment=segment,
        output_path=out_path,
        window_sec=window_sec,
        aspect=aspect,
        vertical_encoder=vertical_encoder,
    )
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=30, check=False)
    latency_ms = max(1, int((time.perf_counter_ns() - t0) / 1_000_000))
    if proc.returncode != 0 or not out_path.is_file():
        return {
            "reply_to": reply_to,
            "status": "error",
            "clip_id": clip_id,
            "duration_ms": 0,
            "latency_ms": latency_ms,
            "aspect": aspect,
            "tag": tag,
            "simulated": False,
            "detail": (proc.stderr or "FFmpeg clip extraction failed").strip()[:400],
        }

    return {
        "reply_to": reply_to,
        "status": "ok",
        "clip_id": clip_id,
        "duration_ms": window_sec * 1000,
        "latency_ms": latency_ms,
        "aspect": aspect,
        "tag": tag,
        "simulated": False,
        "export_url": f"/api/clips/{clip_id}.mp4",
    }


async def run_worker_loop(
    ws_url: str,
    token: str,
    recordings_dir: Path,
    exports_dir: Path,
    ffmpeg_bin: str,
    allow_gpl_dev: bool,
) -> None:
    delay = 1.5
    sep = "&" if "?" in ws_url else "?"
    full_url = ws_url if "token=" in ws_url else f"{ws_url}{sep}token={token}"
    while True:
        try:
            async with websockets.connect(full_url, ping_interval=15) as ws:
                logger.info("Connected to Control Plane %s", ws_url)
                delay = 1.5
                async for raw in ws:
                    try:
                        msg = json.loads(raw)
                    except json.JSONDecodeError:
                        continue
                    if msg.get("type") != "replay.trigger":
                        continue
                    logger.info("Processing replay.trigger id=%s slot=%s", msg.get("id"), msg.get("payload", {}).get("slot"))
                    ready_payload = await asyncio.to_thread(
                        process_replay_request,
                        reply_to=str(msg["id"]),
                        payload=msg["payload"],
                        recordings_dir=recordings_dir,
                        exports_dir=exports_dir,
                        ffmpeg_bin=ffmpeg_bin,
                        allow_gpl_dev=allow_gpl_dev,
                    )
                    outbound = {
                        "id": str(uuid.uuid4()),
                        "type": "replay.ready",
                        "ts_ms": int(time.time() * 1000),
                        "token": token,
                        "payload": ready_payload,
                    }
                    await ws.send(json.dumps(outbound, ensure_ascii=False))
                    logger.info("Sent replay.ready clip_id=%s status=%s", ready_payload["clip_id"], ready_payload["status"])
        except Exception as exc:
            logger.warning("Replay worker disconnected (%s), retrying in %.1fs", exc, delay)
            await asyncio.sleep(delay)
            delay = min(30.0, delay * 1.8)


def main() -> int:
    parser = argparse.ArgumentParser(description="MixCam LGPL-safe FFmpeg Replay Worker")
    parser.add_argument("--ws-url", default=os.getenv("MIXCAM_WS_URL", "ws://127.0.0.1:8080/ws/v1"))
    parser.add_argument("--token", default=os.getenv("MIXCAM_AUTH_TOKEN", ""))
    parser.add_argument("--recordings-dir", type=Path, default=Path(os.getenv("MIXCAM_RECORDINGS_DIR", "/recordings")))
    parser.add_argument("--exports-dir", type=Path, default=Path(os.getenv("MIXCAM_EXPORTS_DIR", "/app/data/exports")))
    parser.add_argument("--ffmpeg", default=os.getenv("FFMPEG_BIN", "ffmpeg"))
    parser.add_argument("--allow-gpl-dev", action="store_true", default=os.getenv("ALLOW_GPL_FFMPEG_DEV", "false").lower() == "true")
    parser.add_argument("--check-only", action="store_true", help="Verify FFmpeg LGPL build and exit")
    args = parser.parse_args()

    ok, detail = verify_ffmpeg_lgpl(args.ffmpeg, allow_gpl_dev=args.allow_gpl_dev)
    print(f"[{'OK' if ok else 'ERR'}] {detail}")
    if args.check_only:
        return 0 if ok else 1
    if not args.token:
        logger.error("MIXCAM_AUTH_TOKEN is required for replay-worker")
        return 1

    asyncio.run(run_worker_loop(
        args.ws_url, args.token, args.recordings_dir, args.exports_dir, args.ffmpeg, args.allow_gpl_dev
    ))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
