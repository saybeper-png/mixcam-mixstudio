> **Быстрый запуск на локальном ПК (Windows / macOS / Linux):** откройте `LOCAL_PC_GUIDE.md` или печатный PDF `MixCam_Local_PC_Setup_Guide.pdf` и запустите `START_DOCKER.bat` / `./start_docker.sh` (или `START_NO_DOCKER.bat` / `./start_no_docker.sh`).

# MixCam + MixStudio

![CI](https://img.shields.io/badge/CI-GitHub%20Actions-0ea5e9)
![Protocol](https://img.shields.io/badge/Protocol-MixCam%20Control%20v0.1-10b981)
![Version](https://img.shields.io/badge/Spec-v1.5-2563eb)
![License](https://img.shields.io/badge/License-MIT-0f172a)

Открытый **self-hosted** монорепозиторий мобильной мультикамеры **MixCam + MixStudio v1.5** для любительского и юношеского спорта (iOS + Android + Web) без подписок.

## Структура репозитория

```text
mixcam-mixstudio/
├── .github/workflows/ci.yml              # CI: pytest, WS smoke, schema + neg fixtures, codegen, licenses, JS, XML/Plist, thermal
├── .env.example                          # Шаблон переменных окружения (prod-guardrails, TLS, RBAC, consent gate)
├── .gitignore                            # Игнорирует секреты, сертификаты, SQLite, записи (НЕ *.ts TypeScript!)
├── LICENSE                               # MIT License
├── THIRD_PARTY_NOTICES.md                # Границы лицензий (MIT / MPL-2.0 / LGPL-2.1+ / NDI)
├── CONTRIBUTING.md                       # Правила контрибуции
├── docker-compose.yml                    # MediaMTX (pinned 1.23.0, API loopback-only) + Control Plane
├── apps/
│   └── mixstudio-web/index.html          # Пульт MixStudio (4 вкладки: Свитчер/WHEP, Мастер 10с/QR, OCR, Боковая линия/Согласия)
├── mobile-starters/
│   ├── mixcam-ios/                       # Стартер iOS 17+ (SwiftUI, Swift 6 concurrency-safe, WSS, OLED dimming)
│   └── mixcam-android/                   # Стартер Android API 30+ (Kotlin, FGS camera|mic permissions, WSS, backoff)
├── services/
│   ├── control-plane/                    # FastAPI + SQLite WAL + HS256 JWT + RBAC + JSON Schema + Auto-Failover
│   │   └── tests/test_control_plane.py   # Комплексный pytest (security, RBAC, OCR, consents, failover, persistence)
│   └── mediamtx/mediamtx.yml             # SRT (auth publisher), RTSP, RTMP, WebRTC/WHEP, HLS/fMP4
├── packages/
│   ├── protocol-ws/                      # Draft 2020-12 Schema (13 типов) + examples + invalid_examples + generator
│   │   ├── generated/                    # Автогенерируемые типы: protocol.ts, Protocol.swift, Protocol.kt
│   │   └── scripts/generate_types.py     # Генератор типов без внешних зависимостей (--check для CI)
│   └── html5-overlays/scoreboard.html    # Прозрачное табло 1920×1080 (viewer token, локальные часы, без XSS)
├── scripts/
│   ├── run_local.sh                      # Запуск Control Plane (v1.5 / Control v0.1, .env, TLS)
│   ├── test_ws_roundtrip.py              # Строгий smoke-тест /health, auth, /ws/v1 и replay.ready
│   ├── load_test_ws.py                   # Нагрузочный тест 500 команд (SLO <60 мс p95)
│   ├── thermal_test_analyzer.py          # Анализатор CSV 90-мин термотеста Tier 1/2
│   ├── check_licenses.py                 # Проверка лицензионной гигиены (без GPL/AGPL)
│   └── generate_local_ca.py              # Генератор локального LAN CA и TLS-сертификата с IP SAN
└── docs/
    ├── architecture/                     # ADR-001..ADR-005 (Single Source of Truth для всех 4 PDF)
    ├── legal/CONSENT_AMENDMENTS.md       # Юридический чек-лист (п. 10, TTL, 152-ФЗ/GDPR/COPPA)
    ├── FIRST_RUN.md                      # Пошаговый запуск и CI-проверки
    ├── README.md                         # Навигация по документации и PDF
    └── tests/                            # Методика и sample CSV термотеста Tier 1/2
```

## Быстрый старт

```bash
# 1. Локально на Python
cp .env.example .env
pip install -r services/control-plane/requirements.txt
./scripts/run_local.sh

# 2. Или через Docker Compose (включая MediaMTX)
docker compose up --build
```

Адреса после запуска:
- Пульт **MixStudio**: `http://localhost:8080/studio` (токен из `.env`, без хардкода в коде)
- Живое **HTML5-табло** (OBS): `http://localhost:8080/scoreboard?token=<MIXCAM_VIEWER_TOKEN>`
- Проверка **Health**: `http://localhost:8080/health`
- **WebSocket API**: `ws://localhost:8080/ws/v1` (алиас `/ws`; с TLS — `wss://<LAN-IP>:8443/ws/v1`)

## Архитектура и документация

Единый источник истины по всем решениям (устраняет расхождения между PDF): [`docs/architecture/ADR-001-baseline-decisions.md`](docs/architecture/ADR-001-baseline-decisions.md). Полный список документов — в [`docs/README.md`](docs/README.md).
