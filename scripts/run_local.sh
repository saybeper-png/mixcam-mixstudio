#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CP_DIR="$ROOT_DIR/services/control-plane"

# Load .env safely if present (no eval)
if [ -f "$ROOT_DIR/.env" ]; then
  while IFS='=' read -r key val; do
    key="$(echo "$key" | xargs)"
    [[ -z "$key" || "$key" == \#* ]] && continue
    val="$(echo "$val" | sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//")"
    if [ -z "${!key+x}" ]; then
      export "$key=$val"
    fi
  done < "$ROOT_DIR/.env"
fi

export MIXCAM_AUTH_TOKEN="${MIXCAM_AUTH_TOKEN:-dev-secret-token}"
export MIXCAM_REQUIRE_AUTH="${MIXCAM_REQUIRE_AUTH:-true}"
export MIXCAM_PORT="${MIXCAM_PORT:-8080}"

SCHEME="http"
WS_SCHEME="ws"
if [ -n "${MIXCAM_TLS_CERTFILE:-}" ] && [ -n "${MIXCAM_TLS_KEYFILE:-}" ]; then
  SCHEME="https"
  WS_SCHEME="wss"
fi

echo "=== MixCam + MixStudio v1.5 / Control v0.1 Local Launcher ==="
echo "Пульт MixStudio:  ${SCHEME}://localhost:${MIXCAM_PORT}/studio"
echo "HTML5-табло:      ${SCHEME}://localhost:${MIXCAM_PORT}/scoreboard?token=<viewer_token>"
echo "Health check:     ${SCHEME}://localhost:${MIXCAM_PORT}/health"
echo "WebSocket API:    ${WS_SCHEME}://localhost:${MIXCAM_PORT}/ws/v1"
if [ "$MIXCAM_AUTH_TOKEN" = "dev-secret-token" ]; then
  echo "[WARN] Используется dev-secret-token — замените его в .env перед реальным матчем!"
fi
echo "============================================================="

cd "$CP_DIR"
export MIXCAM_RELOAD=true
if [ -x ".venv/bin/python" ]; then
  exec .venv/bin/python entrypoint.py
else
  exec python3 entrypoint.py
fi
