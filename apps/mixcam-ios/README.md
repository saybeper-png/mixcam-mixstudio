# MixCam iOS App (`apps/mixcam-ios`)

Полноценный проект **iOS 17+ / Swift 6** (SwiftPM `Package.swift` + XcodeGen `project.yml`).

## Структура
- `MixCam/Core/TransportProtocols.swift` — интерфейсы `ITransport`, `IEncoder`, `IRecorder`, `BackoffPolicy` (задел 2027–2029 из ТЗ v1.5 разд. 24).
- `MixCam/Core/Protocol.swift` — автогенерированные модели `MixCam Control v0.1`.
- `MixCam/Capture/CameraManager.swift` — `AVCaptureSession` 1080p60 CFR + проверка `formats` + AE/AF/AWB lock + Swift 6 safe.
- `MixCam/Capture/VideoToolboxEncoder.swift` — аппаратный `VTCompressionSession` (H.264/HEVC CBR).
- `MixCam/Recording/FragmentedMp4Recorder.swift` — crash-safe `AVAssetWriter` (`movieFragmentInterval = 1.0 с`) + SHA-256 контрольная сумма.
- `MixCam/Transport/ControlWebSocketClient.swift` — `wss://` `/ws/v1`, `sendPing` RTT, backoff reconnect.
- `MixCam/Transport/SrtTransportAdapter.swift` — адаптер `ITransport` под `HaishinKit` / `libSRT` (MPL-2.0).
- `MixCam/TallyOLED/ContentView.swift` — рабочий экран + OLED Dimmed Lock-Mode (реальное затемнение яркости).

## Сборка на macOS
```bash
cd apps/mixcam-ios
swift test                 # проверка MixCamCore + BackoffPolicy
xcodegen generate          # генерация MixCam.xcodeproj
open MixCam.xcodeproj
```

## Установка на iPhone с Windows (без Mac — Вариант 1)
1. При каждом `push` / `pull_request` джоба `build-ios` в `.github/workflows/ci.yml` собирает артефакт **`mixcam-ios-unsigned-ipa`** (`MixCam-unsigned.ipa`, `iphoneos` ARM64).
2. Скачайте архив из вкладки **GitHub Actions → Summary → Artifacts** и распакуйте `MixCam-unsigned.ipa`.
3. Установите на iPhone по USB с помощью **Sideloadly** или **AltStore** на Windows (переподписывает `.ipa` вашим Apple ID). На iPhone откройте *Настройки → Основные → VPN и управление устройством* и подтвердите доверие разработчику.
