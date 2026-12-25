#!/usr/bin/env python3
"""Real end-to-end integration test for LGPL FFmpeg Replay Worker + Control Plane.

1. Generates a real 5-second fMP4 segment using the host's LGPL FFmpeg (`cam1`).
2. Runs `process_replay_request` for 16:9 (stream copy) and 9:16 (crop if LGPL/HW encoder available).
3. Verifies output MP4 files with `ffprobe`.
4. Verifies Control Plane `MIXCAM_REPLAY_EXTERNAL_WORKER=true` + WS `replay.ready` + `GET /api/clips` & `/api/clips/{name}`.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

from fastapi.testclient import TestClient

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "services" / "control-plane"))
sys.path.insert(0, str(ROOT / "services" / "replay-worker"))

from config import load_settings  # noqa: E402
import server  # noqa: E402
import worker  # noqa: E402


def main() -> int:
    if not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
        print("[FAIL] ffmpeg/ffprobe must be in PATH", file=sys.stderr)
        return 1

    ok_lgpl, msg = worker.verify_ffmpeg_lgpl("ffmpeg", allow_gpl_dev=False)
    print(f"[INFO] FFmpeg check: {msg}")
    if not ok_lgpl:
        return 1

    with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        rec_dir = tmp_path / "recordings"
        cam1_dir = rec_dir / "cam1"
        cam1_dir.mkdir(parents=True)
        exports_dir = tmp_path / "exports"
        seg_path = cam1_dir / "2026-12-24_16-00-00.mp4"

        # 1. Generate a real 5s fMP4 segment (using universal LGPL mpeg4 for low-RAM reliability)
        vcodec = "mpeg4"
        print(f"[INFO] Generating 5s test fMP4 segment with encoder={vcodec}...")
        gen_cmd = [
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30",
            "-f", "lavfi", "-i", "sine=frequency=440",
            "-t", "5",
            "-c:v", vcodec, "-b:v", "1500k",
            "-c:a", "aac", "-b:a", "96k",
            "-movflags", "+frag_keyframe+empty_moov",
            str(seg_path),
        ]
        subprocess.run(gen_cmd, check=True)
        assert seg_path.is_file() and seg_path.stat().st_size > 1024
        print(f"[OK] Generated fMP4 segment: {seg_path.stat().st_size} bytes")

        # 2. Cut 16:9 replay clip (stream copy) via replay-worker
        req_id = str(uuid.uuid4())
        res_16_9 = worker.process_replay_request(
            reply_to=req_id,
            payload={"slot": 1, "window_sec": 3, "aspect": "16:9", "tag": "GOAL"},
            recordings_dir=rec_dir,
            exports_dir=exports_dir,
            ffmpeg_bin="ffmpeg",
        )
        print("[OK] 16:9 worker result:", res_16_9)
        assert res_16_9["status"] == "ok" and res_16_9["simulated"] is False

        clip_file = exports_dir / f"{res_16_9['clip_id']}.mp4"
        assert clip_file.is_file() and clip_file.stat().st_size > 1024

        # Verify output MP4 with ffprobe
        probe = subprocess.run(
            ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", str(clip_file)],
            capture_output=True, text=True, check=True,
        )
        dur = float(probe.stdout.strip())
        print(f"[OK] ffprobe verified 16:9 clip duration={dur:.2f}s")
        assert 1.5 <= dur <= 5.5

        # 2b. Optional 9:16 vertical clip (crop + LGPL/HW encoder)
        expected_clips = 1
        res_9_16 = worker.process_replay_request(
            reply_to=str(uuid.uuid4()),
            payload={"slot": 1, "window_sec": 3, "aspect": "9:16", "tag": "SAVE"},
            recordings_dir=rec_dir,
            exports_dir=exports_dir,
            ffmpeg_bin="ffmpeg",
        )
        if res_9_16["status"] == "ok":
            print("[OK] 9:16 worker result:", res_9_16)
            clip_9_16 = exports_dir / f"{res_9_16['clip_id']}.mp4"
            assert clip_9_16.is_file() and clip_9_16.stat().st_size > 1024
            expected_clips = 2
        else:
            print(f"[INFO] 9:16 skipped/non-fatal on this host: {res_9_16.get('detail')}")

        # 3. Verify Control Plane external worker flow + /api/clips HTTP serving
        os.environ["MIXCAM_DB_PATH"] = str(tmp_path / "e2e.sqlite")
        os.environ["MIXCAM_EXPORTS_DIR"] = str(exports_dir)
        os.environ["MIXCAM_REPLAY_EXTERNAL_WORKER"] = "true"
        os.environ["MIXCAM_AUTO_FAILOVER"] = "false"
        app = server.create_app(load_settings(dotenv_path=tmp_path / "no.env"))
        token = os.getenv("MIXCAM_AUTH_TOKEN", "dev-secret-token")

        with TestClient(app) as client:
            with client.websocket_connect(f"/ws/v1?token={token}") as ws_dir, \
                 client.websocket_connect(f"/ws/v1?token={token}") as ws_wrk:
                for _ in range(3):
                    ws_dir.receive_json()
                    ws_wrk.receive_json()

                # Director triggers replay -> gets ack(external_worker=True), worker receives replay.trigger
                ws_dir.send_json({
                    "id": req_id,
                    "type": "replay.trigger",
                    "ts_ms": int(time.time() * 1000),
                    "token": token,
                    "payload": {"slot": 1, "window_sec": 3, "aspect": "16:9", "tag": "GOAL"},
                })
                ack = ws_dir.receive_json()
                assert ack["type"] == "ack" and ack["payload"]["data"]["external_worker"] is True
                trig = ws_wrk.receive_json()
                assert trig["type"] == "replay.trigger" and trig["id"] == req_id

                # Worker sends real replay.ready -> director receives it
                ws_wrk.send_json({
                    "id": str(uuid.uuid4()),
                    "type": "replay.ready",
                    "ts_ms": int(time.time() * 1000),
                    "token": token,
                    "payload": res_16_9,
                })
                wrk_ack = ws_wrk.receive_json()
                assert wrk_ack["type"] == "ack"
                ready_msg = ws_dir.receive_json()
                assert ready_msg["type"] == "replay.ready" and ready_msg["payload"]["simulated"] is False

            # Download clip over authenticated HTTP API
            headers = {"Authorization": f"Bearer {token}"}
            r_list = client.get("/api/clips", headers=headers)
            assert r_list.status_code == 200 and len(r_list.json()["clips"]) == expected_clips
            r_dl = client.get(res_16_9["export_url"], headers=headers)
            assert r_dl.status_code == 200 and len(r_dl.content) == clip_file.stat().st_size
            print(f"[OK] Control Plane /api/clips served {len(r_dl.content)} bytes")

    print("=== REPLAY WORKER + CONTROL PLANE E2E PASSED ===")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
