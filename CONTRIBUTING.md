# Вклад в проект MixCam + MixStudio

Спасибо за интерес к открытому ядру **MixCam + MixStudio**.

## Рабочий процесс
1. Создавайте ветку от `main` в формате `feat/<area>-<short-name>` или `fix/<area>-<short-name>`.
2. Если меняете протокол `MixCam Control v0.1`:
   - обновите `packages/protocol-ws/mixcam-control-v0.1.schema.json`;
   - обновите позитивные и негативные фикстуры (`examples.json`, `invalid_examples.json`);
   - перегенерируйте типы: `python packages/protocol-ws/scripts/generate_types.py`.
3. Перед отправкой Pull Request убедитесь, что все проверки из `docs/FIRST_RUN.md` (раздел «Локальный запуск CI-проверок») проходят без ошибок.
4. Не коммитьте `.env`, реальные токены, TLS-ключи (`certs/`), БД (`data/*.sqlite`), видеозаписи и сборки Xcode / Android Studio.

## Проверка изменений
GitHub Actions (`.github/workflows/ci.yml`) автоматически проверяет:
- синтаксис Python (`py_compile`), полный `pytest`-пакет и строгий smoke-тест (`scripts/test_ws_roundtrip.py`);
- валидность YAML и инварианты безопасности `docker-compose.yml` (закреплённый образ MediaMTX, API `:9997` на `127.0.0.1`, параметризация `MIXCAM_PORT`);
- полноту JSON Schema Draft 2020-12 (все 13 типов, позитивные и негативные фикстуры) и актуальность сгенерированных TS/Swift/Kotlin типов;
- лицензионную гигиену (`scripts/check_licenses.py`);
- синтаксис всех `<script>` блоков в `index.html` и `scoreboard.html` (`node --check`);
- корректность XML/plist в `mobile-starters/mixcam-ios/` и `mobile-starters/mixcam-android/` (включая `FOREGROUND_SERVICE_MICROPHONE` и `usesCleartextTraffic="false"`);
- работу анализатора термотеста (`scripts/thermal_test_analyzer.py`).
