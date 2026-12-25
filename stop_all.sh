#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

if ! command -v docker >/dev/null 2>&1; then
  echo "Docker не найден. Если сервер запущен без Docker, нажмите Ctrl+C в его терминале."
  exit 0
fi

echo "Остановка контейнеров MixCam + MixStudio..."
docker compose down
echo "Готово. Все контейнеры остановлены."
