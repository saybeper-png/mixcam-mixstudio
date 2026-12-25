#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CP_DIR="$ROOT_DIR/services/control-plane"
VENV_DIR="$CP_DIR/.venv"

# Safe .env loader (no eval)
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

export MIXCAM_PORT="${MIXCAM_PORT:-8080}"
SCHEME="http"
WS_SCHEME="ws"
if [ -n "${MIXCAM_TLS_CERTFILE:-}" ] && [ -n "${MIXCAM_TLS_KEYFILE:-}" ]; then
  SCHEME="https"
  WS_SCHEME="wss"
fi

echo "========================================================"
echo "  MixCam + MixStudio v1.5 — Запуск без Docker (Python)"
echo "========================================================"

if ! command -v python3 >/dev/null 2>&1; then
  echo "[ОШИБКА] python3 не найден. Установите Python 3.11+."
  exit 1
fi

if [ ! -x "$VENV_DIR/bin/python" ]; then
  echo "[1/3] Создание виртуального окружения .venv..."
  python3 -m venv "$VENV_DIR"
fi

echo "[2/3] Проверка и установка зависимостей..."
"$VENV_DIR/bin/python" -m pip install --quiet -r "$CP_DIR/requirements.txt"

echo ""
echo "[3/3] Запуск Control Plane на порту ${MIXCAM_PORT}..."
echo "  Пульт MixStudio:  ${SCHEME}://localhost:${MIXCAM_PORT}/studio"
echo "  HTML5-табло:      ${SCHEME}://localhost:${MIXCAM_PORT}/scoreboard?token=<viewer_token>"
echo "  WebSocket API:    ${WS_SCHEME}://localhost:${MIXCAM_PORT}/ws/v1"
echo "  Примечание:       Токен читается из .env (в консоль не печатается)."
echo "  Примечание:       Медиа-сервер MediaMTX (SRT) в этом режиме запускается отдельно."
echo ""

URL="${SCHEME}://localhost:${MIXCAM_PORT}/studio"
if command -v open >/dev/null 2>&1; then
  (sleep 2 && open "$URL" >/dev/null 2>&1 || true) &
elif command -v xdg-open >/dev/null 2>&1; then
  (sleep 2 && xdg-open "$URL" >/dev/null 2>&1 || true) &
fi

cd "$CP_DIR"
exec "$VENV_DIR/bin/python" entrypoint.py
