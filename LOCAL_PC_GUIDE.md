# MixCam + MixStudio — Руководство по запуску на локальном ПК

Готовый комплект (`Local PC Run Pack`) для быстрого запуска на **Windows 10/11, macOS и Linux** — с Docker Desktop или без него. Печатная A4-версия этого руководства лежит рядом: `MixCam_Local_PC_Setup_Guide.pdf`.

## 1. Рекомендуемые требования к ПК или ноутбуку

| Параметр | Минимум (тест / пилот) | Оптимум (4×1080p60 + запись) | Про (AV1-композитинг + стрим) |
|---|---|---|---|
| **Сценарий** | Control-plane, Web-пульт, табло, 1–2 SRT-теста | 4 камеры 1080p60, MediaMTX, OBS/FFmpeg, локальная запись | Живой 4-камерный AV1/HEVC композитинг, мгновенные повторы |
| **CPU** | 4 ядра (i5 / Ryzen 5 / Apple M1) | 8–12 ядер (Core Ultra 7 / Ryzen 7 / M2–M3 Pro) | 14+ ядер (Core Ultra 9 / Ryzen 9 / M3–M4 Max) |
| **RAM** | 8 ГБ | 16–32 ГБ DDR5 | 32–64 ГБ |
| **GPU** | Встроенная | RTX 4060/5060 (NVENC), Intel Quick Sync или Apple Silicon | RTX 5070 Ti / 4090 (12–16 ГБ VRAM, Dual NVENC + QSV) |
| **Диск** | 10 ГБ свободно (SSD) | NVMe SSD 512 ГБ+ (150–300 ГБ/матч с повторами) | 2× NVMe SSD (система + запись) |
| **Сеть** | Wi-Fi 5/6 или Ethernet | **Gigabit Ethernet** до роутера | Gigabit / 2.5GbE напрямую в Wi-Fi 6/6E роутер |

## 2. Запуск за 3 минуты

Распакуйте архив в папку **без пробелов и кириллицы** (например, `C:\mixcam` или `~/mixcam`). Файл `.env` уже преднастроен для локального теста.

> **Важно (безопасность):** перед реальным матчем, публичным Wi-Fi или открытием доступа извне обязательно замените `MIXCAM_AUTH_TOKEN=dev-secret-token` в файле `.env` на случайную строку (20+ символов) и оставьте `MIXCAM_REQUIRE_AUTH=true`.

| Действие | Windows 10 / 11 | macOS / Linux |
|---|---|---|
| Полный запуск (Docker: MediaMTX + Пульт) | `START_DOCKER.bat` | `./start_docker.sh` |
| Быстрый старт без Docker (только Python) | `START_NO_DOCKER.bat` | `./start_no_docker.sh` |
| Остановка Docker-контейнеров | `STOP_ALL.bat` | `./stop_all.sh` |
| Диагностика ПК, портов и IP | `.\CHECK_PC.ps1` | `./check_pc.sh` |

После запуска откройте:
- Пульт режиссёра: `http://localhost:8080/studio`
- HTML5-табло (для OBS Browser Source 1920×1080): `http://localhost:8080/scoreboard`
- Health-check: `http://localhost:8080/health`
- WebSocket API: `ws://localhost:8080/ws`

В режиме **без Docker** работают пульт, табло и WebSocket; приём видеопотоков SRT/RTMP через **MediaMTX** запускается отдельно или через `START_DOCKER.bat` / `./start_docker.sh`.

## 3. Открытие портов и брандмауэр

| Порт | Протокол | Сервис | Назначение |
|---|---|---|---|
| `8080` | TCP | Control Plane | Пульт `/studio`, табло `/scoreboard`, REST и WebSocket (`/ws`) |
| `8890` | UDP | MediaMTX SRT | Приём видеопотоков со смартфонов MixCam / Larix (`cam1..cam4`) |
| `1935` | TCP | MediaMTX RTMP | Резервный приём / вывод видео |
| `8554` | TCP | MediaMTX RTSP | Забор видеопотоков в OBS / VLC / FFmpeg |
| `8889` | TCP | MediaMTX WebRTC | Превью в браузере (WHIP/WHEP) |
| `8189` | UDP | WebRTC ICE | Медиа-трафик WebRTC |
| `8888` | TCP | MediaMTX HLS | Low-latency HLS / fMP4 |

### Windows PowerShell (от имени администратора)

