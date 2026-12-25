# MixCam iOS Starter (iOS 17+, SwiftUI + AVFoundation + Swift 6 Concurrency Safe)

## Как добавить в Xcode

1. Создайте новый проект **App → SwiftUI** (iOS Deployment Target: **17.0+**, язык Swift).
2. Скопируйте файлы `MixCamApp.swift`, `CameraManager.swift`, `ControlWebSocketClient.swift`, `ContentView.swift` в цель приложения (удалив дефолтные заглушки `ContentView` и `*App.swift`).
3. Добавьте ключи из `Info.plist.snippet` в ваш `Info.plist` (камера, микрофон, локальная сеть, Bonjour `_mixcam._tcp`).
4. В приложении нажмите **«Настройки WS»** и введите IP ПК, порт (`8443` для `wss://` или `8080` для `ws://`), слот и токен/JWT (или отсканируйте QR-инвайт на Этапе 1).
5. Для реального SRT-потока (Этап 1) подключите через Swift Package Manager **`HaishinKit.swift`** или **`libSRT`** и замените TODO-хук в `CameraManager.swift`.
