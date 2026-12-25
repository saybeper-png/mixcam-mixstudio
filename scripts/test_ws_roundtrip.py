#!/usr/bin/env python3
"""Strict smoke test: verifies /health, /studio, /scoreboard, /api/state auth,
and live WS roundtrip on /ws/v1 (MixCam Control v0.1).
"""

from __future__ import annotations

import argparse
import os
import sys
import tempfile
import time
import uuid
from pathlib import Path

ROOT_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
CP_DIR = os.path.join(ROOT_DIR, "services", "control-plane")
sys.path.insert(0, CP_DIR)


def main() -> int:
    parser = argparse.ArgumentParser(description="MixCam Control Plane smoke test")
    parser.add_argument("--allow-skip", action="store_true", help="Exit 0 if test deps are missing")
    args = parser.parse_args()

    try:
        from fastapi.testclient import TestClient
        from config import load_settings
        import server
    except ImportError as exc:
        if args.allow_skip:
            print(f"[SKIP] Required package not installed: {exc}")
            return 0
        print(f"[FAIL] Required package not installed (pass --allow-skip to bypass): {exc}", file=sys.stderr)
        return 1

    with tempfile.TemporaryDirectory() as tmp:
        os.environ["MIXCAM_DB_PATH"] = str(Path(tmp) / "smoke.sqlite")
        os.environ["MIXCAM_AUTO_FAILOVER"] = "false"
        app = server.create_app(load_settings())
        token = os.getenv("MIXCAM_AUTH_TOKEN", "dev-secret-token")

        with TestClient(app) as client:
            # 1. Public endpoints
            r_health = client.get("/health")
            assert r_health.status_code == 200, r_health.text
            h = r_health.json()
            assert h["status"] == "ok" and h["studio_ready"] and h["scoreboard_ready"] and h["sqlite_ok"], h
            print("[OK] /health:", h["protocol"], "sqlite_ok=", h["sqlite_ok"])

            assert client.get("/studio").status_code == 200
            assert client.get("/scoreboard").status_code == 200
            assert client.get("/api/state").status_code == 401
            assert client.get("/api/state", headers={"Authorization": f"Bearer {token}"}).status_code == 200
            print("[OK] /studio, /scoreboard 200; /api/state enforces 401 without token")

            # 2. Live WS roundtrip on canonical /ws/v1
            with client.websocket_connect(f"/ws/v1?token={token}") as ws_studio, \
                 client.websocket_connect(f"/ws/v1?token={token}") as ws_scoreboard:
                # Drain initial sync messages
                for _ in range(3):
                    ws_studio.receive_json()
                    ws_scoreboard.receive_json()

                msg = {
                    "id": str(uuid.uuid4()),
                    "type": "score.update",
                    "ts_ms": int(time.time() * 1000),
                    "token": token,
                    "payload": {"home": 4, "away": 1, "period": 2, "clock": "15:10"},
                }
                ws_studio.send_json(msg)

                ack = ws_studio.receive_json()
                assert ack["type"] == "ack" and ack["payload"]["status"] == "ok", ack

                broadcast = ws_scoreboard.receive_json()
                assert broadcast["type"] == "score.update", broadcast
                assert broadcast["payload"]["home"] == 4 and broadcast["payload"]["clock_sec"] == 910
                print("[OK] WebSocket broadcast + clock_sec sync verified on /ws/v1")

                # 3. Replay trigger -> ack + replay.ready with latency_ms
                rep_id = str(uuid.uuid4())
                ws_studio.send_json({
                    "id": rep_id,
                    "type": "replay.trigger",
                    "ts_ms": int(time.time() * 1000),
                    "token": token,
                    "payload": {"slot": 2, "window_sec": 12, "aspect": "16:9", "tag": "GOAL"},
                })
                r_ack = ws_studio.receive_json()
                assert r_ack["type"] == "ack" and r_ack["payload"]["reply_to"] == rep_id, r_ack
                r_ready = ws_studio.receive_json()
                assert r_ready["type"] == "replay.ready" and "latency_ms" in r_ready["payload"], r_ready
                print("[OK] replay.trigger -> ack + replay.ready verified")

            # 4. Unauthenticated query token rejected immediately without state leak
            with client.websocket_connect("/ws/v1?token=wrong-token") as ws_bad:
                err = ws_bad.receive_json()
                assert err["type"] == "error" and err["payload"]["code"] == 4001, err
                print("[OK] Invalid token rejected with 4001 AUTH_INVALID_TOKEN before snapshot")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
