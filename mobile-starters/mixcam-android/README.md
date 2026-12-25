# MixCam Android Starter (API 30+, Kotlin + Camera2 + Foreground Service)

## Требования
- **minSdk = 30** (Android 11+, соответствует Stage 0 API 30+), **targetSdk = 35**.
- Runtime-разрешения `CAMERA`, `RECORD_AUDIO`, `POST_NOTIFICATIONS` запрашиваются в `MainActivity` **до** вызова `startForegroundService` (иначе краш `SecurityException` на Android 14+).

## Как открыть в Android Studio

1. Создайте новый проект **Empty Activity (Jetpack Compose)** с `minSdk = 30`, `targetSdk = 35`.
2. Добавьте зависимости в `app/build.gradle.kts`:
   - `implementation("com.squareup.okhttp3:okhttp:4.12.0")`
   - `implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")`
3. Перенесите файлы `MixCamApplication.kt`, `CameraCaptureService.kt`, `ControlWsClient.kt` и `MainActivity.kt` в пакет `com.mixcam.android`.
4. Скопируйте `network_security_config.snippet.xml` в `app/src/main/res/xml/network_security_config.xml`.
5. Объедините разрешения и сервис из `AndroidManifest.snippet.xml` с вашим `AndroidManifest.xml`.
6. Для реального SRT-потока (Этап 1) подключите **libSRT / RootEncoder** и замените TODO-хук в `CameraCaptureService.kt`.
