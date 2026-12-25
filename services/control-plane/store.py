"""SQLite (WAL) persistence for MixCam Control Plane:
- hub_state snapshot (for <=10s tablet/server recovery)
- match_events timeline (with consent flags)
- telemetry_log (CSV export for 90-min thermal test)
- audit_log (security & operator actions, secrets redacted)
- processed_ids (command idempotency)
- consents (parent/guardian consent registry metadata for GDPR / 152-FZ / COPPA)
"""

from __future__ import annotations

import json
import sqlite3
import threading
import time
from pathlib import Path
from typing import Any


def _now_ms() -> int:
    return int(time.time() * 1000)


class MixCamStore:
    def __init__(self, db_path: Path) -> None:
        self.db_path = db_path
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(str(db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._init_schema()

    def _init_schema(self) -> None:
        with self._lock:
            self._conn.executescript(
                """
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=NORMAL;
                PRAGMA foreign_keys=ON;

                CREATE TABLE IF NOT EXISTS hub_state (
                    key TEXT PRIMARY KEY,
                    value_json TEXT NOT NULL,
                    updated_ms INTEGER NOT NULL
                );

                CREATE TABLE IF NOT EXISTS match_events (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    msg_id TEXT UNIQUE,
                    match_id TEXT NOT NULL,
                    tag TEXT NOT NULL,
                    slot INTEGER NOT NULL,
                    clock TEXT,
                    clock_sec INTEGER,
                    period INTEGER,
                    note TEXT,
                    source TEXT,
                    consent_verified INTEGER NOT NULL DEFAULT 0,
                    public_export_allowed INTEGER NOT NULL DEFAULT 0,
                    ts_ms INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_events_match ON match_events(match_id, ts_ms);

                CREATE TABLE IF NOT EXISTS telemetry_log (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    match_id TEXT,
                    slot INTEGER NOT NULL,
                    fps_avg REAL NOT NULL,
                    fps_drop REAL,
                    temp_c REAL NOT NULL,
                    bat_pct REAL NOT NULL,
                    rtt_ms REAL,
                    ntp_off_ms REAL,
                    temp_source TEXT,
                    thermal_state TEXT,
                    ts_ms INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_telem_match ON telemetry_log(match_id, slot, ts_ms);

                CREATE TABLE IF NOT EXISTS audit_log (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    actor_sub TEXT NOT NULL,
                    actor_role TEXT NOT NULL,
                    action TEXT NOT NULL,
                    outcome TEXT NOT NULL,
                    detail_json TEXT,
                    ts_ms INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_audit_ts ON audit_log(ts_ms);

                CREATE TABLE IF NOT EXISTS processed_ids (
                    msg_id TEXT PRIMARY KEY,
                    msg_type TEXT NOT NULL,
                    response_json TEXT NOT NULL,
                    ts_ms INTEGER NOT NULL
                );

                CREATE TABLE IF NOT EXISTS consents (
                    record_code TEXT PRIMARY KEY,
                    match_id TEXT NOT NULL,
                    team_name TEXT,
                    jersey_no TEXT,
                    allow_closed_stream INTEGER NOT NULL DEFAULT 0,
                    allow_archive INTEGER NOT NULL DEFAULT 0,
                    allow_coach_analysis INTEGER NOT NULL DEFAULT 0,
                    allow_public_clips INTEGER NOT NULL DEFAULT 0,
                    allow_ai_training INTEGER NOT NULL DEFAULT 0,
                    refused INTEGER NOT NULL DEFAULT 0,
                    status TEXT NOT NULL DEFAULT 'active',
                    ttl_raw_days INTEGER NOT NULL DEFAULT 30,
                    ttl_archive_months INTEGER NOT NULL DEFAULT 6,
                    updated_ms INTEGER NOT NULL,
                    revoked_ms INTEGER
                );
                CREATE INDEX IF NOT EXISTS idx_consents_match ON consents(match_id, status);
                """
            )
            self._conn.commit()

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    def ping(self) -> bool:
        try:
            with self._lock:
                self._conn.execute("SELECT 1").fetchone()
            return True
        except Exception:
            return False

    # ---- hub_state ----
    def save_state(self, key: str, value: Any) -> None:
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO hub_state(key, value_json, updated_ms)
                VALUES (?, ?, ?)
                ON CONFLICT(key) DO UPDATE SET value_json=excluded.value_json, updated_ms=excluded.updated_ms
                """,
                (key, json.dumps(value, ensure_ascii=False), _now_ms()),
            )
            self._conn.commit()

    def load_state(self, key: str, default: Any = None) -> Any:
        with self._lock:
            row = self._conn.execute(
                "SELECT value_json FROM hub_state WHERE key = ?", (key,)
            ).fetchone()
        if row is None:
            return default
        try:
            return json.loads(row["value_json"])
        except Exception:
            return default

    # ---- idempotency ----
    def get_processed(self, msg_id: str) -> dict[str, Any] | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT response_json FROM processed_ids WHERE msg_id = ?", (msg_id,)
            ).fetchone()
        if row is None:
            return None
        return json.loads(row["response_json"])

    def record_processed(self, msg_id: str, msg_type: str, response: dict[str, Any]) -> None:
        with self._lock:
            self._conn.execute(
                """
                INSERT OR IGNORE INTO processed_ids(msg_id, msg_type, response_json, ts_ms)
                VALUES (?, ?, ?, ?)
                """,
                (msg_id, msg_type, json.dumps(response, ensure_ascii=False), _now_ms()),
            )
            # Keep table bounded to last 5000 command IDs
            self._conn.execute(
                """
                DELETE FROM processed_ids
                WHERE msg_id IN (
                    SELECT msg_id FROM processed_ids ORDER BY ts_ms DESC LIMIT -1 OFFSET 5000
                )
                """
            )
            self._conn.commit()

    # ---- match_events ----
    def add_event(
        self,
        *,
        msg_id: str | None,
        match_id: str,
        tag: str,
        slot: int,
        clock: str | None = None,
        clock_sec: int | None = None,
        period: int | None = None,
        note: str | None = None,
        source: str | None = None,
        consent_verified: bool = False,
        public_export_allowed: bool = False,
        ts_ms: int | None = None,
    ) -> dict[str, Any]:
        ts = ts_ms if ts_ms is not None else _now_ms()
        with self._lock:
            self._conn.execute(
                """
                INSERT OR IGNORE INTO match_events(
                    msg_id, match_id, tag, slot, clock, clock_sec, period, note, source,
                    consent_verified, public_export_allowed, ts_ms
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    msg_id,
                    match_id,
                    tag,
                    slot,
                    clock,
                    clock_sec,
                    period,
                    note,
                    source,
                    int(consent_verified),
                    int(public_export_allowed),
                    ts,
                ),
            )
            self._conn.commit()
        return {
            "msg_id": msg_id,
            "match_id": match_id,
            "tag": tag,
            "slot": slot,
            "clock": clock,
            "clock_sec": clock_sec,
            "period": period,
            "note": note,
            "source": source,
            "consent_verified": consent_verified,
            "public_export_allowed": public_export_allowed,
            "ts_ms": ts,
        }

    def list_events(self, match_id: str | None = None, limit: int = 500) -> list[dict[str, Any]]:
        with self._lock:
            if match_id:
                rows = self._conn.execute(
                    "SELECT * FROM match_events WHERE match_id = ? ORDER BY ts_ms DESC LIMIT ?",
                    (match_id, limit),
                ).fetchall()
            else:
                rows = self._conn.execute(
                    "SELECT * FROM match_events ORDER BY ts_ms DESC LIMIT ?",
                    (limit,),
                ).fetchall()
        return [
            {
                **dict(r),
                "consent_verified": bool(r["consent_verified"]),
                "public_export_allowed": bool(r["public_export_allowed"]),
            }
            for r in rows
        ]

    # ---- telemetry ----
    def add_telemetry(self, match_id: str | None, payload: dict[str, Any], ts_ms: int) -> None:
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO telemetry_log(
                    match_id, slot, fps_avg, fps_drop, temp_c, bat_pct, rtt_ms, ntp_off_ms,
                    temp_source, thermal_state, ts_ms
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    match_id,
                    int(payload["slot"]),
                    float(payload["fps_avg"]),
                    payload.get("fps_drop"),
                    float(payload["temp_c"]),
                    float(payload["bat_pct"]),
                    payload.get("rtt_ms"),
                    payload.get("ntp_off_ms"),
                    payload.get("temp_source"),
                    payload.get("thermal_state"),
                    int(ts_ms),
                ),
            )
            self._conn.commit()

    def list_telemetry(self, match_id: str | None = None, slot: int | None = None, limit: int = 10000) -> list[dict[str, Any]]:
        clauses: list[str] = []
        params: list[Any] = []
        if match_id:
            clauses.append("match_id = ?")
            params.append(match_id)
        if slot is not None:
            clauses.append("slot = ?")
            params.append(int(slot))
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
        params.append(limit)
        with self._lock:
            rows = self._conn.execute(
                f"SELECT * FROM telemetry_log {where} ORDER BY ts_ms ASC LIMIT ?",
                params,
            ).fetchall()
        return [dict(r) for r in rows]

    # ---- audit ----
    def add_audit(self, actor_sub: str, actor_role: str, action: str, outcome: str, detail: dict[str, Any] | None = None) -> None:
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO audit_log(actor_sub, actor_role, action, outcome, detail_json, ts_ms)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                (
                    actor_sub,
                    actor_role,
                    action,
                    outcome,
                    json.dumps(detail or {}, ensure_ascii=False),
                    _now_ms(),
                ),
            )
            self._conn.commit()

    def list_audit(self, limit: int = 200) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT * FROM audit_log ORDER BY ts_ms DESC LIMIT ?", (limit,)
            ).fetchall()
        out = []
        for r in rows:
            d = dict(r)
            d["detail"] = json.loads(d.pop("detail_json") or "{}")
            out.append(d)
        return out

    # ---- consents (GDPR / 152-FZ / COPPA metadata only, no PII raw dumps) ----
    def upsert_consent(self, data: dict[str, Any]) -> dict[str, Any]:
        now = _now_ms()
        record_code = str(data["record_code"]).strip()
        refused = bool(data.get("refused", False))
        status = "refused" if refused else str(data.get("status", "active"))
        # Strict default: third-party AI training MUST default to False.
        allow_ai = bool(data.get("allow_ai_training", False))
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO consents(
                    record_code, match_id, team_name, jersey_no,
                    allow_closed_stream, allow_archive, allow_coach_analysis,
                    allow_public_clips, allow_ai_training, refused, status,
                    ttl_raw_days, ttl_archive_months, updated_ms, revoked_ms
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)
                ON CONFLICT(record_code) DO UPDATE SET
                    match_id=excluded.match_id,
                    team_name=excluded.team_name,
                    jersey_no=excluded.jersey_no,
                    allow_closed_stream=excluded.allow_closed_stream,
                    allow_archive=excluded.allow_archive,
                    allow_coach_analysis=excluded.allow_coach_analysis,
                    allow_public_clips=excluded.allow_public_clips,
                    allow_ai_training=excluded.allow_ai_training,
                    refused=excluded.refused,
                    status=excluded.status,
                    ttl_raw_days=excluded.ttl_raw_days,
                    ttl_archive_months=excluded.ttl_archive_months,
                    updated_ms=excluded.updated_ms,
                    revoked_ms=NULL
                """,
                (
                    record_code,
                    str(data["match_id"]),
                    str(data.get("team_name") or ""),
                    str(data.get("jersey_no") or ""),
                    int(bool(data.get("allow_closed_stream", False)) and not refused),
                    int(bool(data.get("allow_archive", False)) and not refused),
                    int(bool(data.get("allow_coach_analysis", False)) and not refused),
                    int(bool(data.get("allow_public_clips", False)) and not refused),
                    int(allow_ai and not refused),
                    int(refused),
                    status,
                    int(data.get("ttl_raw_days", 30)),
                    int(data.get("ttl_archive_months", 6)),
                    now,
                ),
            )
            self._conn.commit()
        return self.get_consent(record_code) or {}

    def get_consent(self, record_code: str) -> dict[str, Any] | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT * FROM consents WHERE record_code = ?", (record_code,)
            ).fetchone()
        return self._consent_row(row) if row else None

    def list_consents(self, match_id: str | None = None) -> list[dict[str, Any]]:
        with self._lock:
            if match_id:
                rows = self._conn.execute(
                    "SELECT * FROM consents WHERE match_id = ? ORDER BY updated_ms DESC",
                    (match_id,),
                ).fetchall()
            else:
                rows = self._conn.execute(
                    "SELECT * FROM consents ORDER BY updated_ms DESC"
                ).fetchall()
        return [self._consent_row(r) for r in rows]

    def revoke_consent(self, record_code: str) -> bool:
        with self._lock:
            cur = self._conn.execute(
                """
                UPDATE consents
                SET status='revoked', allow_closed_stream=0, allow_archive=0,
                    allow_coach_analysis=0, allow_public_clips=0, allow_ai_training=0,
                    revoked_ms=?, updated_ms=?
                WHERE record_code = ?
                """,
                (_now_ms(), _now_ms(), record_code),
            )
            self._conn.commit()
            return cur.rowcount > 0

    def delete_consent(self, record_code: str) -> bool:
        with self._lock:
            cur = self._conn.execute(
                "DELETE FROM consents WHERE record_code = ?", (record_code,)
            )
            self._conn.commit()
            return cur.rowcount > 0

    def consent_summary(self, match_id: str) -> dict[str, Any]:
        items = self.list_consents(match_id)
        total = len(items)
        active = sum(1 for x in items if x["status"] == "active" and not x["refused"])
        refused = sum(1 for x in items if x["refused"])
        revoked = sum(1 for x in items if x["status"] == "revoked")
        public_all = total > 0 and active == total and all(x["allow_public_clips"] for x in items)
        verified_closed = total > 0 and refused == 0 and revoked == 0 and all(
            x["status"] == "active" and x["allow_closed_stream"] for x in items
        )
        return {
            "match_id": match_id,
            "total": total,
            "active": active,
            "refused": refused,
            "revoked": revoked,
            "verified_closed_stream": verified_closed,
            "public_export_allowed": public_all,
        }

    # ---- GDPR / 152-FZ / COPPA right-to-erasure ----
    def delete_match_data(self, match_id: str) -> dict[str, int]:
        with self._lock:
            ev_cur = self._conn.execute("DELETE FROM match_events WHERE match_id = ?", (match_id,))
            tm_cur = self._conn.execute("DELETE FROM telemetry_log WHERE match_id = ?", (match_id,))
            cs_cur = self._conn.execute("DELETE FROM consents WHERE match_id = ?", (match_id,))
            self._conn.commit()
        return {
            "events_deleted": ev_cur.rowcount,
            "telemetry_deleted": tm_cur.rowcount,
            "consents_deleted": cs_cur.rowcount,
        }

    @staticmethod
    def _consent_row(row: sqlite3.Row) -> dict[str, Any]:
        d = dict(row)
        for k in (
            "allow_closed_stream",
            "allow_archive",
            "allow_coach_analysis",
            "allow_public_clips",
            "allow_ai_training",
            "refused",
        ):
            d[k] = bool(d[k])
        return d
