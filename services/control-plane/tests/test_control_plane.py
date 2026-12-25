"""Comprehensive pytest suite for MixCam Control Plane (Stage 0 -> Stage 1)."""

from __future__ import annotations

import asyncio
import json
import sys
import time
import uuid
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

CP_DIR = Path(__file__).resolve().parents[1]
REPO_ROOT = CP_DIR.parent.parent
sys.path.insert(0, str(CP_DIR))
sys.path.insert(0, str(REPO_ROOT / "scripts"))

from config import Settings, load_settings  # noqa: E402
from security import mint_jwt  # noqa: E402
import server  # noqa: E402
from thermal_test_analyzer import analyze_csv  # noqa: E402


def make_test_settings(tmp_path: Path, **overrides) -> Settings:
    base = load_settings(dotenv_path=tmp_path / "nonexistent.env")
    data = {
        **base.__dict__,
        "env": "dev",
        "auth_token": "admin-secret-token-1234567890",
        "viewer_token": "viewer-secret-token-1234567890",
        "jwt_secret": "jwt-secret-key-for-tests-1234567890",
        "require_auth": True,
        "db_path": tmp_path / "test.sqlite",
        "auto_failover_enabled": False,
        "failover_timeout_sec": 0.2,
        "rate_limit_per_sec": 200,
    }
    data.update(overrides)
    return Settings(**data)


def env_msg(msg_type: str, payload: dict, token: str = "", msg_id: str | None = None) -> dict:
    return {
        "id": msg_id or str(uuid.uuid4()),
        "type": msg_type,
        "ts_ms": int(time.time() * 1000),
        "token": token,
        "payload": payload,
    }


def drain_initial(ws) -> list[dict]:
    # Initial sync pushes score + any cameras + tally (default 2) + telemetry
    out = []
    for _ in range(3):
        out.append(ws.receive_json())
    return out


def test_prod_guardrails_reject_weak_secrets(tmp_path: Path, monkeypatch):
    monkeypatch.setenv("MIXCAM_ENV", "prod")
    monkeypatch.setenv("MIXCAM_AUTH_TOKEN", "dev-secret-token")
    monkeypatch.setenv("MIXCAM_REQUIRE_AUTH", "true")
    with pytest.raises(RuntimeError, match="Insecure production configuration"):
        load_settings(dotenv_path=tmp_path / "missing.env")


def test_http_auth_and_security_headers(tmp_path: Path):
    cfg = make_test_settings(tmp_path)
    app = server.create_app(cfg)
    with TestClient(app) as client:
        h = client.get("/health")
        assert h.status_code == 200
        assert h.headers["x-content-type-options"] == "nosniff"
        assert h.headers["referrer-policy"] == "no-referrer"
        assert client.get("/api/state").status_code == 401
        assert client.get("/state").status_code == 401
        assert client.get("/api/audit").status_code == 401
        r_ok = client.get("/api/state", headers={"Authorization": f"Bearer {cfg.auth_token}"})
        assert r_ok.status_code == 200
        assert client.get("/api/state", headers={"Authorization": f"Bearer {cfg.viewer_token}"}).status_code == 200
        # Viewer cannot access audit or create invites
        assert client.get("/api/audit", headers={"Authorization": f"Bearer {cfg.viewer_token}"}).status_code == 403
        assert client.post(
            "/api/auth/invite",
            json={"role": "camera", "slot": 2},
            headers={"Authorization": f"Bearer {cfg.viewer_token}"},
        ).status_code == 403


