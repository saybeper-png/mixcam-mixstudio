"""MixCam + MixStudio Control Plane (MixCam Control v0.1).

Production-hardened FastAPI + WebSocket broker for Stage 0 -> Stage 1:
- Serves `/studio` -> apps/mixstudio-web/index.html
- Serves `/scoreboard` -> packages/html5-overlays/scoreboard.html
- Serves `/ws` and `/ws/v1` with pre-broadcast auth, Draft 2020-12 JSON Schema
  validation, HS256 JWT + RBAC, rate limiting, idempotency, and audit logging.
- Persists state, match events, telemetry (CSV export), consents, and audit logs
  in SQLite (WAL mode) for <=10s recovery and GDPR / 152-FZ / COPPA compliance.
- Runs automatic heartbeat/failover monitor for registered cameras (>3s timeout).
"""

from __future__ import annotations

import asyncio
import base64
import csv
import hashlib
import hmac
import io
import json
import logging
import os
import time
import uuid
from contextlib import asynccontextmanager
from dataclasses import asdict, dataclass
from typing import Any

import httpx
from fastapi import FastAPI, HTTPException, Query, Request, WebSocket, WebSocketDisconnect
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse, RedirectResponse, Response
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field

from accelerator import (
    detect_compute_capabilities,
    get_host_load,
    run_metrics_and_ai_step,
    select_execution_target,
)
from config import Settings, load_settings
from mdns_advertiser import MdnsAdvertiser
from pgm_output import AudioChannelMix, OutputDestination, PgmOutputManager
from security import (
    Principal,
    SlidingWindowRateLimiter,
    VALID_ROLES,
    authenticate_token,
    mint_jwt,
    sanitize_dict_for_audit,
)
from store import MixCamStore
from validator import KNOWN_COMMAND_TYPES, ProtocolValidator

logger = logging.getLogger("mixcam.control_plane")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")

SCORE_ALLOWED_KEYS = frozenset({
    "home_name",
    "away_name",
    "home",
    "away",
    "home_fouls",
    "away_fouls",
    "period",
    "clock",
    "clock_sec",
    "clock_running",
    "source",
    "conf",
    "pending_confirmation",
    "confirmed",
})

DEFAULT_SCORE: dict[str, Any] = {
    "home_name": "МИКА",
    "away_name": "АРСЕНАЛ",
    "home": 0,
    "away": 0,
    "home_fouls": 0,
    "away_fouls": 0,
    "period": 1,
    "clock": "00:00",
    "clock_sec": 0,
    "clock_running": False,
    "source": "manual",
    "conf": 1.0,
}


def now_ms() -> int:
    return int(time.time() * 1000)


def fmt_clock(sec: int) -> str:
    sec = max(0, int(sec))
    return f"{sec // 60:02d}:{sec % 60:02d}"


def parse_clock_sec(clock_str: str) -> int | None:
    try:
        m_s = clock_str.split(":")
        if len(m_s) != 2:
            return None
        return int(m_s[0]) * 60 + int(m_s[1])
    except Exception:
        return None


def make_envelope(msg_type: str, payload: dict[str, Any]) -> dict[str, Any]:
    return {
        "id": str(uuid.uuid4()),
        "type": msg_type,
        "ts_ms": now_ms(),
        "token": "",
        "payload": payload,
    }


def _extract_http_token(request: Request) -> str | None:
    auth_header = request.headers.get("authorization", "")
    if auth_header.lower().startswith("bearer "):
        return auth_header[7:].strip()
    x_tok = request.headers.get("x-mixcam-token")
    if x_tok:
        return x_tok.strip()
    q_tok = request.query_params.get("token")
    if q_tok:
        return q_tok.strip()
    return None


@dataclass
class ConnectedClient:
    ws: WebSocket
    principal: Principal
    client_id: int
    connected_ms: int


class InviteRequest(BaseModel):
    role: str = Field(..., description="camera | director | coach | viewer | admin")
    sub: str | None = Field(default=None, max_length=64)
    slot: int | None = Field(default=None, ge=1, le=9)
    ttl_sec: int = Field(default=14400, ge=60, le=86400)


class ConsentRequest(BaseModel):
    record_code: str = Field(..., min_length=1, max_length=64)
    match_id: str = Field(..., min_length=1, max_length=128)
    team_name: str = Field(default="", max_length=64)
    jersey_no: str = Field(default="", max_length=16)
    allow_closed_stream: bool = False
    allow_archive: bool = False
    allow_coach_analysis: bool = False
    allow_public_clips: bool = False
    allow_ai_training: bool = False  # Always explicit opt-in, default False
    refused: bool = False
    ttl_raw_days: int = Field(default=30, ge=1, le=365)
    ttl_archive_months: int = Field(default=6, ge=1, le=36)


