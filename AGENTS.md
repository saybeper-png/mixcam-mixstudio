# MixCam + MixStudio — Project Rules

- **Паритет iOS и Android:** любые изменения мобильного пульта, режимов работы, табло, повторов или UX в `apps/mixcam-ios` нужно одновременно отражать в `apps/mixcam-android` (если пользователь явно не просил только одну платформу).
- **Не собирать Android/iOS локально на Windows:** на хосте ограничена виртуальная память (ошибки `paging file is too small` и падения JVM Gradle). Проверку сборки выполнять через GitHub Actions (`build-android`, `build-ios`) после пуша в `origin/main`. Для backend можно запускать `python -m py_compile services/control-plane/server.py`.
- **Честность проверок:** никогда не утверждать, что iOS/Android скомпилировались локально, если сборка фактически идёт только в GitHub Actions. Явно разделять работающий код и опциональные/внешние SDK.
- **Не менять мобильную веб-вёрстку `/studio`:** пользователь явно выбрал встроенный нативный пульт внутри мобильного приложения вместо мобильного `/studio` в браузере.
- **Безопасность `apps/mixcam-ios/project.yml`:** не добавлять блок `info:` (иначе `xcodegen` перезапишет `Info.plist` пустой заглушкой, и приложение вылетит чёрным экраном при старте). Держать `Info.plist` в `excludes`, сохранять `SWIFT_VERSION: "5.10"` и `SWIFT_STRICT_CONCURRENCY: targeted`.
- **Схема WebSocket:** любые исходящие команды клиентов должны строго соответствовать `packages/protocol-ws/mixcam-control-v0.1.schema.json`.
- **Локальная сеть и Docker Desktop (Windows):** из-за bridge NAT контейнер `mixcam-control-plane` может пропускать mDNS (`zeroconf`). Дефолтные настройки LAN-подключения в клиентах: `192.168.0.205:8080`, `useTls = false`.
- **iOS sideloading:** у пользователя бесплатный Apple ID. Использовать rolling-релиз `latest-ios` (`MixCam-unsigned.ipa`) через Sideloadly; не рекомендовать установку SideStore через Sideloadly (ломает App Groups/Keychain).
- **Мусор в git:** не коммитить `replay_pid*.log` и `.kotlin/sessions/*.salive`.
- **Не пушить в GitHub без подтверждения:** после внесения правок **всегда спрашивать пользователя**, отправлять ли изменения на GitHub для запуска CI-сборки, и выполнять `git push` только после явного «да».
