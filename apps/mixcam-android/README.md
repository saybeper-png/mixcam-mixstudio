# MixCam Android App (`apps/mixcam-android`)

Полноценный проект **Gradle Kotlin DSL** (`minSdk = 30`, `targetSdk = 35`, Jetpack Compose, Material 3, OkHttp, Coroutines).

## Структура
- `core/TransportInterfaces.kt` — интерфейсы `ITransport`, `IEncoder`, `IRecorder`, `BackoffPolicy` (ТЗ v1.5 разд. 24).
- `core/Protocol.kt` — автогенерированные модели `MixCam Control v0.1`.
- `capture/MediaCodecCfrEncoder.kt` — аппаратный `MediaCodec` Surface encoder (CBR, GOP 1 с, H.264/HEVC).
- `recording/FragmentedMp4Recorder.kt` — crash-safe `MediaMuxer` с ротацией сегментов каждые 2 с на ключевом кадре + SHA-256.
- `transport/ControlWsClient.kt` — `wss://` `/ws/v1`, экспоненциальный reconnect, RTT.
- `transport/SrtTransportAdapter.kt` — адаптер `ITransport` под `RootEncoder` / `libSRT`.
- `CameraCaptureService.kt` — Foreground Service (`camera|microphone`, `ThermalStatus`, `WakeLock`).
- `MainActivity.kt` — запрос runtime-разрешений до старта сервиса, настройки WS/WSS/слота, OLED Lock.

## Сборка (при наличии Android Studio / SDK 35)
Откройте папку `apps/mixcam-android` в **Android Studio**, синхронизируйте Gradle и нажмите **Run** на устройстве Android 11+ (API 30+). Для включения живого SRT-потока раскомментируйте зависимость `RootEncoder` в `app/build.gradle.kts` и хуки в `SrtTransportAdapter.kt`.