```powershell
New-NetFirewallRule -DisplayName "MixCam Control Plane (TCP 8080)" -Direction Inbound -Protocol TCP -LocalPort 8080 -Action Allow -Profile Private
New-NetFirewallRule -DisplayName "MixCam SRT Ingest (UDP 8890)"    -Direction Inbound -Protocol UDP -LocalPort 8890 -Action Allow -Profile Private
New-NetFirewallRule -DisplayName "MixCam RTMP (TCP 1935)"          -Direction Inbound -Protocol TCP -LocalPort 1935 -Action Allow -Profile Private
New-NetFirewallRule -DisplayName "MixCam RTSP (TCP 8554)"          -Direction Inbound -Protocol TCP -LocalPort 8554 -Action Allow -Profile Private
New-NetFirewallRule -DisplayName "MixCam WebRTC (TCP 8889)"        -Direction Inbound -Protocol TCP -LocalPort 8889 -Action Allow -Profile Private
New-NetFirewallRule -DisplayName "MixCam WebRTC ICE (UDP 8189)"    -Direction Inbound -Protocol UDP -LocalPort 8189 -Action Allow -Profile Private
```

### Linux (UFW)

```bash
sudo ufw allow 8080/tcp
sudo ufw allow 8890/udp
sudo ufw allow 1935/tcp
sudo ufw allow 8554/tcp
sudo ufw allow 8889/tcp
sudo ufw allow 8189/udp
sudo ufw reload
```

## 4. Подключение телефонов и проверка SRT

1. Узнайте локальный IPv4-адрес ПК с помощью `CHECK_PC.ps1` (Windows) или `./check_pc.sh` (macOS/Linux).
2. Подключите смартфоны к тому же роутеру (5 ГГц Wi-Fi 6), ПК — по кабелю Gigabit Ethernet.
3. В **Larix Broadcaster** или **MixCam** задайте адрес потока (режим SRT **Caller**, Latency **120–200 мс**, H.264/HEVC, 1080p 30/60 fps, 4–6 Мбит/с):
   - `srt://IP_ПК:8890?streamid=publish:cam1`
   - `srt://IP_ПК:8890?streamid=publish:cam2`
   - `srt://IP_ПК:8890?streamid=publish:cam3`
   - `srt://IP_ПК:8890?streamid=publish:cam4`
4. Быстрая проверка SRT без смартфона (FFmpeg):

```bash
ffmpeg -re -f lavfi -i testsrc2=size=1280x720:rate=30 -f lavfi -i sine=frequency=440 \
  -c:v libx264 -preset veryfast -tune zerolatency -b:v 2500k -g 60 \
  -c:a aac -b:a 128k -f mpegts "srt://127.0.0.1:8890?streamid=publish:cam1"

# Просмотр потока:
ffplay "rtsp://127.0.0.1:8554/cam1"
```

## 5. Диагностика частых проблем

- **Порт 8080 занят:** остановите старые контейнеры (`STOP_ALL.bat` / `./stop_all.sh`) или поменяйте `MIXCAM_PORT=8090` в `.env`.
- **Docker Desktop / WSL2 не запущен:** запустите Docker Desktop вручную; в Windows PowerShell проверьте `wsl --status` и при необходимости `wsl --update`.
- **Firewall блокирует UDP 8890:** переведите сетевой профиль Windows в **Private** и примените правила из раздела 3.
- **Задержка и фризы в Wi-Fi:** подключите ПК кабелем Ethernet, переведите смартфоны на 5 ГГц, увеличьте SRT Latency до 200–300 мс и снизьте битрейт до 4 Мбит/с.
- **Ошибка WebSocket `4001`:** проверьте, что `MIXCAM_AUTH_TOKEN` в `.env` совпадает с токеном клиента.
- **`Permission denied` при запуске `.sh`:** выполните один раз `chmod +x *.sh scripts/*.sh`.

## 6. Структура комплекта

- `START_DOCKER.bat`, `START_NO_DOCKER.bat`, `STOP_ALL.bat`, `CHECK_PC.ps1` — лаунчеры и диагностика для Windows.
- `start_docker.sh`, `start_no_docker.sh`, `stop_all.sh`, `check_pc.sh` — лаунчеры и диагностика для macOS/Linux.
- `MixCam_Local_PC_Setup_Guide.pdf` — печатное 3-страничное руководство A4.
- `.env` — преднастроенная конфигурация для локального теста.
- `docker-compose.yml`, `services/mediamtx/`, `services/control-plane/` — стек MediaMTX + FastAPI WebSocket.
- `packages/protocol-ws/`, `packages/html5-overlays/`, `apps/mixstudio-web/` — схема протокола, табло и веб-пульт.
- `scripts/`, `docs/`, `mobile-starters/` — тестовые скрипты, документация и стартовые модули iOS/Android.
