"""Security helpers: constant-time auth, stdlib HS256 JWT, RBAC, rate limiting, redaction."""

from __future__ import annotations

import base64
import collections
import hashlib
import hmac
import json
import time
from dataclasses import dataclass
from typing import Any

# Canonical unified role model (see docs/architecture/ADR-001-baseline-decisions.md).
# `operator` is accepted as an alias for `director` for backward compatibility with TZ v1.5 p.11.
VALID_ROLES = frozenset({"admin", "director", "operator", "camera", "coach", "viewer"})

ROLE_ALIASES = {"operator": "director"}

# Allowed inbound WebSocket command types per canonical role.
ROLE_PERMISSIONS: dict[str, frozenset[str]] = {
    "admin": frozenset({
        "camera.register",
        "tally.set",
        "recording.start",
        "recording.stop",
        "scene.switch",
        "replay.trigger",
        "replay.ready",
        "score.update",
        "telemetry.report",
        "failover.promote",
        "event.mark",
        "camera.control",
        "camera.cue",
    }),
    "director": frozenset({
        "camera.register",
        "tally.set",
        "recording.start",
        "recording.stop",
        "scene.switch",
        "replay.trigger",
        "score.update",
        "failover.promote",
        "event.mark",
        "camera.control",
        "camera.cue",
    }),
    "camera": frozenset({
        "camera.register",
        "telemetry.report",
    }),
    "coach": frozenset({
        "event.mark",
    }),
    "viewer": frozenset(),
}

# HTTP API scopes per role
HTTP_ROLE_ALLOW = {
    "state_read": frozenset({"admin", "director", "camera", "coach", "viewer"}),
    "events_read": frozenset({"admin", "director", "coach", "viewer"}),
    "clips_read": frozenset({"admin", "director", "coach"}),
    "telemetry_export": frozenset({"admin", "director", "coach"}),
    "invite_create": frozenset({"admin", "director"}),
    "consent_manage": frozenset({"admin", "director"}),
    "audit_read": frozenset({"admin"}),
    "match_delete": frozenset({"admin"}),
    "match_export_public": frozenset({"admin", "director"}),
    "match_export_private": frozenset({"admin", "director", "coach"}),
    "pgm_output_manage": frozenset({"admin", "director"}),
}


@dataclass(frozen=True)
class Principal:
    sub: str
    role: str
    method: str  # "jwt" | "shared_token" | "viewer_token" | "anonymous"
    slot: int | None = None
    exp: int | None = None

    @property
    def canonical_role(self) -> str:
        return ROLE_ALIASES.get(self.role, self.role)

    def can_send_ws(self, msg_type: str) -> bool:
        return msg_type in ROLE_PERMISSIONS.get(self.canonical_role, frozenset())

    def can_http(self, scope: str) -> bool:
        return self.canonical_role in HTTP_ROLE_ALLOW.get(scope, frozenset())


