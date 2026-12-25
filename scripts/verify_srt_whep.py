#!/usr/bin/env python3
"""Live end-to-end verifier for Docker stack: Control Plane /health, MediaMTX API,
SRT ingest check, and WebRTC WHEP endpoint readiness.

Usage:
  python scripts/verify_srt_whep.py --slot 1 --token <MIXCAM_AUTH_TOKEN>
"""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import time

import httpx


def check_control_plane(base_url: str, token: str) -> dict:
    last_exc: Exception | None = None
    health = None
    for _ in range(15):
        try:
            r = httpx.get(f"{base_url}/health", timeout=5.0)
            r.raise_for_status()
            health = r.json()
            break
        except (httpx.TransportError, httpx.HTTPStatusError) as exc:
            last_exc = exc
            time.sleep(1.0)
    if health is None:
        assert last_exc is not None
        raise last_exc
    print(f"[OK] Control Plane /health: status={health['status']} protocol={health['protocol']} sqlite_ok={health['sqlite_ok']}")
    r2 = httpx.get(
        f"{base_url}/api/mediamtx/paths",
        headers={"Authorization": f"Bearer {token}"},
        timeout=5.0,
    )
    r2.raise_for_status()
    paths_data = r2.json()
    print(f"[OK] MediaMTX API via Control Plane proxy: available={paths_data.get('available')} count={len(paths_data.get('items', []))}")
    return paths_data


def push_test_srt_clip(host: str, slot: int, srt_user: str, srt_pass: str, seconds: int) -> subprocess.Popen | None:
    if not shutil.which("ffmpeg"):
        print("[WARN] ffmpeg not installed on host — skipping automated SRT publish test")
        return None
    srt_url = f"srt://{host}:8890?streamid=publish:cam{slot}:{srt_user}:{srt_pass}"
    cmd = [
        "ffmpeg", "-hide_banner", "-loglevel", "error",
        "-re",
        "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30",
        "-f", "lavfi", "-i", "sine=frequency=440",
        "-t", str(seconds),
        "-c:v", "libopenh264", "-b:v", "2000k", "-g", "30",
        "-c:a", "aac", "-b:a", "96k",
        "-f", "mpegts", srt_url,
    ]
    # Fallback to mpeg2video/h264_mf only if libopenh264 unavailable? Check encoders first
    enc = subprocess.run(["ffmpeg", "-hide_banner", "-encoders"], capture_output=True, text=True)
    if "libopenh264" not in enc.stdout:
        if "h264_nvenc" in enc.stdout:
            cmd[cmd.index("libopenh264")] = "h264_nvenc"
        elif "h264_qsv" in enc.stdout:
            cmd[cmd.index("libopenh264")] = "h264_qsv"
        elif "libx264" in enc.stdout:
            cmd[cmd.index("libopenh264")] = "libx264"
            print("[WARN] Using libx264 strictly for local smoke test (NOT for production build — ADR-005)")
    print(f"[INFO] Publishing {seconds}s SRT test pattern to cam{slot}...")
    return subprocess.Popen(cmd)


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify live Docker Control Plane + MediaMTX SRT/WHEP")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=int(os.getenv("MIXCAM_PORT", "8080")))
    parser.add_argument("--slot", type=int, default=1)
    parser.add_argument("--token", default=os.getenv("MIXCAM_AUTH_TOKEN", "dev-secret-token"))
    parser.add_argument("--srt-user", default="publisher")
    parser.add_argument("--srt-pass", default="dev-publish-pass")
    parser.add_argument("--publish-seconds", type=int, default=0, help="If >0 and ffmpeg available, push SRT test stream")
    args = parser.parse_args()

    base_url = f"http://{args.host}:{args.port}"
    proc = None
    try:
        if args.publish_seconds > 0:
            proc = push_test_srt_clip(args.host, args.slot, args.srt_user, args.srt_pass, args.publish_seconds)
            time.sleep(2.0)

        paths = check_control_plane(base_url, args.token)
        items = {p.get("name"): p for p in paths.get("items", [])}
        cam_name = f"cam{args.slot}"
        cam_info = items.get(cam_name)
        if cam_info:
            print(f"[OK] Path {cam_name}: ready={cam_info.get('ready')} source={cam_info.get('source')}")
        else:
            print(f"[INFO] Path {cam_name} not active yet (expected if no camera/Larix publishing)")

        # Check WHEP endpoint HTTP reachability
        whep_url = f"http://{args.host}:8889/{cam_name}/whep"
        try:
            r = httpx.options(whep_url, timeout=3.0)
            print(f"[OK] MediaMTX WHEP reachable: {whep_url} -> HTTP {r.status_code}")
        except Exception as exc:
            print(f"[FAIL] WHEP endpoint unreachable: {whep_url} ({exc})", file=sys.stderr)
            return 1

        if proc is not None:
            proc.wait(timeout=args.publish_seconds + 10)
            print(f"[OK] SRT test publish finished with exit={proc.returncode}")
    finally:
        if proc is not None and proc.poll() is None:
            proc.terminate()

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
