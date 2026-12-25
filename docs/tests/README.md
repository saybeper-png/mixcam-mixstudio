# Тестирование и Stage Gate 0 → 1 (`docs/tests`)

## 1. Проверка WS-контракта (`MixCam Control v0.1`)
- JSON Schema (13 типов, Draft 2020-12): `packages/protocol-ws/mixcam-control-v0.1.schema.json`
- Позитивные фикстуры: `packages/protocol-ws/examples.json`
- Негативные фикстуры: `packages/protocol-ws/invalid_examples.json`
- Генератор типов TS / Swift / Kotlin: `packages/protocol-ws/scripts/generate_types.py --check`

## 2. Автоматические тесты Control Plane и SLO
- Полный набор `pytest`: `services/control-plane/tests/test_control_plane.py` (авторизация, утечка снимка, RBAC, OCR gate, consent gate, GDPR delete, SQLite recovery, auto-failover, идемпотентность, rate-limit, prod guardrails).
- Строгий smoke-тест: `python3 scripts/test_ws_roundtrip.py`
- Нагрузочный тест (`<60 мс p95`, 500 команд): `python3 scripts/load_test_ws.py`

## 3. 90-минутный термотест устройств Tier 1 / Tier 2
Профиль: `1920×1080`, `60 fps CFR`, `10 Мбит/с HEVC`, параллельно SRT + локальный `fMP4`, режим **OLED Tally Lock-Mode**.
- **Tier 1:** FPS drop `<0,2%`, `T° ≤42 °C`, разряд `≤35%` (без PD), дрейф чирпа `≤±1 кадр`, `fMP4` читаем на 100%.
- **Tier 2:** FPS drop `<1,0%`, `T° ≤45 °C`, разряд `≤55%`, дрейф `≤±2 кадра`.
- Экспорт CSV с сервера: `GET /api/telemetry/export.csv?match_id=<id>&slot=<1..9>`
- Проверка анализатором:
  ```bash
  python3 scripts/thermal_test_analyzer.py docs/tests/thermal-tier/sample_tier1.csv --assert-tier tier1
  ```