def _b64url_encode(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def _b64url_decode(data: str) -> bytes:
    padding = "=" * (-len(data) % 4)
    return base64.urlsafe_b64decode(data + padding)


def mint_jwt(
    secret: str,
    *,
    sub: str,
    role: str,
    ttl_sec: int = 14400,
    slot: int | None = None,
) -> str:
    """Create a compact HS256 JWT without third-party dependencies."""
    if role not in VALID_ROLES:
        raise ValueError(f"Unsupported role: {role}")
    now = int(time.time())
    header = {"alg": "HS256", "typ": "JWT"}
    payload: dict[str, Any] = {
        "sub": sub,
        "role": ROLE_ALIASES.get(role, role),
        "iat": now,
        "exp": now + max(60, int(ttl_sec)),
    }
    if slot is not None:
        payload["slot"] = int(slot)

    header_b64 = _b64url_encode(json.dumps(header, separators=(",", ":")).encode("utf-8"))
    payload_b64 = _b64url_encode(json.dumps(payload, separators=(",", ":")).encode("utf-8"))
    signing_input = f"{header_b64}.{payload_b64}".encode("ascii")
    sig = hmac.new(secret.encode("utf-8"), signing_input, hashlib.sha256).digest()
    return f"{header_b64}.{payload_b64}.{_b64url_encode(sig)}"


def verify_jwt(secret: str, token: str) -> dict[str, Any] | None:
    """Verify HS256 JWT signature and expiration using constant-time comparison."""
    parts = token.split(".")
    if len(parts) != 3:
        return None
    header_b64, payload_b64, sig_b64 = parts
    try:
        header = json.loads(_b64url_decode(header_b64).decode("utf-8"))
        if not isinstance(header, dict) or header.get("alg") != "HS256":
            return None
        signing_input = f"{header_b64}.{payload_b64}".encode("ascii")
        expected_sig = _b64url_encode(
            hmac.new(secret.encode("utf-8"), signing_input, hashlib.sha256).digest()
        )
        if not hmac.compare_digest(sig_b64, expected_sig):
            return None
        payload = json.loads(_b64url_decode(payload_b64).decode("utf-8"))
        if not isinstance(payload, dict):
            return None
        exp = payload.get("exp")
        if not isinstance(exp, (int, float)) or exp < time.time():
            return None
        role = payload.get("role")
        if role not in VALID_ROLES:
            return None
        return payload
    except Exception:
        return None


def authenticate_token(
    token: str | None,
    *,
    auth_token: str,
    viewer_token: str,
    jwt_secret: str,
    require_auth: bool,
) -> Principal | None:
    """Resolve a bearer/query/envelope token into a Principal, or None if invalid."""
    if not require_auth and not token:
        return Principal(sub="local-dev-anon", role="admin", method="anonymous")
    if not token:
        return None
    tok = token.strip()
    if not tok:
        return None

    # 1. Shared admin token (legacy Stage 0 LAN convenience, constant-time)
    if auth_token and hmac.compare_digest(tok, auth_token):
        return Principal(sub="shared-admin", role="admin", method="shared_token")

    # 2. Dedicated read-only viewer token (for OBS Browser Source /scoreboard)
    if viewer_token and hmac.compare_digest(tok, viewer_token):
        return Principal(sub="scoreboard-viewer", role="viewer", method="viewer_token")

    # 3. Signed HS256 JWT with explicit RBAC role
    claims = verify_jwt(jwt_secret, tok)
    if claims is not None:
        return Principal(
            sub=str(claims.get("sub", "jwt-user")),
            role=str(claims["role"]),
            method="jwt",
            slot=int(claims["slot"]) if isinstance(claims.get("slot"), int) else None,
            exp=int(claims["exp"]),
        )

    return None


def redact_token(token: str | None) -> str:
    """Safe representation for logs/audit records (never leaks raw credentials)."""
    if not token:
        return "<none>"
    digest = hashlib.sha256(token.encode("utf-8")).hexdigest()[:8]
    return f"<redacted:{digest}>"


def sanitize_dict_for_audit(obj: Any) -> Any:
    """Recursively redact sensitive keys before writing to SQLite audit log."""
    if isinstance(obj, dict):
        out: dict[str, Any] = {}
        for k, v in obj.items():
            kl = str(k).lower()
            if kl in ("token", "password", "secret", "authorization", "api_key", "jwt"):
                out[k] = redact_token(str(v)) if v else ""
            else:
                out[k] = sanitize_dict_for_audit(v)
        return out
    if isinstance(obj, list):
        return [sanitize_dict_for_audit(x) for x in obj]
    return obj


class SlidingWindowRateLimiter:
    """Simple per-client sliding-window limiter (events per 1.0 second)."""

    def __init__(self, max_per_sec: int = 60) -> None:
        self.max_per_sec = max(1, int(max_per_sec))
        self._buckets: dict[int, collections.deque[float]] = {}

    def allow(self, client_key: int) -> bool:
        now = time.monotonic()
        dq = self._buckets.setdefault(client_key, collections.deque())
        cutoff = now - 1.0
        while dq and dq[0] < cutoff:
            dq.popleft()
        if len(dq) >= self.max_per_sec:
            return False
        dq.append(now)
        return True

    def drop(self, client_key: int) -> None:
        self._buckets.pop(client_key, None)
