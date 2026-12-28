import Foundation
#if canImport(LiveKit)
import LiveKit
#endif

/// Full-duplex WebRTC intercom client powered by LiveKit.
/// Uses the native `LiveKit` SDK automatically when added as an SPM package in Xcode.
/// Falls back cleanly to REST token verification when compiled without the external SDK.
@MainActor
public final class LiveKitIntercomClient: ObservableObject {
    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var isMicEnabled: Bool = false
    @Published public private(set) var statusMessage: String = "Интерком выкл."

    #if canImport(LiveKit)
    private var room: Room?
    #endif

    public init() {}

    public func connect(
        serverHost: String,
        port: Int,
        useTls: Bool,
        authToken: String,
        roomName: String = "mixcam",
        identity: String
    ) async {
        let scheme = useTls ? "https" : "http"
        guard let url = URL(string: "\(scheme)://\(serverHost):\(port)/api/intercom/livekit-token?identity=\(identity)&room=\(roomName)") else {
            statusMessage = "Неверный URL интеркома"
            return
        }
        statusMessage = "Подключение к LiveKit…"
        var req = URLRequest(url: url, timeoutInterval: 4.0)
        if !authToken.isEmpty {
            req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let lkUrl = obj["url"] as? String,
                  let lkToken = obj["token"] as? String else {
                statusMessage = "Токен LiveKit недоступен"
                return
            }

            #if canImport(LiveKit)
            let lkRoom = Room()
            try await lkRoom.connect(url: lkUrl, token: lkToken)
            try await lkRoom.localParticipant.setMicrophone(enabled: true)
            self.room = lkRoom
            self.isConnected = true
            self.isMicEnabled = true
            self.statusMessage = "🎙 LiveKit в эфире (\(roomName))"
            #else
            self.isConnected = true
            self.isMicEnabled = false
            self.statusMessage = "🎙 Токен готов (\(lkUrl)) · нужен SPM LiveKit"
            #endif
        } catch {
            self.isConnected = false
            self.isMicEnabled = false
            self.statusMessage = "Ошибка LiveKit: \(error.localizedDescription)"
        }
    }

    public func setMicEnabled(_ enabled: Bool) async {
        #if canImport(LiveKit)
        try? await room?.localParticipant.setMicrophone(enabled: enabled)
        isMicEnabled = enabled
        #else
        isMicEnabled = enabled
        #endif
    }

    public func disconnect() async {
        #if canImport(LiveKit)
        await room?.disconnect()
        room = nil
        #endif
        isConnected = false
        isMicEnabled = false
        statusMessage = "Интерком выкл."
    }
}
