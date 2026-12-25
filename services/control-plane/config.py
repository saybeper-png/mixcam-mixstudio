"""Environment-driven configuration for MixCam Control Plane (stdlib only)."""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
REPO_ROOT = BASE_DIR.parent.parent
INSECURE_DEV_TOKENS = {"dev-secret-token", "changeme", "secret", "test", "password", "123456"}


def _load_dotenv_file(path: Path) -> None:
    """Safely parse KEY=VALUE lines from .env without overriding existing env vars."""
    if not path.is_file():
        return
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        val = val.strip()
        if not key:
            continue
        if (val.startswith('"') and val.endswith('"')) or (val.startswith("'") and val.endswith("'")):
            val = val[1:-1]
        elif " #" in val:
            val = val.split(" #", 1)[0].rstrip()
        os.environ.setdefault(key, val)


def _env_bool(name: str, default: bool) -> bool:
    raw = os.getenv(name)
    if raw is None:
        return default
    return raw.strip().lower() in ("1", "true", "yes", "on")


def _env_int(name: str, default: int) -> int:
    raw = os.getenv(name)
    if raw is None or not raw.strip():
        return default
    return int(raw.strip())


def _env_float(name: str, default: float) -> float:
    raw = os.getenv(name)
    if raw is None or not raw.strip():
        return default
    return float(raw.strip())


def _find_first_dir(candidates: list[Path]) -> Path | None:
    for c in candidates:
        if c.is_dir():
            return c
    return None


@dataclass(frozen=True)
class Settings:
    env: str
    port: int
    auth_token: str
    viewer_token: str
    jwt_secret: str
    require_auth: bool
    db_path: Path
    failover_timeout_sec: float
    failover_check_interval_sec: float
    auto_failover_enabled: bool
    rate_limit_per_sec: int
    auth_handshake_timeout_sec: float
    ocr_auto_threshold: float
    thermal_warn_temp_c: float
    thermal_warn_bat_pct: float
    require_consent_for_public: bool
    mediamtx_api_url: str
    mediamtx_api_user: str
    mediamtx_api_pass: str
    mediamtx_whep_base: str
    clips_dir: Path
    replay_external_worker: bool
    allowed_origins: tuple[str, ...]
    tls_certfile: str | None
    tls_keyfile: str | None
    studio_dir: Path | None
    overlay_dir: Path | None
    schema_path: Path | None
    ws_ping_interval_sec: float = 15.0

    @property
    def is_prod(self) -> bool:
        return self.env in ("prod", "production")

    @property
    def is_dev_token(self) -> bool:
        return self.auth_token in INSECURE_DEV_TOKENS


def load_settings(dotenv_path: Path | None = None) -> Settings:
    _load_dotenv_file(dotenv_path or (REPO_ROOT / ".env"))

    env = os.getenv("MIXCAM_ENV", "dev").strip().lower()
    auth_token = os.getenv("MIXCAM_AUTH_TOKEN", "dev-secret-token").strip()
    viewer_token = os.getenv("MIXCAM_VIEWER_TOKEN", "").strip()
    jwt_secret = os.getenv("MIXCAM_JWT_SECRET", "").strip() or auth_token
    require_auth = _env_bool("MIXCAM_REQUIRE_AUTH", True)

    default_db = (Path("/app/data/mixcam.sqlite") if Path("/app/data").is_dir() else REPO_ROOT / "data" / "mixcam.sqlite")
    db_path = Path(os.getenv("MIXCAM_DB_PATH", str(default_db)))
    default_clips = (Path("/app/data/exports") if Path("/app/data").is_dir() else REPO_ROOT / "data" / "exports")
    clips_dir = Path(os.getenv("MIXCAM_EXPORTS_DIR", str(default_clips)))

    origins_raw = os.getenv("MIXCAM_ALLOWED_ORIGINS", "")
    allowed_origins = tuple(o.strip() for o in origins_raw.split(",") if o.strip())

    overlay_dir = _find_first_dir([
        Path("/app/overlays"),
        REPO_ROOT / "packages" / "html5-overlays",
    ])
    studio_dir = _find_first_dir([
        Path("/app/studio"),
        REPO_ROOT / "apps" / "mixstudio-web",
    ])
    schema_candidates = [
        Path("/app/protocol/mixcam-control-v0.1.schema.json"),
        REPO_ROOT / "packages" / "protocol-ws" / "mixcam-control-v0.1.schema.json",
    ]
    schema_path = next((p for p in schema_candidates if p.is_file()), None)

    settings = Settings(
        env=env,
        port=_env_int("MIXCAM_PORT", 8080),
        auth_token=auth_token,
        viewer_token=viewer_token,
        jwt_secret=jwt_secret,
        require_auth=require_auth,
        db_path=db_path,
        failover_timeout_sec=_env_float("MIXCAM_FAILOVER_TIMEOUT_SEC", 3.0),
        failover_check_interval_sec=_env_float("MIXCAM_FAILOVER_CHECK_INTERVAL_SEC", 0.5),
        auto_failover_enabled=_env_bool("MIXCAM_AUTO_FAILOVER", True),
        rate_limit_per_sec=_env_int("MIXCAM_RATE_LIMIT_PER_SEC", 60),
        auth_handshake_timeout_sec=_env_float("MIXCAM_AUTH_HANDSHAKE_TIMEOUT_SEC", 5.0),
        ocr_auto_threshold=_env_float("MIXCAM_OCR_AUTO_THRESHOLD", 0.90),
        thermal_warn_temp_c=_env_float("MIXCAM_THERMAL_WARN_TEMP_C", 42.0),
        thermal_warn_bat_pct=_env_float("MIXCAM_THERMAL_WARN_BAT_PCT", 10.0),
        require_consent_for_public=_env_bool("MIXCAM_REQUIRE_CONSENT_FOR_PUBLIC", True),
        mediamtx_api_url=os.getenv("MIXCAM_MEDIAMTX_API_URL", "http://127.0.0.1:9997").rstrip("/"),
        mediamtx_api_user=os.getenv("MIXCAM_MEDIAMTX_API_USER", "").strip(),
        mediamtx_api_pass=os.getenv("MIXCAM_MEDIAMTX_API_PASS", "").strip(),
        mediamtx_whep_base=os.getenv("MIXCAM_MEDIAMTX_WHEP_BASE", "").rstrip("/"),
        clips_dir=clips_dir,
        replay_external_worker=_env_bool("MIXCAM_REPLAY_EXTERNAL_WORKER", False),
        allowed_origins=allowed_origins,
        tls_certfile=os.getenv("MIXCAM_TLS_CERTFILE") or None,
        tls_keyfile=os.getenv("MIXCAM_TLS_KEYFILE") or None,
        studio_dir=studio_dir,
        overlay_dir=overlay_dir,
        schema_path=schema_path,
    )

    if settings.is_prod:
        problems: list[str] = []
        if not settings.require_auth:
            problems.append("MIXCAM_REQUIRE_AUTH must be true in production")
        if settings.is_dev_token or len(settings.auth_token) < 20:
            problems.append("MIXCAM_AUTH_TOKEN must be a strong secret (>=20 chars) in production")
        if settings.jwt_secret in INSECURE_DEV_TOKENS or len(settings.jwt_secret) < 20:
            problems.append("MIXCAM_JWT_SECRET must be a strong secret (>=20 chars) in production")
        if settings.viewer_token and settings.viewer_token in INSECURE_DEV_TOKENS:
            problems.append("MIXCAM_VIEWER_TOKEN must not be a dev placeholder in production")
        if problems:
            raise RuntimeError("Insecure production configuration: " + "; ".join(problems))

    return settings
