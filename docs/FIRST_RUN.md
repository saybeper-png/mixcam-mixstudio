# Первый запуск MixCam + MixStudio (`FIRST_RUN.md`)

## 1. Локальный запуск Control Plane (без Docker)

```bash
python3 -m venv services/control-plane/.venv
source services/control-plane/.venv/bin/activate   # Windows: services\control-plane\.venv\Scripts\activate
pip install -r services/control-plane/requirements.txt
cp .env.example .env
./scripts/run_local.sh
```

По умолчанию (dev) сервер поднимется на `http://localhost:8080` (WS: `ws://localhost:8080/ws/v1`). Для включения `wss://` в LAN:

```bash
python3 scripts/generate_local_ca.py --ip 192.168.50.10
# Затем укажите в .env:
# MIXCAM_PORT=8443
# MIXCAM_TLS_CERTFILE=certs/server.crt
# MIXCAM_TLS_KEYFILE=certs/server.key
```

## 2. Запуск через Docker Compose (включая MediaMTX SRT/WebRTC/HLS)

```bash
cp .env.example .env
docker compose up --build
```

Порты MediaMTX:
- `8890/udp` — SRT Ingest (`srt://<LAN-IP>:8890?streamid=publish:cam1:publisher:dev-publish-pass`)
- `8554/tcp` — RTSP
- `1935/tcp` — RTMP
- `8888/tcp` — HLS (fMP4)
- `8889/tcp` — WebRTC (WHIP/WHEP)
- `8189/udp` — WebRTC ICE
- `127.0.0.1:9997` — MediaMTX Control API (только loopback)

## 3. Открытие MixStudio и живого HTML5-табло

1. **Пульт режиссёра MixStudio:** `http://localhost:8080/studio` — введите `MIXCAM_AUTH_TOKEN` из `.env` (секреты не вшиты в HTML/JS) или передайте `?token=...`.
2. **HTML5-табло (OBS Browser Source 1920×1080):** `http://localhost:8080/scoreboard?token=<MIXCAM_VIEWER_TOKEN>` (для оффлайн-демо добавьте `?demo=1`, для скрытия плашки статуса — `?clean=1`).

Проверка из терминала:
```bash
python3 services/control-plane/send_test_event.py --token dev-secret-token score --home 3 --away 2 --period 2 --clock 12:44
python3 services/control-plane/send_test_event.py --token dev-secret-token mark --match-id futsal_pilot_01 --tag FOUL --slot 2 --clock 13:05
python3 services/control-plane/send_test_event.py --token dev-secret-token replay --slot 2 --window 12 --tag GOAL
```

## 4. Подключение мобильных стартеров iOS и Android

- **iOS (Xcode 15+, iOS 17+):** см. `mobile-starters/mixcam-ios/README.md`.
- **Android (Android Studio, API 30+, targetSdk 35):** см. `mobile-starters/mixcam-android/README.md`.

## 5. Локальный запуск CI-проверок

```bash
python3 packages/protocol-ws/scripts/generate_types.py --check
python3 scripts/check_licenses.py
python3 scripts/test_ws_roundtrip.py
python3 scripts/load_test_ws.py
python3 scripts/thermal_test_analyzer.py docs/tests/thermal-tier/sample_tier1.csv --assert-tier tier1
pytest -v services/control-plane/tests
```
