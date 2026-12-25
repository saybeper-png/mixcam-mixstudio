#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

echo "========================================================"
echo "  MixCam + MixStudio v1.5 — Запуск через Docker Compose"
echo "========================================================"

if ! command -v docker >/dev/null 2>&1; then
  echo "[ОШИБКА] Docker не найден. Установите Docker Desktop / Engine или запустите ./start_no_docker.sh"
  exit 1
fi

if ! docker info >/dev/null 2>&1; then
  echo "[ОШИБКА] Docker Engine не запущен. Откройте Docker Desktop (или sudo systemctl start docker)."
  exit 1
fi

PORT=8080
AUTH_TOK=""
TLS_CERT=""
if [ -f ".env" ]; then
  while IFS='=' read -r key val; do
    key="$(echo "$key" | xargs)"
    [[ -z "$key" || "$key" == \#* ]] && continue
    val="$(echo "$val" | sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//")"
    case "$key" in
      MIXCAM_PORT) [ -n "$val" ] && PORT="$val" ;;
      MIXCAM_AUTH_TOKEN) AUTH_TOK="$val" ;;
      MIXCAM_TLS_CERTFILE) TLS_CERT="$val" ;;
    esac
  done < ".env"
fi

SCHEME="http"
WS_SCHEME="ws"
if [ -n "$TLS_CERT" ]; then
  SCHEME="https"
  WS_SCHEME="wss"
fi

if [ "$AUTH_TOK" = "dev-secret-token" ]; then
  echo "[ВНИМАНИЕ] В .env используется dev-secret-token. Замените его перед матчем!"
fi

echo "[1/3] Сборка и запуск контейнеров (MediaMTX + Control Plane)..."
docker compose up -d --build

echo "[2/3] Определение локального IP-адреса ПК..."
LAN_IP="127.0.0.1"
if command -v ipconfig >/dev/null 2>&1; then
  LAN_IP="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo 127.0.0.1)"
elif command -v hostname >/dev/null 2>&1; then
  LAN_IP="$(hostname -I 2>/dev/null | awk '{print $1}' || echo 127.0.0.1)"
fi
[ -z "$LAN_IP" ] && LAN_IP="127.0.0.1"

echo ""
echo "[3/3] Готово! Локальные адреса:"
echo "  Пульт MixStudio:  ${SCHEME}://localhost:${PORT}/studio"
echo "  HTML5-табло:      ${SCHEME}://localhost:${PORT}/scoreboard?token=<viewer_token>"
echo "  Health-check:     ${SCHEME}://localhost:${PORT}/health"
echo "  WebSocket API:    ${WS_SCHEME}://${LAN_IP}:${PORT}/ws/v1"
echo "  SRT для камер:    srt://${LAN_IP}:8890?streamid=publish:cam1:publisher:dev-publish-pass"
echo ""
echo "Для остановки выполните: ./stop_all.sh"

URL="${SCHEME}://localhost:${PORT}/studio"
if command -v open >/dev/null 2>&1; then
  open "$URL" >/dev/null 2>&1 || true
elif command -v xdg-open >/dev/null 2>&1; then
  xdg-open "$URL" >/dev/null 2>&1 || true
fi