def test_ws_rejects_unauth_without_leaking_state(tmp_path: Path):
    cfg = make_test_settings(tmp_path)
    app = server.create_app(cfg)
    with TestClient(app) as client:
        # Bad query token receives ONLY error 4001, never score.update!
        with client.websocket_connect("/ws/v1?token=wrong") as ws:
            msg = ws.receive_json()
            assert msg["type"] == "error"
            assert msg["payload"]["code"] == 4001

        # Pending socket without query token gets no snapshot and rejects bad first message
        with client.websocket_connect("/ws/v1") as ws:
            ws.send_json(env_msg("score.update", {"home": 1, "away": 0}, token="wrong"))
            msg = ws.receive_json()
            assert msg["type"] == "error"
            assert msg["payload"]["code"] == 4001


def test_ws_pending_auth_first_message_succeeds(tmp_path: Path):
    cfg = make_test_settings(tmp_path)
    app = server.create_app(cfg)
    with TestClient(app) as client:
        with client.websocket_connect("/ws/v1") as ws:
            ws.send_json(env_msg("score.update", {"home": 2, "away": 1, "clock": "05:30"}, token=cfg.auth_token))
            ack = ws.receive_json()
            assert ack["type"] == "ack" and ack["payload"]["status"] == "ok"


def test_ws_schema_validation_and_malformed_json(tmp_path: Path):
    cfg = make_test_settings(tmp_path)
    app = server.create_app(cfg)
    with TestClient(app) as client:
        with client.websocket_connect(f"/ws/v1?token={cfg.auth_token}") as ws:
            drain_initial(ws)
            ws.send_text("{not valid json")
            err = ws.receive_json()
            assert err["type"] == "error" and err["payload"]["code"] == 4009

            # Non-numeric / out-of-range slot never crashes handler
            ws.send_json(env_msg("tally.set", {"slot": 99, "state": "PGM"}))
            err2 = ws.receive_json()
            assert err2["type"] == "error" and err2["payload"]["code"] == 4009

            # Outbound-only type rejected
            ws.send_json(env_msg("ack", {"reply_to": "x", "status": "ok"}))
            err3 = ws.receive_json()
            assert err3["type"] == "error" and err3["payload"]["code"] == 4009

            # Extra unexpected property rejected
            ws.send_json(env_msg("score.update", {"home": 1, "away": 0, "hacked": 1}))
            err4 = ws.receive_json()
            assert err4["type"] == "error" and err4["payload"]["code"] == 4009


def test_ws_rbac_jwt_and_slot_scoping(tmp_path: Path):
    cfg = make_test_settings(tmp_path)
    app = server.create_app(cfg)
    cam2_jwt = mint_jwt(cfg.jwt_secret, sub="cam2-phone", role="camera", slot=2, ttl_sec=3600)
    viewer_jwt = mint_jwt(cfg.jwt_secret, sub="obs-sb", role="viewer", ttl_sec=3600)
    coach_jwt = mint_jwt(cfg.jwt_secret, sub="coach-1", role="coach", ttl_sec=3600)

    with TestClient(app) as client:
        # Camera cannot switch scenes (4003)
        with client.websocket_connect(f"/ws/v1?token={cam2_jwt}") as ws_cam:
            drain_initial(ws_cam)
            ws_cam.send_json(env_msg("scene.switch", {"scene_id": "cam1_main", "transition": "CUT"}))
            err = ws_cam.receive_json()
            assert err["type"] == "error" and err["payload"]["code"] == 4003

            # Camera scoped to slot 2 cannot report telemetry for slot 3
            ws_cam.send_json(env_msg("telemetry.report", {"slot": 3, "fps_avg": 60, "temp_c": 35, "bat_pct": 90}))
            err2 = ws_cam.receive_json()
            assert err2["type"] == "error" and err2["payload"]["code"] == 4003

            # Camera CAN register and send telemetry for slot 2
            ws_cam.send_json(env_msg("camera.register", {
                "device_id": "iphone-2", "label": "CAM 2", "slot": 2, "tier": "tier1", "os": "iOS 18"
            }))
            assert ws_cam.receive_json()["type"] == "ack"

        # Viewer cannot send event.mark or score.update
        with client.websocket_connect(f"/ws/v1?token={viewer_jwt}") as ws_v:
            # 1 score + 1 camera.register + 2 tally.set = 4 initial sync frames
            for _ in range(4):
                ws_v.receive_json()
            ws_v.send_json(env_msg("score.update", {"home": 9, "away": 0}))
            assert ws_v.receive_json()["payload"]["code"] == 4003

        # Coach CAN send event.mark, cannot switch scenes
        with client.websocket_connect(f"/ws/v1?token={coach_jwt}") as ws_c:
            for _ in range(4):
                ws_c.receive_json()
            ws_c.send_json(env_msg("event.mark", {
                "match_id": "m1", "tag": "SAVE", "slot": 2, "clock": "02:10", "period": 1
            }))
            assert ws_c.receive_json()["type"] == "ack"
            ws_c.send_json(env_msg("scene.switch", {"scene_id": "cam1_main", "transition": "CUT"}))
            assert ws_c.receive_json()["payload"]["code"] == 4003


