# ADR-002: Локальный TLS (wss://) и безопасность LAN

**Статус:** Принято · **Дата:** 2026-12-23

## Контекст
ТЗ v1.5 требует TLS 1.3 и токены на этапе MVP, а Stage 0 фиксирует адрес `wss://<lan-ip>:8443/ws/v1` с локальным CA-сертификатом, распространяемым при онбординге. В изолированной оффлайн-сети зала публичный Let's Encrypt недоступен.

## Решение
1. **Локальный CA зала (`scripts/generate_local_ca.py`)**: генерирует корневой сертификат клуба (`certs/mixcam-ca.crt`) и серверный сертификат (`certs/server.crt`, `certs/server.key`) с Subject Alternative Name (SAN) под статический IP сервера (например, `192.168.50.10`).
2. **Запуск с TLS**: при установке `MIXCAM_TLS_CERTFILE=/certs/server.crt`, `MIXCAM_TLS_KEYFILE=/certs/server.key` и `MIXCAM_PORT=8443` сервер `entrypoint.py` поднимает HTTPS/WSS.
3. **Разделение токенов**:
   - В `MIXCAM_ENV=prod` сервер **отказывается стартовать** с `dev-secret-token` или `MIXCAM_REQUIRE_AUTH=false`.
   - Для OBS Browser Source (`/scoreboard`) используется отдельный read-only `MIXCAM_VIEWER_TOKEN` или короткоживущий JWT с ролью `viewer` (генерируется через `POST /api/auth/invite`).
   - В WebSocket соединение регистрируется в пуле рассылок **только после** успешной проверки токена; неавторизованный сокет не получает ни снимка состояния, ни бродкастов.
4. **MediaMTX**:
   - Порт API `:9997` проброшен **строго на `127.0.0.1:9997`**.
   - Публикация потоков (`cam1..cam9`, `pgm`) защищена внутренним пользователем `publisher` в `services/mediamtx/mediamtx.yml` (в продакшене пароли заменяются на `sha256:` хеши).
   - `hlsAllowOrigin` и `webrtcAllowOrigin` ограничены адресом пульта вместо `*` (при открытии с планшета впишите `http://192.168.50.10:8080` или `https://192.168.50.10:8443`).
