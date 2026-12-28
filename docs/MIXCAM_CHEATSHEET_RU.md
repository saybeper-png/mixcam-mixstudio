# MixCam + MixStudio v1.5 — Шпаргалка команд и ссылок

## 1. Запуск всего стека на ПК (Windows PowerShell)
```powershell
cd D:\1Proekts\mixcam_mixstudio_local_pc_pack\mixcam-mixstudio-local-pc

# Запустить всё (MediaMTX + Control Plane + Replay Worker + LiveKit Intercom)
docker compose --profile replay --profile intercom up -d

# Пересобрать Control Plane после обновлений backend
docker compose up -d --build control-plane

# Проверить здоровье сервера
Invoke-RestMethod http://127.0.0.1:8080/health
```

- **Пульт режиссёра (ПК):** `http://127.0.0.1:8080/studio`
- **HTML5 Табло:** `http://127.0.0.1:8080/scoreboard`
- **LiveKit (интерком):** `ws://127.0.0.1:7880`

---

## 2. Настройки подключения на iPhone / Android (`MixCam → Настройки`)
- **IP ПК / пульта:** `192.168.0.205` *(узнать актуальный IP: `ipconfig` в PowerShell)*
- **Порт:** `8080`
- **Использовать TLS (`wss://`):** **ВЫКЛ** *(для локального HTTP/WS)*
- **Токен:** `dev-secret-token`
- **SRT Порт:** `8890`
- **SRT Пароль:** `dev-publish-pass`

---

## 3. Где брать свежие `.ipa` и `.apk`
- **GitHub Actions (все сборки):** https://github.com/saybeper-png/mixcam-mixstudio/actions
- **Постоянная ссылка на свежий `MixCam-unsigned.ipa` (для Sideloadly):**  
  `https://github.com/saybeper-png/mixcam-mixstudio/releases/download/latest-ios/MixCam-unsigned.ipa`
- **Постоянная ссылка для `SideStore` / `AltStore`:**  
  `https://github.com/saybeper-png/mixcam-mixstudio/releases/download/latest-ios/altstore-source.json`

---

## 4. Где лежат записанные видео на iPhone
- В приложении: плашка **`✓ Сохранено: XX МБ · Открыть →`** или **`Настройки → 📁 Открыть записи`** (плеер, **`В Фото`**, **`Поделиться`**, **`Удалить`**).
- В системе: **`Файлы` → `На iPhone` → `MixCam` → `recordings`**.

---

## 5. Жесты в `MixCam iOS`
- **Свайп вверх** — плавно открыть **нативный мобильный «Пульт»**
- **Свайп вниз** — закрыть «Пульт» (или скрыть интерфейс / **Чистый экран**)
- **Тап по экрану** — фокус + экспозиция (или вернуть интерфейс)
- **Двойной тап** — сбросить зум на **`1×`**
- **Щипок двумя пальцами** — плавный зум (`1×–5×`)

---

## 6. Сборка Web / тесты / чат-мост
```powershell
cd D:\1Proekts\mixcam_mixstudio_local_pc_pack\mixcam-mixstudio-local-pc

# Собрать MixStudio Web
pnpm --filter @mixcam/mixstudio-web build

# Прогнать backend-тесты
.\services\control-plane\.venv\Scripts\pytest -q services/replay-worker/tests services/control-plane/tests

# Отправить комментарий зрителя в очередь эфира (YouTube/VK/Telegram мост)
python scripts/chat_bridge_cli.py --platform youtube --author "@fan" --text "Гоооол!"
```

## 7. Если Windows пишет «paging file is too small» (Docker / Gradle)
`Win + R` → `sysdm.cpl` → *Дополнительно* → *Быстродействие → Параметры…* → *Дополнительно* → *Виртуальная память → Изменить…* → задать **`8192–16384 МБ`** → перезагрузить ПК.
