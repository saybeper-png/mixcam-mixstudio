#if os(iOS)
import AppIntents
import Foundation

extension Notification.Name {
    static let mixCamActionGoalReplay = Notification.Name("mixCamActionGoalReplay")
    static let mixCamActionToggleRec = Notification.Name("mixCamActionToggleRec")
    static let mixCamActionToggleAiPtz = Notification.Name("mixCamActionToggleAiPtz")
}

@available(iOS 16.0, *)
struct MixCamGoalReplayIntent: AppIntent {
    static var title: LocalizedStringResource = "MixCam: ГОЛ + повтор 12с"
    static var description = IntentDescription("Добавляет гол домашней команде и запускает повтор 12 секунд.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .mixCamActionGoalReplay, object: nil)
        return .result()
    }
}

@available(iOS 16.0, *)
struct MixCamToggleRecIntent: AppIntent {
    static var title: LocalizedStringResource = "MixCam: Старт / Стоп REC"
    static var description = IntentDescription("Начинает или останавливает локальную запись fMP4.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .mixCamActionToggleRec, object: nil)
        return .result()
    }
}

@available(iOS 16.0, *)
struct MixCamToggleAiPtzIntent: AppIntent {
    static var title: LocalizedStringResource = "MixCam: Вкл / Выкл AI PTZ"
    static var description = IntentDescription("Переключает автокадрирование игроков и мяча (Virtual PTZ).")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .mixCamActionToggleAiPtz, object: nil)
        return .result()
    }
}

@available(iOS 16.0, *)
struct MixCamShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: MixCamGoalReplayIntent(),
            phrases: ["Гол и повтор в \(.applicationName)", "Повтор 12 секунд в \(.applicationName)"],
            shortTitle: "ГОЛ+12с",
            systemImageName: "bolt.circle.fill"
        )
        AppShortcut(
            intent: MixCamToggleRecIntent(),
            phrases: ["Запись в \(.applicationName)"],
            shortTitle: "Старт/Стоп REC",
            systemImageName: "record.circle"
        )
        AppShortcut(
            intent: MixCamToggleAiPtzIntent(),
            phrases: ["Автокадрирование в \(.applicationName)"],
            shortTitle: "AI PTZ",
            systemImageName: "viewfinder"
        )
    }
}
#endif