def test_idempotency_ocr_gate_and_thermal_warn(tmp_path: Path):
    cfg = make_test_settings(tmp_path)
    app = server.create_app(cfg)
    with TestClient(app) as client:
        with client.websocket_connect(f"/ws/v1?token={cfg.auth_token}") as ws:
            drain_initial(ws)

            # Duplicate command id returns duplicate ack
            cid = str(uuid.uuid4())
            msg = env_msg("score.update", {"home": 3, "away": 2, "clock_sec": 764}, msg_id=cid)
            ws.send_json(msg)
            assert ws.receive_json()["payload"]["status"] == "ok"
            ws.send_json(msg)
            assert ws.receive_json()["payload"]["status"] == "duplicate"

            # Low-confidence OCR update is held pending_confirmation (does NOT overwrite 3:2!)
            ws.send_json(env_msg("score.update", {"home": 8, "away": 2, "source": "ocr", "conf": 0.72}))
            ocr_ack = ws.receive_json()
            assert ocr_ack["payload"]["status"] == "pending_confirmation"
            st = client.get("/api/state", headers={"Authorization": f"Bearer {cfg.auth_token}"}).json()
            assert st["score"]["home"] == 3
            assert st["score"]["clock"] == "12:44"
            assert st["pending_ocr"]["home"] == 8

            # Hot camera triggers 4029 warning before ack on recording.start
            ws.send_json(env_msg("telemetry.report", {"slot": 2, "fps_avg": 59.5, "temp_c": 43.2, "bat_pct": 50}))
            assert ws.receive_json()["type"] == "ack"
            ws.send_json(env_msg("recording.start", {"match_id": "m_hot", "targets": ["cam2"], "tc_start": "00:00:00:00"}))
            warn_msg = ws.receive_json()
            assert warn_msg["type"] == "error" and warn_msg["payload"]["code"] == 4029
            assert warn_msg["payload"]["severity"] == "warn"
            ack_rec = ws.receive_json()
            assert ack_rec["type"] == "ack"