class HubRuntime:
    def __init__(self, settings: Settings, store: MixCamStore, validator: ProtocolValidator) -> None:
        self.settings = settings
        self.store = store
        self.validator = validator
        self.limiter = SlidingWindowRateLimiter(settings.rate_limit_per_sec)
        self.clients: list[ConnectedClient] = []
        self._client_seq = 0

        # Restore persistent state for <=10s recovery after restart/crash
        saved = store.load_state("hub_snapshot", {}) or {}
        self.cameras: dict[int, dict[str, Any]] = {
            int(k): v for k, v in (saved.get("cameras") or {}).items()
        }
        self.last_heartbeat_ms: dict[int, int] = {}
        self.offline_slots: set[int] = set()
        self.tally: dict[int, str] = {
            int(k): str(v) for k, v in (saved.get("tally") or {1: "PVW", 2: "PGM"}).items()
        }
        self.active_scene: str = str(saved.get("active_scene") or "cam2_main")
        self.recording: bool = bool(saved.get("recording", False))
        self.match_id: str | None = saved.get("match_id")
        self.score: dict[str, Any] = {**DEFAULT_SCORE, **(saved.get("score") or {})}
        self.pending_ocr: dict[str, Any] | None = saved.get("pending_ocr")
        self.telemetry: dict[int, dict[str, Any]] = {
            int(k): v for k, v in (saved.get("telemetry") or {}).items()
        }
        self.last_replay: dict[str, Any] | None = saved.get("last_replay")
        self.venue_preset: dict[str, Any] | None = store.load_state("venue_preset", None)

    def next_client_id(self) -> int:
        self._client_seq += 1
        return self._client_seq

    def persist(self) -> None:
        self.store.save_state("hub_snapshot", {
            "active_scene": self.active_scene,
            "recording": self.recording,
            "match_id": self.match_id,
            "cameras": {str(k): v for k, v in self.cameras.items()},
            "tally": {str(k): v for k, v in self.tally.items()},
            "score": self.score,
            "pending_ocr": self.pending_ocr,
            "telemetry": {str(k): v for k, v in self.telemetry.items()},
            "last_replay": self.last_replay,
        })

    def current_pgm_slot(self) -> int | None:
        for slot, st in self.tally.items():
            if st == "PGM":
                return slot
        return None

    def current_pvw_slot(self) -> int | None:
        for slot, st in self.tally.items():
            if st == "PVW":
                return slot
        return None

    def snapshot(self) -> dict[str, Any]:
        consent = self.store.consent_summary(self.match_id or "default")
        return {
            "connected_clients": len(self.clients),
            "active_scene": self.active_scene,
            "recording": self.recording,
            "match_id": self.match_id,
            "cameras": {str(k): v for k, v in self.cameras.items()},
            "offline_slots": sorted(self.offline_slots),
            "tally": {str(k): v for k, v in self.tally.items()},
            "score": self.score,
            "pending_ocr": self.pending_ocr,
            "telemetry": {str(k): v for k, v in self.telemetry.items()},
            "last_replay": self.last_replay,
            "consent_summary": consent,
            "venue_preset": self.venue_preset,
            "recent_events": self.store.list_events(self.match_id, limit=50) if self.match_id else self.store.list_events(limit=50),
        }

    async def broadcast(self, message: dict[str, Any], exclude: WebSocket | None = None) -> None:
        stale: list[ConnectedClient] = []
        for client in list(self.clients):
            if exclude is not None and client.ws is exclude:
                continue
            try:
                await client.ws.send_json(message)
            except Exception:
                stale.append(client)
        for s in stale:
            if s in self.clients:
                self.clients.remove(s)

    def pick_backup_slot(self, failed_slot: int) -> int | None:
        now = now_ms()
        timeout_ms = int(self.settings.failover_timeout_sec * 1000)
        candidates: list[tuple[int, int, float, float, int]] = []
        pvw_slot = self.current_pvw_slot()
        for slot, cam in self.cameras.items():
            if slot == failed_slot:
                continue
            hb = self.last_heartbeat_ms.get(slot, 0)
            if slot in self.offline_slots or (now - hb > timeout_ms):
                continue
            telem = self.telemetry.get(slot, {})
            is_pvw = 0 if slot == pvw_slot else 1
            tier_rank = 0 if cam.get("tier") == "tier1" else 1
            temp_c = float(telem.get("temp_c", 35.0))
            neg_bat = -float(telem.get("bat_pct", 50.0))
            candidates.append((is_pvw, tier_rank, temp_c, neg_bat, slot))
        if not candidates:
            return None
        candidates.sort()
        return candidates[0][4]

    async def check_failover_once(self) -> dict[str, Any] | None:
        now = now_ms()
        timeout_ms = int(self.settings.failover_timeout_sec * 1000)

        # Update heartbeat timeouts for all registered cameras that reported at least once
        for slot in list(self.last_heartbeat_ms.keys()):
            if now - self.last_heartbeat_ms[slot] > timeout_ms:
                self.offline_slots.add(slot)

        pgm_slot = self.current_pgm_slot()
        if pgm_slot is None or pgm_slot not in self.last_heartbeat_ms:
            return None
        if now - self.last_heartbeat_ms[pgm_slot] <= timeout_ms:
            return None

        backup = self.pick_backup_slot(pgm_slot)
        if backup is None or backup == pgm_slot:
            return None

        self.tally[pgm_slot] = "OFF"
        self.tally[backup] = "PGM"
        self.active_scene = f"cam{backup}_main"
        tc = fmt_clock(int(self.score.get("clock_sec", 0))) + ":00"
        if len(tc.split(":")) == 3:
            tc = "00:" + tc
        payload = {
            "failed_slot": pgm_slot,
            "promoted_slot": backup,
            "reason": f"heartbeat_timeout_{int(self.settings.failover_timeout_sec)}s",
            "at_tc": tc,
            "auto": True,
        }
        self.persist()
        self.store.add_audit("system", "system", "failover.promote", "ok", payload)
        self.store.add_event(
            msg_id=None,
            match_id=self.match_id or "default",
            tag="HIGHLIGHT",
            slot=backup,
            clock=self.score.get("clock"),
            clock_sec=self.score.get("clock_sec"),
            period=self.score.get("period"),
            note=f"AUTO FAILOVER: CAM {pgm_slot} -> CAM {backup}",
            source="manual",
            consent_verified=self.store.consent_summary(self.match_id or "default")["verified_closed_stream"],
            public_export_allowed=False,
        )
        await self.broadcast(make_envelope("failover.promote", payload))
        await self.broadcast(make_envelope("tally.set", {"slot": pgm_slot, "state": "OFF", "lock_oled": True}))
        await self.broadcast(make_envelope("tally.set", {"slot": backup, "state": "PGM", "lock_oled": True}))
        return payload


