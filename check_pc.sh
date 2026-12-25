#!/usr/bin/env bash
set -u

echo "====================================================="
echo "  MixCam + MixStudio v1.5 — Диагностика локального ПК"
echo "====================================================="
echo ""

PORT=8080
if [ -f ".env" ]; then
  env_port="$(grep -E '^MIXCAM_PORT=' .env | head -n1 | cut -d'=' -f2- | tr -d '[:space:]"' || true)"
  [ -n "$env_port" ] && PORT="$env_port"
fi

if command -v python3 >/dev/null 2>&1; then
  echo "[OK] Python: $(python3 --version 2>&1)"
else
  echo "[WARN] python3 не найден (нужен для запуска без Docker)"
fi

if command -v docker >/dev/null 2>&1; then
  if docker info >/dev/null 2>&1; then
    echo "[OK] Docker запущен: $(docker --version 2>&1)"
  else
    echo "[WARN] Docker установлен, но Engine не запущен"
  fi
else
  echo "[WARN] Docker не установлен"
fi

free_str="$(df -h . 2>/dev/null | awk 'NR==2 {print $4}')"
echo "[INFO] Свободно на диске (текущий раздел): ${free_str:-н/д}"

echo ""
echo "Проверка портов:"
if command -v python3 >/dev/null 2>&1; then
  python3 - "$PORT" << 'PYEOF'
import socket, sys
cp_port = int(sys.argv[1])
checks = [
    (cp_port, "TCP", "MixStudio / Scoreboard / WS"),
    (8890, "UDP", "MediaMTX SRT ingest"),
    (1935, "TCP", "MediaMTX RTMP"),
    (8554, "TCP", "MediaMTX RTSP"),
    (8889, "TCP", "MediaMTX WebRTC / WHEP"),
    (8189, "UDP", "WebRTC ICE UDP"),
    (9997, "TCP", "MediaMTX API (loopback)"),
]
for port, proto, label in checks:
    sock_type = socket.SOCK_STREAM if proto == "TCP" else socket.SOCK_DGRAM
    s = socket.socket(socket.AF_INET, sock_type)
    try:
        s.bind(("0.0.0.0", port))
        print(f"  [СВОБОДЕН] {port}/{proto} — {label}")
    except OSError:
        print(f"  [ЗАНЯТ]    {port}/{proto} — {label}")
    finally:
        s.close()
PYEOF
fi

echo ""
echo "Локальные IPv4-адреса ПК (для смартфонов):"
if command -v ipconfig >/dev/null 2>&1; then
  for iface in en0 en1; do
    ip_val="$(ipconfig getifaddr "$iface" 2>/dev/null || true)"
    if [ -n "$ip_val" ]; then
      echo "  - $ip_val ($iface)"
      echo "      SRT cam1: srt://${ip_val}:8890?streamid=publish:cam1:publisher:dev-publish-pass"
    fi
  done
elif command -v hostname >/dev/null 2>&1; then
  for ip_val in $(hostname -I 2>/dev/null || true); do
    case "$ip_val" in
      *:*) ;;
      *)
        echo "  - $ip_val"
        echo "      SRT cam1: srt://${ip_val}:8890?streamid=publish:cam1:publisher:dev-publish-pass"
        ;;
    esac
  done
fi

echo ""
echo "Диагностика завершена."
