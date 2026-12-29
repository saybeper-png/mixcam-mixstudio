---
name: mixcam-release-ci
description: >-
  Runbook for validating, committing, pushing, and verifying MixCam Control Plane,
  MixCam iOS, and MixCam Android builds via GitHub Actions and Docker Compose.
  Use when releasing changes, checking CI failures, or rebuilding the local server.
---

# MixCam Release & CI Runbook

## 1. Проверка перед коммитом
- Если менялся `services/control-plane/*.py`:
  ```powershell
  python -m py_compile services/control-plane/server.py
  ```
- Проверить `git status --short`: убедиться, что не попали `replay_pid*.log` и `.kotlin/sessions/*.salive`.
- Для iOS (`apps/mixcam-ios/project.yml`): убедиться, что нет блока `info:`, а `Info.plist` исключён из `sources`.
- Для Android (`MainActivity.kt`): проверить отсутствие дублирующихся импортов перед коммитом:
  ```powershell
  Get-Content apps\mixcam-android\app\src\main\java\com\mixcam\android\MainActivity.kt | Where-Object { $_ -like 'import *' } | Group-Object | Where-Object { $_.Count -gt 1 }
  ```
- После каждой серии доработок обновить [COMPETITOR_MATRIX_RU.md](../../../docs/COMPETITOR_MATRIX_RU.md) (колонки **«Что сделали»** и **«Что планируется дальше»**).

## 2. Отправка в GitHub Actions
```powershell
git add <changed-files>
git commit -m "<conventional-commit-message>"
git push origin main
```
Затем проверить статус `build-ios` и `build-android` в GitHub Actions:
`https://github.com/saybeper-png/mixcam-mixstudio/actions`

## 3. Типичные сбои CI и быстрые решения
- `The job was not acquired by Runner of type hosted`: транзиентный сбой GitHub — нажать **Re-run failed jobs**.
- `Property must be initialized or be abstract` (Kotlin): добавить `= null` или начальное значение полю.
- `Conflicting import: imported name '...' is ambiguous` (Kotlin): удалить дублирующиеся строки `import` перед пушем.
- `java.lang.OutOfMemoryError: Java heap space` на `mergeExtDexDebug` (Android D8): держать `-Dorg.gradle.jvmargs="-Xmx4096m -XX:MaxMetaspaceSize=512m"` в `build-android` (`.github/workflows/ci.yml`) для `LiveKit`, `RootEncoder`, `CameraX` и `MLKit`.
- Ошибки `SRTSocket` в `SRTHaishinKit` 2.x: использовать `SRTConnection` (`connect(url)` / `close()`).
- Падение при старте iOS (чёрный экран): проверить, что `xcodegen` не перезаписал `MixCam/Info.plist`.

## 4. Обновление локального сервера (когда менялся backend)
```powershell
cd D:\1Proekts\mixcam_mixstudio_local_pc_pack\mixcam-mixstudio-local-pc
docker compose up -d --build control-plane
```

## 5. Готовые артефакты и полевой тест
- iOS (rolling release для Sideloadly):
  `https://github.com/saybeper-png/mixcam-mixstudio/releases/download/latest-ios/MixCam-unsigned.ipa`
- Android APK: скачивается из Artifacts успешного запуска `build-android`.
- После крупных мобильных изменений прогнать чек-лист на реальных устройствах: [FIELD_TEST_CHECKLIST_RU.md](../../../docs/FIELD_TEST_CHECKLIST_RU.md).