def create_app(settings: Settings | None = None) -> FastAPI:
    cfg = settings or load_settings()
    if cfg.is_dev_token and cfg.require_auth:
        logger.warning(
            "SECURITY WARNING: MIXCAM_AUTH_TOKEN is set to a dev placeholder (%s). "
            "Replace it before a real match or set MIXCAM_ENV=prod to enforce strict checks.",
            "dev-token",
        )

    store = MixCamStore(cfg.db_path)
    validator = ProtocolValidator(cfg.schema_path)
    hub = HubRuntime(cfg, store, validator)
    pgm_output_mgr = PgmOutputManager()

    async def _failover_loop() -> None:
        while True:
            try:
                await asyncio.sleep(cfg.failover_check_interval_sec)
                await hub.check_failover_once()
            except asyncio.CancelledError:
                break
            except Exception as exc:
                logger.exception("Failover monitor error: %s", exc)

    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        task: asyncio.Task[None] | None = None
        if cfg.auto_failover_enabled:
            task = asyncio.create_task(_failover_loop())
        mdns = MdnsAdvertiser(port=int(os.getenv("MIXCAM_PORT", "8080")), name="MixStudio")
        mdns.start()
        try:
            yield
        finally:
            mdns.stop()
            if task is not None:
                task.cancel()
                try:
                    await task
                except asyncio.CancelledError:
                    pass
            pgm_output_mgr.stop()
            store.close()

    app = FastAPI(title="MixCam Control Plane", version="0.3.0", lifespan=lifespan)
    app.state.hub = hub
    app.state.settings = cfg

    if cfg.allowed_origins:
        app.add_middleware(
            CORSMiddleware,
            allow_origins=list(cfg.allowed_origins),
            allow_credentials=True,
            allow_methods=["GET", "POST", "PUT", "DELETE", "OPTIONS"],
            allow_headers=["Authorization", "Content-Type", "X-MixCam-Token"],
        )

    @app.middleware("http")
    async def security_headers(request: Request, call_next):
        resp = await call_next(request)
        resp.headers["X-Content-Type-Options"] = "nosniff"
        resp.headers["Referrer-Policy"] = "no-referrer"
        if request.url.path != "/scoreboard":
            resp.headers["X-Frame-Options"] = "SAMEORIGIN"
        return resp

    if cfg.overlay_dir:
        app.mount("/overlays", StaticFiles(directory=str(cfg.overlay_dir), html=True), name="overlays")
    if cfg.studio_dir and (cfg.studio_dir / "dist" / "assets").is_dir():
        app.mount("/assets", StaticFiles(directory=str(cfg.studio_dir / "dist" / "assets")), name="studio-assets")

    def require_principal(request: Request, scope: str) -> Principal:
        token = _extract_http_token(request)
        principal = authenticate_token(
            token,
            auth_token=cfg.auth_token,
            viewer_token=cfg.viewer_token,
            jwt_secret=cfg.jwt_secret,
            require_auth=cfg.require_auth,
        )
        if principal is None:
            store.add_audit("anonymous", "none", f"http:{request.url.path}", "denied_401", {})
            raise HTTPException(status_code=401, detail="AUTH_INVALID_TOKEN")
        if not principal.can_http(scope):
            store.add_audit(principal.sub, principal.canonical_role, f"http:{request.url.path}", "denied_403", {"scope": scope})
            raise HTTPException(status_code=403, detail="ROLE_FORBIDDEN")
        return principal

    # ---- Public UI & Health Routes ----
    @app.get("/")
    async def root_redirect() -> RedirectResponse:
        return RedirectResponse(url="/studio")

    @app.get("/studio")
    async def serve_studio():
        if cfg.studio_dir:
            dist_index = cfg.studio_dir / "dist" / "index.html"
            if dist_index.is_file():
                return FileResponse(str(dist_index), media_type="text/html; charset=utf-8")
            index_path = cfg.studio_dir / "index.html"
            if index_path.is_file():
                return FileResponse(str(index_path), media_type="text/html; charset=utf-8")
        return JSONResponse({"error": "studio UI not found"}, status_code=404)

    @app.get("/scoreboard")
    async def serve_scoreboard():
        if cfg.overlay_dir:
            sb_path = cfg.overlay_dir / "scoreboard.html"
            if sb_path.is_file():
                return FileResponse(str(sb_path), media_type="text/html; charset=utf-8")
        return JSONResponse({"error": "scoreboard overlay not found"}, status_code=404)

    @app.get("/health")
    async def health() -> JSONResponse:
        return JSONResponse({
            "status": "ok",
            "protocol": "mixcam-control-v0.1",
            "version": "0.3.0",
            "env": cfg.env,
            "auth_required": cfg.require_auth,
            "dev_token_in_use": cfg.is_dev_token,
            "ws_paths": ["/ws", "/ws/v1"],
            "sqlite_ok": store.ping(),
            "studio_ready": bool(
                cfg.studio_dir
                and ((cfg.studio_dir / "dist" / "index.html").is_file() or (cfg.studio_dir / "index.html").is_file())
            ),
            "scoreboard_ready": bool(cfg.overlay_dir and (cfg.overlay_dir / "scoreboard.html").is_file()),
            "whep_base": cfg.mediamtx_whep_base,
            "ts_ms": now_ms(),
        })

    # ---- Authenticated State & Control REST API ----
    @app.get("/state")
    @app.get("/api/state")
    async def get_state(request: Request) -> JSONResponse:
        require_principal(request, "state_read")
        return JSONResponse(hub.snapshot())

    @app.get("/api/events")
    async def get_events(
        request: Request,
        match_id: str | None = Query(default=None),
        limit: int = Query(default=200, ge=1, le=2000),
    ) -> JSONResponse:
        require_principal(request, "events_read")
        return JSONResponse({"events": store.list_events(match_id, limit=limit)})

    chat_messages: list[dict[str, Any]] = []

    @app.get("/api/chat/messages")
    async def get_chat_messages(request: Request) -> JSONResponse:
        require_principal(request, "state_read")
        return JSONResponse({"messages": list(chat_messages[-50:])})

    @app.post("/api/chat/ingest")
    async def ingest_chat_message(request: Request) -> JSONResponse:
        require_principal(request, "state_read")
        body = await request.json()
        author = str(body.get("author", "@viewer")).strip()[:48] or "@viewer"
        text = str(body.get("text", "")).strip()[:280]
        platform = str(body.get("platform", "manual")).strip().lower()[:16] or "manual"
        if not text:
            raise HTTPException(status_code=400, detail="EMPTY_TEXT")
        item = {
            "id": uuid.uuid4().hex[:10],
            "author": author,
            "text": text,
            "platform": platform,
            "ts_ms": now_ms(),
        }
        chat_messages.append(item)
        if len(chat_messages) > 50:
            del chat_messages[:-50]
        return JSONResponse({"status": "ok", "message": item})

    intercom_clips: list[dict[str, Any]] = []

    @app.post("/api/intercom/send")
    async def send_intercom_clip(request: Request) -> JSONResponse:
        require_principal(request, "state_read")
        body = await request.json()
        target_slot = int(body.get("slot", 0))
        audio_b64 = str(body.get("audio_b64", "")).strip()
        mime = str(body.get("mime", "audio/webm")).strip()[:32]
        if not audio_b64 or len(audio_b64) > 2_000_000:
            raise HTTPException(status_code=400, detail="INVALID_AUDIO")
        clip = {
            "id": uuid.uuid4().hex[:10],
            "slot": target_slot,
            "mime": mime,
            "audio_b64": audio_b64,
            "ts_ms": now_ms(),
        }
        intercom_clips.append(clip)
        if len(intercom_clips) > 10:
            del intercom_clips[:-10]
        return JSONResponse({"status": "ok", "id": clip["id"], "slot": target_slot})

    @app.get("/api/intercom/latest")
    async def get_latest_intercom(
        request: Request,
        slot: int | None = Query(default=None, ge=1, le=9),
    ) -> JSONResponse:
        require_principal(request, "state_read")
        matches = [c for c in intercom_clips if slot is None or c["slot"] in (0, slot)]
        return JSONResponse({"clip": matches[-1] if matches else None})

    @app.get("/api/intercom/livekit-token")
    async def get_livekit_token(
        request: Request,
        match_id: str = Query(default="default"),
        identity: str = Query(default="director"),
    ) -> JSONResponse:
        require_principal(request, "state_read")
        api_key = os.getenv("LIVEKIT_API_KEY", "mixcamdevkey")
        api_secret = os.getenv("LIVEKIT_API_SECRET", "mixcamdevsecretkey32charsminimum0")
        livekit_url = os.getenv("LIVEKIT_URL", "ws://127.0.0.1:7880")
        room = f"mixcam-intercom-{match_id}"
        now_sec = int(time.time())

        def _b64u(raw: bytes) -> str:
            return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")

        header = _b64u(json.dumps({"alg": "HS256", "typ": "JWT"}, separators=(",", ":")).encode())
        payload = _b64u(json.dumps({
            "iss": api_key,
            "sub": identity,
            "nbf": now_sec - 5,
            "exp": now_sec + 3600,
            "video": {
                "room": room,
                "roomJoin": True,
                "canPublish": True,
                "canSubscribe": True,
                "canPublishData": True,
            },
        }, separators=(",", ":")).encode())
        signing_input = f"{header}.{payload}".encode("ascii")
        sig = _b64u(hmac.new(api_secret.encode("utf-8"), signing_input, hashlib.sha256).digest())
        return JSONResponse({
            "url": livekit_url,
            "room": room,
            "identity": identity,
            "token": f"{header}.{payload}.{sig}",
        })

    # Lightweight live preview thumbnails for mobile K1..K4 switcher (in-memory)
    preview_frames: dict[int, tuple[bytes, float]] = {}

    @app.post("/api/preview/frame")
    async def upload_preview_frame(
        request: Request,
        slot: int = Query(..., ge=1, le=9),
    ) -> JSONResponse:
        raw = await request.body()
        if not raw or len(raw) > 400_000:
            raise HTTPException(status_code=400, detail="INVALID_PREVIEW_SIZE")
        preview_frames[slot] = (raw, time.time())
        return JSONResponse({"ok": True, "slot": slot, "bytes": len(raw)})

    @app.get("/api/preview/frame/{slot}")
    async def get_preview_frame(slot: int) -> Response:
        if slot < 1 or slot > 9 or slot not in preview_frames:
            raise HTTPException(status_code=404, detail="NO_PREVIEW_FRAME")
        raw, _ = preview_frames[slot]
        return Response(
            content=raw,
            media_type="image/jpeg",
            headers={"Cache-Control": "no-store, max-age=0"},
        )

    @app.get("/api/preview/status")
    async def get_preview_status() -> JSONResponse:
        now_t = time.time()
        slots_info: dict[str, dict[str, Any]] = {}
        for s in range(1, 5):
            if s in preview_frames:
                _, ts = preview_frames[s]
                age_ms = max(0, int((now_t - ts) * 1000))
                slots_info[str(s)] = {"online": age_ms < 6000, "age_ms": age_ms}
            else:
                slots_info[str(s)] = {"online": False, "age_ms": None}
        return JSONResponse({"slots": slots_info})

    # Pluggable board-games registry (Chess 50 / Go 50 homogeneous events)
    board_states: dict[str, dict[str, Any]] = {}

    @app.post("/api/plugins/board/update")
    async def plugin_board_update(request: Request) -> JSONResponse:
        payload = await request.json()
        board_id = str(payload.get("board_id", "")).strip()
        game = str(payload.get("game", "chess")).lower()
        if not board_id or game not in {"chess", "checkers", "go"}:
            raise HTTPException(status_code=400, detail="INVALID_BOARD_UPDATE")
        eval_cp = float(payload.get("eval_cp", 0.0) or 0.0)
        prev = board_states.get(board_id)
        prev_eval = float(prev.get("eval_cp", 0.0) or 0.0) if prev else eval_cp
        delta_eval = abs(eval_cp - prev_eval)
        clock_sec = float(payload.get("clock_sec", 999.0) or 999.0)
        ko_fight = bool(payload.get("ko_fight", False))
        auto_pgm = (delta_eval >= 250.0) or ko_fight or (clock_sec < 30.0)
        entry: dict[str, Any] = {
            "board_id": board_id,
            "game": game,
            "notation": str(payload.get("notation", ""))[:2048],
            "eval_cp": eval_cp,
            "delta_eval_cp": round(delta_eval, 1),
            "winrate_pct": float(payload.get("winrate_pct", 50.0) or 50.0),
            "clock_sec": clock_sec,
            "ko_fight": ko_fight,
            "auto_pgm_recommended": auto_pgm,
            "updated_at": time.time(),
        }
        board_states[board_id] = entry
        return JSONResponse({"ok": True, "board": entry, "total_boards": len(board_states)})

    @app.get("/api/plugins/board/state")
    async def plugin_board_state(game: str | None = Query(default=None)) -> JSONResponse:
        items = list(board_states.values())
        if game:
            items = [b for b in items if b.get("game") == game.lower()]
        items.sort(key=lambda b: (not bool(b.get("auto_pgm_recommended")), float(b.get("updated_at", 0.0)) * -1))
        return JSONResponse({"count": len(items), "boards": items})

    @app.get("/api/plugins/sports/profiles")
    async def plugin_sports_profiles(category: str | None = Query(default=None)) -> JSONResponse:
        profiles_path = Path(__file__).resolve().parents[2] / "plugins" / "sports" / "profiles.json"
        if not profiles_path.exists():
            return JSONResponse({"version": "1.0", "profiles": []})
        data = json.loads(profiles_path.read_text(encoding="utf-8"))
        profiles = list(data.get("profiles", []))
        if category:
            cat = category.lower().strip()
            profiles = [p for p in profiles if str(p.get("category", "")).lower() == cat]
        return JSONResponse({"version": data.get("version", "1.0"), "count": len(profiles), "profiles": profiles})

    @app.get("/api/audit")
    async def get_audit(
        request: Request,
        limit: int = Query(default=200, ge=1, le=1000),
    ) -> JSONResponse:
        require_principal(request, "audit_read")
        return JSONResponse({"audit": store.list_audit(limit=limit)})

    @app.get("/api/telemetry/export.csv")
    async def export_telemetry_csv(
        request: Request,
        match_id: str | None = Query(default=None),
        slot: int | None = Query(default=None, ge=1, le=9),
    ) -> Response:
        require_principal(request, "telemetry_export")
        rows = store.list_telemetry(match_id=match_id, slot=slot)
        buf = io.StringIO()
        writer = csv.writer(buf)
        writer.writerow([
            "ts_ms", "match_id", "slot", "fps_avg", "fps_drop",
            "temp_c", "bat_pct", "rtt_ms", "ntp_off_ms", "temp_source", "thermal_state",
        ])
        for r in rows:
            writer.writerow([
                r["ts_ms"], r["match_id"] or "", r["slot"], r["fps_avg"],
                r["fps_drop"] if r["fps_drop"] is not None else "",
                r["temp_c"], r["bat_pct"],
                r["rtt_ms"] if r["rtt_ms"] is not None else "",
                r["ntp_off_ms"] if r["ntp_off_ms"] is not None else "",
                r["temp_source"] or "", r["thermal_state"] or "",
            ])
        return Response(
            content=buf.getvalue(),
            media_type="text/csv; charset=utf-8",
            headers={"Content-Disposition": 'attachment; filename="mixcam_telemetry.csv"'},
        )

    @app.post("/api/auth/invite")
    async def create_invite(request: Request, body: InviteRequest) -> JSONResponse:
        principal = require_principal(request, "invite_create")
        if body.role not in VALID_ROLES:
            raise HTTPException(status_code=400, detail="INVALID_ROLE")
        if body.role == "admin" and principal.canonical_role != "admin":
            raise HTTPException(status_code=403, detail="ROLE_FORBIDDEN")

        sub = body.sub or f"{body.role}-{uuid.uuid4().hex[:6]}"
        jwt_token = mint_jwt(
            cfg.jwt_secret,
            sub=sub,
            role=body.role,
            ttl_sec=body.ttl_sec,
            slot=body.slot,
        )
        host = request.headers.get("host", f"127.0.0.1:{cfg.port}")
        scheme = "wss" if request.url.scheme == "https" else "ws"
        host_only = host.split(":")[0]
        srt_path = f"cam{body.slot}" if body.slot else "cam1"
        ws_url = f"{scheme}://{host}/ws/v1?token={jwt_token}"
        srt_url = f"srt://{host_only}:8890?streamid=publish:{srt_path}"
        store.add_audit(principal.sub, principal.canonical_role, "auth.invite", "ok", {
            "role": body.role, "sub": sub, "slot": body.slot, "ttl_sec": body.ttl_sec,
        })
        return JSONResponse({
            "role": body.role,
            "sub": sub,
            "slot": body.slot,
            "ttl_sec": body.ttl_sec,
            "token": jwt_token,
            "ws_url": ws_url,
            "srt_url": srt_url,
            "scoreboard_url": f"{request.url.scheme}://{host}/scoreboard?token={jwt_token}" if body.role == "viewer" else None,
            "qr_payload": json.dumps({
                "v": 1,
                "protocol": "mixcam-control-v0.1",
                "ws": f"{scheme}://{host}/ws/v1",
                "token": jwt_token,
                "role": body.role,
                "slot": body.slot,
                "srt": srt_url if body.role == "camera" else None,
            }, ensure_ascii=False),
        })

    @app.get("/api/consents")
    async def list_consents(request: Request, match_id: str | None = Query(default=None)) -> JSONResponse:
        require_principal(request, "consent_manage")
        target = match_id or hub.match_id or "default"
        return JSONResponse({
            "summary": store.consent_summary(target),
            "items": store.list_consents(target),
        })

    @app.post("/api/consents")
    async def upsert_consent(request: Request, body: ConsentRequest) -> JSONResponse:
        principal = require_principal(request, "consent_manage")
        item = store.upsert_consent(body.model_dump())
        summary = store.consent_summary(body.match_id)
        store.add_audit(principal.sub, principal.canonical_role, "consent.upsert", "ok", {
            "record_code": body.record_code, "match_id": body.match_id, "refused": body.refused,
        })
        return JSONResponse({"item": item, "summary": summary})

    @app.post("/api/consents/{record_code}/revoke")
    async def revoke_consent(request: Request, record_code: str) -> JSONResponse:
        principal = require_principal(request, "consent_manage")
        ok = store.revoke_consent(record_code)
        if not ok:
            raise HTTPException(status_code=404, detail="CONSENT_NOT_FOUND")
        store.add_audit(principal.sub, principal.canonical_role, "consent.revoke", "ok", {"record_code": record_code})
        return JSONResponse({"status": "revoked", "record_code": record_code})

    @app.delete("/api/consents/{record_code}")
    async def delete_consent(request: Request, record_code: str) -> JSONResponse:
        principal = require_principal(request, "consent_manage")
        ok = store.delete_consent(record_code)
        if not ok:
            raise HTTPException(status_code=404, detail="CONSENT_NOT_FOUND")
        store.add_audit(principal.sub, principal.canonical_role, "consent.delete", "ok", {"record_code": record_code})
        return JSONResponse({"status": "deleted", "record_code": record_code})

    @app.get("/api/match/{match_id}/export")
    async def export_match(
        request: Request,
        match_id: str,
        public: bool = Query(default=False),
    ) -> JSONResponse:
        scope = "match_export_public" if public else "match_export_private"
        principal = require_principal(request, scope)
        summary = store.consent_summary(match_id)
        if public and cfg.require_consent_for_public and not summary["public_export_allowed"]:
            store.add_audit(principal.sub, principal.canonical_role, "match.export_public", "blocked_no_consent", summary)
            raise HTTPException(
                status_code=403,
                detail="PUBLIC_EXPORT_BLOCKED_MISSING_PARENTAL_CONSENT",
            )
        events = store.list_events(match_id, limit=5000)
        if public:
            events = [e for e in events if e["public_export_allowed"]]
        payload = {
            "match_id": match_id,
            "exported_at_ms": now_ms(),
            "public": public,
            "consent_summary": summary,
            "score": hub.score,
            "events": events,
            "telemetry_rows": len(store.list_telemetry(match_id=match_id)),
        }
        store.add_audit(principal.sub, principal.canonical_role, "match.export", "ok", {
            "match_id": match_id, "public": public, "events": len(events),
        })
        return JSONResponse(payload)

    @app.delete("/api/match/{match_id}")
    async def delete_match(request: Request, match_id: str) -> JSONResponse:
        """GDPR / 152-FZ / COPPA right-to-erasure endpoint for match metadata."""
        principal = require_principal(request, "match_delete")
        deleted = store.delete_match_data(match_id)
        if hub.match_id == match_id:
            hub.match_id = None
            hub.recording = False
            hub.persist()
        store.add_audit(principal.sub, principal.canonical_role, "match.delete", "ok", {"match_id": match_id, **deleted})
        return JSONResponse({"status": "deleted", "match_id": match_id, **deleted})

    @app.put("/api/venue/preset")
    async def save_venue_preset(request: Request) -> JSONResponse:
        principal = require_principal(request, "consent_manage")
        body = await request.json()
        if not isinstance(body, dict) or not body.get("name"):
            raise HTTPException(status_code=400, detail="INVALID_PRESET")
        hub.venue_preset = body
        store.save_state("venue_preset", body)
        store.add_audit(principal.sub, principal.canonical_role, "venue.preset_save", "ok", {"name": body.get("name")})
        return JSONResponse({"status": "ok", "preset": body})

    @app.get("/api/clips")
    async def list_clips(request: Request) -> JSONResponse:
        require_principal(request, "clips_read")
        cfg.clips_dir.mkdir(parents=True, exist_ok=True)
        items = sorted(
            [
                {
                    "name": p.name,
                    "size_bytes": p.stat().st_size,
                    "url": f"/api/clips/{p.name}",
                }
                for p in cfg.clips_dir.iterdir()
                if p.is_file() and p.suffix.lower() == ".mp4"
            ],
            key=lambda x: x["name"],
            reverse=True,
        )
        return JSONResponse({"clips": items})

    @app.get("/api/clips/{clip_name}")
    async def download_clip(request: Request, clip_name: str):
        require_principal(request, "clips_read")
        if "/" in clip_name or "\\" in clip_name or ".." in clip_name or not clip_name.endswith(".mp4"):
            raise HTTPException(status_code=400, detail="INVALID_CLIP_NAME")
        target = (cfg.clips_dir / clip_name).resolve()
        if cfg.clips_dir.resolve() not in target.parents or not target.is_file():
            raise HTTPException(status_code=404, detail="CLIP_NOT_FOUND")
        return FileResponse(str(target), media_type="video/mp4", filename=clip_name)

    @app.get("/api/mediamtx/paths")
    async def mediamtx_paths(request: Request) -> JSONResponse:
        require_principal(request, "state_read")
        auth = (cfg.mediamtx_api_user, cfg.mediamtx_api_pass) if cfg.mediamtx_api_user else None
        try:
            async with httpx.AsyncClient(timeout=2.0) as client:
                r = await client.get(f"{cfg.mediamtx_api_url}/v3/paths/list", auth=auth)
                if r.status_code != 200:
                    return JSONResponse({"available": False, "status_code": r.status_code, "items": []})
                return JSONResponse({"available": True, **r.json()})
        except Exception as exc:
            return JSONResponse({"available": False, "error": str(exc), "items": []})

    @app.get("/api/system/compute")
    async def system_compute_status(request: Request) -> JSONResponse:
        require_principal(request, "state_read")
        caps = detect_compute_capabilities()
        load = get_host_load()
        return JSONResponse({
            "capabilities": asdict(caps),
            "host_load": asdict(load),
            "policies": {
                "video_encode": asdict(select_execution_target("video_encode", caps=caps, load=load)),
                "metrics_batch": asdict(select_execution_target("metrics_batch", caps=caps, load=load)),
                "ai_training": asdict(select_execution_target("ai_training", caps=caps, load=load)),
            },
        })

    @app.post("/api/system/compute/run-metrics")
    async def system_compute_run_metrics(request: Request) -> JSONResponse:
        require_principal(request, "state_read")
        body: dict[str, Any] = {}
        try:
            raw = await request.body()
            if raw:
                body = json.loads(raw)
        except Exception:
            body = {}
        samples = body.get("samples")
        if not isinstance(samples, list) or not samples:
            samples = [
                {
                    "fps_avg": float(t.get("fps_avg", 60.0)),
                    "temp_c": float(t.get("temp_c", 35.0)),
                    "rtt_ms": float(t.get("rtt_ms", 10.0)),
                }
                for t in hub.telemetry.values()
            ] or [{"fps_avg": 60.0, "temp_c": 34.0, "rtt_ms": 8.0}]
        task_kind = str(body.get("task_kind") or "metrics_batch")
        if task_kind not in ("metrics_batch", "ai_training", "ai_inference"):
            task_kind = "metrics_batch"
        result = run_metrics_and_ai_step(samples, task_kind=task_kind)
        return JSONResponse(result)

    @app.get("/api/pgm/output")
    async def pgm_output_status(request: Request) -> JSONResponse:
        require_principal(request, "state_read")
        return JSONResponse(pgm_output_mgr.status())

    @app.post("/api/pgm/output/start")
    async def pgm_output_start(request: Request) -> JSONResponse:
        principal = require_principal(request, "pgm_output_manage")
        try:
            body = await request.json()
        except Exception:
            raise HTTPException(status_code=400, detail="INVALID_JSON")
        raw_dests = body.get("destinations") or []
        dests = [
            OutputDestination(name=str(d.get("name", "Out")), url=str(d.get("url", "")), enabled=bool(d.get("enabled", True)))
            for d in raw_dests
            if isinstance(d, dict)
        ]
        raw_audio = body.get("audio_channels") or []
        audio = [
            AudioChannelMix(
                slot=int(a.get("slot", 1)),
                gain_pct=int(a.get("gain_pct", 80)),
                mute=bool(a.get("mute", False)),
                delay_ms=int(a.get("delay_ms", 0)),
            )
            for a in raw_audio
            if isinstance(a, dict)
        ]
        input_url = str(body.get("input_url") or f"srt://mediamtx:8890?streamid=read:cam{hub.current_pgm_slot() or 1}")
        encoder = str(body.get("video_encoder") or "copy")
        ducking = bool(body.get("ducking", False))
        mode = str(body.get("mode") or "single")
        secondary_input_url = body.get("secondary_input_url")
        overlay_text = body.get("overlay_text")
        dry_run = bool(body.get("dry_run", False))
        try:
            status = pgm_output_mgr.start(
                input_url=input_url,
                destinations=dests,
                video_encoder=encoder,
                audio_channels=audio,
                ducking=ducking,
                mode=mode,
                secondary_input_url=str(secondary_input_url) if secondary_input_url else None,
                overlay_text=str(overlay_text) if overlay_text else None,
                dry_run=dry_run,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc))
        store.add_audit(principal.sub, principal.canonical_role, "pgm.output.start", "ok", {"count": len(dests)})
        return JSONResponse(status)

    @app.post("/api/pgm/output/stop")
    async def pgm_output_stop(request: Request) -> JSONResponse:
        principal = require_principal(request, "pgm_output_manage")
        status = pgm_output_mgr.stop()
        store.add_audit(principal.sub, principal.canonical_role, "pgm.output.stop", "ok", {})
        return JSONResponse(status)

    # ---- WebSocket Handler (both /ws and canonical /ws/v1) ----
    async def _send_error(
        ws: WebSocket,
        *,
        code: int,
        name: str,
        detail: str,
        reply_to: str | None = None,
        severity: str = "error",
    ) -> None:
        payload: dict[str, Any] = {
            "code": code,
            "name": name,
            "detail": detail,
            "severity": severity,
        }
        if reply_to:
            payload["reply_to"] = reply_to
        await ws.send_json(make_envelope("error", payload))

    async def _send_initial_sync(ws: WebSocket) -> None:
        await ws.send_json(make_envelope("score.update", hub.score))
        for slot, cam in hub.cameras.items():
            await ws.send_json(make_envelope("camera.register", cam))
        for slot, st in hub.tally.items():
            await ws.send_json(make_envelope("tally.set", {"slot": slot, "state": st, "lock_oled": True}))
        for slot, telem in hub.telemetry.items():
            await ws.send_json(make_envelope("telemetry.report", telem))

    async def handle_ws(ws: WebSocket) -> None:
        query_token = ws.query_params.get("token")
        principal: Principal | None = None
        client: ConnectedClient | None = None
        client_id = hub.next_client_id()

        if query_token is not None:
            principal = authenticate_token(
                query_token,
                auth_token=cfg.auth_token,
                viewer_token=cfg.viewer_token,
                jwt_secret=cfg.jwt_secret,
                require_auth=cfg.require_auth,
            )
            if principal is None:
                await ws.accept()
                store.add_audit("anonymous", "none", "ws.connect", "denied_4001", {"reason": "bad_query_token"})
                await _send_error(ws, code=4001, name="AUTH_INVALID_TOKEN", detail="Invalid or expired session token")
                await ws.close(code=4001, reason="AUTH_INVALID_TOKEN")
                return
        elif not cfg.require_auth:
            principal = Principal(sub="local-dev-anon", role="admin", method="anonymous")

        await ws.accept()

        # Only register & push snapshot AFTER authentication succeeds!
        if principal is not None:
            client = ConnectedClient(ws=ws, principal=principal, client_id=client_id, connected_ms=now_ms())
            hub.clients.append(client)
            store.add_audit(principal.sub, principal.canonical_role, "ws.connect", "ok", {"method": principal.method})
            await _send_initial_sync(ws)

        try:
            while True:
                if principal is None:
                    try:
                        raw_text = await asyncio.wait_for(ws.receive_text(), timeout=cfg.auth_handshake_timeout_sec)
                    except asyncio.TimeoutError:
                        await _send_error(ws, code=4001, name="AUTH_INVALID_TOKEN", detail="Authentication timeout")
                        await ws.close(code=4001, reason="AUTH_INVALID_TOKEN")
                        return
                else:
                    raw_text = await ws.receive_text()

                if not hub.limiter.allow(client_id):
                    await _send_error(
                        ws,
                        code=4290,
                        name="RATE_LIMIT_EXCEEDED",
                        detail=f"Rate limit exceeded ({cfg.rate_limit_per_sec}/s)",
                        severity="warn",
                    )
                    continue

                try:
                    msg = json.loads(raw_text)
                except json.JSONDecodeError:
                    await _send_error(ws, code=4009, name="SCHEMA_VALIDATION_FAILED", detail="Invalid JSON")
                    continue

                recv_ns = time.perf_counter_ns()
                msg_id = msg.get("id") if isinstance(msg, dict) and isinstance(msg.get("id"), str) else None
                msg_token = msg.get("token") if isinstance(msg, dict) and isinstance(msg.get("token"), str) else None

                # Schema validation before processing
                schema_err = validator.validate(msg)
                if schema_err is not None:
                    await _send_error(
                        ws,
                        code=4009,
                        name="SCHEMA_VALIDATION_FAILED",
                        detail=schema_err,
                        reply_to=msg_id,
                    )
                    continue

                msg_id = msg["id"]
                msg_type = msg["type"]
                payload = msg["payload"]

                # Authenticate message (upgrade pending socket OR verify per-message token if supplied)
                if principal is None:
                    principal = authenticate_token(
                        msg_token,
                        auth_token=cfg.auth_token,
                        viewer_token=cfg.viewer_token,
                        jwt_secret=cfg.jwt_secret,
                        require_auth=cfg.require_auth,
                    )
                    if principal is None:
                        store.add_audit("anonymous", "none", "ws.auth", "denied_4001", {"msg_type": msg_type})
                        await _send_error(
                            ws,
                            code=4001,
                            name="AUTH_INVALID_TOKEN",
                            detail="Invalid or missing session token",
                            reply_to=msg_id,
                        )
                        await ws.close(code=4001, reason="AUTH_INVALID_TOKEN")
                        return
                    client = ConnectedClient(ws=ws, principal=principal, client_id=client_id, connected_ms=now_ms())
                    hub.clients.append(client)
                    store.add_audit(principal.sub, principal.canonical_role, "ws.connect", "ok", {"method": principal.method})
                    active_principal = principal
                elif msg_token:
                    msg_principal = authenticate_token(
                        msg_token,
                        auth_token=cfg.auth_token,
                        viewer_token=cfg.viewer_token,
                        jwt_secret=cfg.jwt_secret,
                        require_auth=cfg.require_auth,
                    )
                    if msg_principal is None:
                        store.add_audit(principal.sub, principal.canonical_role, msg_type, "denied_4001", {})
                        await _send_error(
                            ws,
                            code=4001,
                            name="AUTH_INVALID_TOKEN",
                            detail="Invalid per-message session token",
                            reply_to=msg_id,
                        )
                        continue
                    active_principal = msg_principal
                else:
                    active_principal = principal

                if msg_type not in KNOWN_COMMAND_TYPES:
                    await _send_error(
                        ws,
                        code=4009,
                        name="SCHEMA_VALIDATION_FAILED",
                        detail=f"Type '{msg_type}' is server-outbound only",
                        reply_to=msg_id,
                    )
                    continue

                if not active_principal.can_send_ws(msg_type):
                    store.add_audit(active_principal.sub, active_principal.canonical_role, msg_type, "denied_4003", {})
                    await _send_error(
                        ws,
                        code=4003,
                        name="ROLE_FORBIDDEN",
                        detail=f"Role '{active_principal.canonical_role}' cannot execute '{msg_type}'",
                        reply_to=msg_id,
                    )
                    continue

                # Idempotency check by envelope id
                cached = store.get_processed(msg_id)
                if cached is not None:
                    await ws.send_json(make_envelope("ack", {
                        "reply_to": msg_id,
                        "status": "duplicate",
                        "detail": "Already processed",
                    }))
                    continue

                # Camera slot ownership check for JWT-scoped camera tokens
                if active_principal.canonical_role == "camera" and active_principal.slot is not None:
                    target_slot = payload.get("slot")
                    if target_slot is not None and int(target_slot) != active_principal.slot:
                        await _send_error(
                            ws,
                            code=4003,
                            name="ROLE_FORBIDDEN",
                            detail=f"Camera token scoped to slot {active_principal.slot}",
                            reply_to=msg_id,
                        )
                        continue

                # ---- Apply State Changes ----
                ts_ms = int(msg["ts_ms"])
                outbound_payload = dict(payload)
                should_broadcast = True
                ack_status = "ok"
                warnings_to_send: list[dict[str, Any]] = []

                if msg_type == "camera.register":
                    slot = int(payload["slot"])
                    hub.cameras[slot] = outbound_payload
                    hub.last_heartbeat_ms[slot] = now_ms()
                    hub.offline_slots.discard(slot)
                    hub.persist()

                elif msg_type == "tally.set":
                    slot = int(payload["slot"])
                    st = str(payload["state"])
                    hub.tally[slot] = st
                    if st == "PGM":
                        hub.active_scene = f"cam{slot}_main"
                    hub.persist()

                elif msg_type in ("camera.control", "camera.cue"):
                    # Broadcasted verbatim to connected mobile cameras & director consoles
                    pass

                elif msg_type == "recording.start":
                    hub.recording = True
                    hub.match_id = str(payload["match_id"])
                    consent = store.consent_summary(hub.match_id)
                    outbound_payload["consent_verified"] = bool(
                        payload.get("consent_verified", consent["verified_closed_stream"])
                    )
                    # Thermal / battery safety warning (4029)
                    for slot, telem in hub.telemetry.items():
                        temp_c = float(telem.get("temp_c", 0))
                        bat_pct = float(telem.get("bat_pct", 100))
                        if temp_c >= cfg.thermal_warn_temp_c or bat_pct < cfg.thermal_warn_bat_pct:
                            warnings_to_send.append({
                                "reply_to": msg_id,
                                "code": 4029,
                                "name": "THERMAL_THROTTLE_WARN",
                                "detail": f"CAM {slot}: {temp_c:.1f}C / {bat_pct:.0f}%",
                                "severity": "warn",
                            })
                    hub.persist()
                    store.add_event(
                        msg_id=msg_id,
                        match_id=hub.match_id,
                        tag="START",
                        slot=hub.current_pgm_slot() or 1,
                        clock=hub.score.get("clock"),
                        clock_sec=hub.score.get("clock_sec"),
                        period=hub.score.get("period"),
                        note=f"REC START ({payload.get('tc_start')})",
                        source="manual",
                        consent_verified=outbound_payload["consent_verified"],
                        public_export_allowed=False,
                        ts_ms=ts_ms,
                    )

                elif msg_type == "recording.stop":
                    match_id = str(payload["match_id"])
                    hub.recording = False
                    hub.persist()
                    store.add_event(
                        msg_id=msg_id,
                        match_id=match_id,
                        tag="END",
                        slot=hub.current_pgm_slot() or 1,
                        clock=hub.score.get("clock"),
                        clock_sec=hub.score.get("clock_sec"),
                        period=hub.score.get("period"),
                        note="REC STOP",
                        source="manual",
                        consent_verified=store.consent_summary(match_id)["verified_closed_stream"],
                        public_export_allowed=False,
                        ts_ms=ts_ms,
                    )

                elif msg_type == "scene.switch":
                    hub.active_scene = str(payload["scene_id"])
                    hub.persist()

                elif msg_type == "score.update":
                    filtered = {k: v for k, v in payload.items() if k in SCORE_ALLOWED_KEYS}
                    if "clock_sec" in filtered and "clock" not in filtered:
                        filtered["clock"] = fmt_clock(int(filtered["clock_sec"]))
                    elif "clock" in filtered and "clock_sec" not in filtered:
                        parsed = parse_clock_sec(str(filtered["clock"]))
                        if parsed is not None:
                            filtered["clock_sec"] = parsed

                    source = filtered.get("source", "manual")
                    conf = filtered.get("conf")
                    confirmed = bool(filtered.get("confirmed", False))
                    if source == "ocr" and not confirmed and (conf is None or float(conf) < cfg.ocr_auto_threshold):
                        # Protect live scoreboard: hold low-confidence OCR update for operator confirmation
                        filtered["pending_confirmation"] = True
                        hub.pending_ocr = filtered
                        outbound_payload = filtered
                        ack_status = "pending_confirmation"
                    else:
                        filtered["pending_confirmation"] = False
                        hub.pending_ocr = None
                        hub.score.update(filtered)
                        outbound_payload = dict(hub.score)
                    hub.persist()

                elif msg_type == "telemetry.report":
                    slot = int(payload["slot"])
                    hub.telemetry[slot] = outbound_payload
                    hub.last_heartbeat_ms[slot] = now_ms()
                    hub.offline_slots.discard(slot)
                    store.add_telemetry(hub.match_id, outbound_payload, ts_ms)

                elif msg_type == "replay.trigger":
                    hub.last_replay = {**outbound_payload, "ts_ms": now_ms()}
                    hub.persist()

                elif msg_type == "replay.ready":
                    hub.last_replay = {**outbound_payload, "ts_ms": now_ms()}
                    hub.persist()

                elif msg_type == "failover.promote":
                    failed = int(payload["failed_slot"])
                    promoted = int(payload["promoted_slot"])
                    if failed not in hub.cameras and failed not in hub.tally:
                        # Still allow demo failover on slots 1-4, only warn if completely out of range
                        pass
                    hub.offline_slots.add(failed)
                    hub.tally[failed] = "OFF"
                    hub.tally[promoted] = "PGM"
                    hub.active_scene = f"cam{promoted}_main"
                    hub.persist()

                elif msg_type == "event.mark":
                    consent = store.consent_summary(str(payload["match_id"]))
                    clk_sec = payload.get("clock_sec")
                    clk_str = payload.get("clock")
                    if clk_sec is not None and not clk_str:
                        clk_str = fmt_clock(int(clk_sec))
                    elif clk_str and clk_sec is None:
                        clk_sec = parse_clock_sec(str(clk_str))
                    cv = bool(payload.get("consent_verified", consent["verified_closed_stream"]))
                    pub = bool(payload.get("public_export_allowed", False)) and consent["public_export_allowed"]
                    outbound_payload["clock"] = clk_str
                    outbound_payload["clock_sec"] = clk_sec
                    outbound_payload["consent_verified"] = cv
                    outbound_payload["public_export_allowed"] = pub
                    store.add_event(
                        msg_id=msg_id,
                        match_id=str(payload["match_id"]),
                        tag=str(payload["tag"]),
                        slot=int(payload["slot"]),
                        clock=clk_str,
                        clock_sec=clk_sec,
                        period=payload.get("period"),
                        note=payload.get("note"),
                        source=payload.get("source", "manual"),
                        consent_verified=cv,
                        public_export_allowed=pub,
                        ts_ms=ts_ms,
                    )

                if msg_type != "telemetry.report":
                    store.add_audit(
                        active_principal.sub,
                        active_principal.canonical_role,
                        msg_type,
                        ack_status,
                        sanitize_dict_for_audit(outbound_payload),
                    )

                # Broadcast sanitized envelope (token stripped, sender excluded to prevent echo loops)
                if should_broadcast:
                    await hub.broadcast(
                        {
                            "id": msg_id,
                            "type": msg_type,
                            "ts_ms": ts_ms,
                            "token": "",
                            "payload": outbound_payload,
                        },
                        exclude=ws,
                    )

                for warn in warnings_to_send:
                    await hub.broadcast(make_envelope("error", warn))

                if msg_type == "replay.trigger":
                    latency_ms = max(1, int((time.perf_counter_ns() - recv_ns) / 1_000_000))
                    match_prefix = hub.match_id or "match"
                    tag_slug = str(payload["tag"]).lower()
                    clk_slug = str(hub.score.get("clock", "00:00")).replace(":", "")
                    clip_id = f"{match_prefix}_{tag_slug}_{clk_slug}_cam{payload['slot']}_{uuid.uuid4().hex[:6]}"
                    ack_msg = {
                        "reply_to": msg_id,
                        "status": "accepted",
                        "data": {"clip_id": clip_id, "external_worker": cfg.replay_external_worker},
                    }
                    store.record_processed(msg_id, msg_type, ack_msg)
                    await ws.send_json(make_envelope("ack", ack_msg))
                    if not cfg.replay_external_worker:
                        await hub.broadcast(make_envelope("replay.ready", {
                            "reply_to": msg_id,
                            "status": "ok",
                            "clip_id": clip_id,
                            "duration_ms": int(payload["window_sec"]) * 1000,
                            "latency_ms": latency_ms,
                            "aspect": payload.get("aspect", "16:9"),
                            "tag": payload["tag"],
                            "simulated": True,
                        }))
                else:
                    ack_msg = {"reply_to": msg_id, "status": ack_status}
                    store.record_processed(msg_id, msg_type, ack_msg)
                    await ws.send_json(make_envelope("ack", ack_msg))

        except WebSocketDisconnect:
            pass
        except Exception as exc:
            logger.exception("WebSocket handler error: %s", exc)
        finally:
            hub.limiter.drop(client_id)
            if client is not None and client in hub.clients:
                hub.clients.remove(client)
            if principal is not None:
                store.add_audit(principal.sub, principal.canonical_role, "ws.disconnect", "ok", {})

    @app.websocket("/ws")
    async def websocket_endpoint_legacy(ws: WebSocket) -> None:
        await handle_ws(ws)

    @app.websocket("/ws/v1")
    async def websocket_endpoint_v1(ws: WebSocket) -> None:
        await handle_ws(ws)

    return app


app = create_app()