def test_sqlite_persistence_and_consent_gate_and_gdpr_delete(tmp_path: Path):
    cfg = make_test_settings(tmp_path)
    app1 = server.create_app(cfg)
    headers = {"Authorization": f"Bearer {cfg.auth_token}"}

    with TestClient(app1) as client:
        with client.websocket_connect(f"/ws/v1?token={cfg.auth_token}") as ws:
            drain_initial(ws)
            ws.send_json(env_msg("score.update", {"home": 5, "away": 4, "period": 2, "clock": "19:50"}))
            ws.receive_json()
            ws.send_json(env_msg("event.mark", {"match_id": "match_gdpr", "tag": "GOAL", "slot": 2, "clock": "19:50"}))
            ws.receive_json()
            ws.send_json(env_msg("telemetry.report", {"slot": 2, "fps_avg": 60, "fps_drop": 0.02, "temp_c": 37.5, "bat_pct": 88}))
            ws.receive_json()

        # Public export blocked without consents
        assert client.get("/api/match/match_gdpr/export?public=true", headers=headers).status_code == 403

        # Add consent WITHOUT public clips -> still blocked
        r = client.post("/api/consents", headers=headers, json={
            "record_code": "P-01", "match_id": "match_gdpr", "allow_closed_stream": True, "allow_public_clips": False
        })
        assert r.status_code == 200
        assert r.json()["item"]["allow_ai_training"] is False
        assert client.get("/api/match/match_gdpr/export?public=true", headers=headers).status_code == 403

        # Telemetry CSV export works
        csv_resp = client.get("/api/telemetry/export.csv?slot=2", headers=headers)
        assert csv_resp.status_code == 200
        assert "fps_avg" in csv_resp.text and "37.5" in csv_resp.text

        # Delete match data (right to erasure)
        del_resp = client.delete("/api/match/match_gdpr", headers=headers)
        assert del_resp.status_code == 200
        assert del_resp.json()["events_deleted"] >= 1
        assert del_resp.json()["consents_deleted"] == 1

    # Restart app against the same SQLite DB -> score persists!
    app2 = server.create_app(cfg)
    with TestClient(app2) as client2:
        st = client2.get("/api/state", headers=headers).json()
        assert st["score"]["home"] == 5 and st["score"]["away"] == 4


def test_auto_failover_promotes_backup_camera(tmp_path: Path):
    cfg = make_test_settings(tmp_path, failover_timeout_sec=0.2)
    app = server.create_app(cfg)
    with TestClient(app) as client:
        with client.websocket_connect(f"/ws/v1?token={cfg.auth_token}") as ws:
            drain_initial(ws)
            ws.send_json(env_msg("camera.register", {"device_id": "c1", "label": "CAM 1", "slot": 1, "tier": "tier1", "os": "iOS 18"}))
            ws.receive_json()
            ws.send_json(env_msg("camera.register", {"device_id": "c2", "label": "CAM 2", "slot": 2, "tier": "tier1", "os": "iOS 18"}))
            ws.receive_json()
            ws.send_json(env_msg("tally.set", {"slot": 2, "state": "PGM"}))
            ws.receive_json()
            ws.send_json(env_msg("tally.set", {"slot": 1, "state": "PVW"}))
            ws.receive_json()

        # Simulate stale heartbeat on slot 2 while slot 1 stays alive
        hub = app.state.hub
        hub.last_heartbeat_ms[2] -= 5000
        res = asyncio.run(hub.check_failover_once())
        assert res is not None
        assert res["failed_slot"] == 2
        assert res["promoted_slot"] == 1
        assert res["auto"] is True
        assert hub.tally[1] == "PGM"
        assert hub.tally[2] == "OFF"


def test_audit_log_redacts_secrets(tmp_path: Path):
    cfg = make_test_settings(tmp_path)
    app = server.create_app(cfg)
    with TestClient(app) as client:
        with client.websocket_connect(f"/ws/v1?token={cfg.auth_token}") as ws:
            drain_initial(ws)
            ws.send_json(env_msg("score.update", {"home": 1, "away": 0}))
            ws.receive_json()
        audit = client.get("/api/audit", headers={"Authorization": f"Bearer {cfg.auth_token}"}).json()["audit"]
        raw = json.dumps(audit)
        assert cfg.auth_token not in raw


def test_thermal_analyzer_tiers():
    sample = REPO_ROOT / "docs" / "tests" / "thermal-tier" / "sample_tier1.csv"
    assert analyze_csv(sample, chirp_drift_frames=0.4, fmp4_ok=True)["tier"] == "tier1"
    assert analyze_csv(sample, chirp_drift_frames=1.5, fmp4_ok=True)["tier"] == "tier2"
    assert analyze_csv(sample, chirp_drift_frames=0.4, fmp4_ok=False)["tier"] == "reject"
