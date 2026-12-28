import AVFoundation
import Foundation
import UIKit

final class ControlWebSocketClient: NSObject, ObservableObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    @Published var isConnected = false
    @Published var lastStatus: String = "Отключено"
    @Published var serverHost: String = "192.168.0.205"
    @Published var port: Int = 8080
    @Published var token: String = ""
    @Published var slot: Int = 2
    @Published var useTls: Bool = false
    @Published var measuredRttMs: Double = 0.0
    @Published var homeScore: Int = 0
    @Published var awayScore: Int = 0
    @Published var homeFouls: Int = 0
    @Published var awayFouls: Int = 0
    @Published var period: Int = 1
    @Published var clockRunning: Bool = false
    @Published var chatOverlayMessages: [String] = []

    var onTallyChanged: (@Sendable (TallyState, Bool) -> Void)?
    var onRecordingCommand: (@Sendable (Bool, String?) -> Void)?
    var onFailoverPromoted: (@Sendable (Int) -> Void)?
    var onCameraControl: (@Sendable (String, Double) -> Void)?
    var onCameraCue: (@Sendable (String, Int) -> Void)?
    var onProtocolError: (@Sendable (Int, String) -> Void)?
    var telemetryProvider: (@MainActor () -> CameraTelemetry?)?

    private var task: URLSessionWebSocketTask?
    private lazy var session: URLSession = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
    private var telemetryTimer: Timer?
    private var reconnectWorkItem: DispatchWorkItem?
    private var manualDisconnect = false
    private var reconnectDelaySec: TimeInterval = 1.5
    private var lastIntercomClipId: String?
    private var intercomPlayer: AVAudioPlayer?

    private enum PrefKeys {
        static let host = "mixcam_ws_host"
        static let port = "mixcam_ws_port"
        static let token = "mixcam_ws_token"
        static let slot = "mixcam_ws_slot"
        static let useTls = "mixcam_ws_tls"
    }

    override init() {
        super.init()
        let ud = UserDefaults.standard
        if let h = ud.string(forKey: PrefKeys.host), !h.isEmpty { serverHost = h }
        let p = ud.integer(forKey: PrefKeys.port)
        if p > 0 { port = p }
        if let t = ud.string(forKey: PrefKeys.token) { token = t }
        let s = ud.integer(forKey: PrefKeys.slot)
        if (1...9).contains(s) { slot = s }
        if ud.object(forKey: PrefKeys.useTls) != nil {
            useTls = ud.bool(forKey: PrefKeys.useTls)
        }
    }

    func saveSettings() {
        let ud = UserDefaults.standard
        ud.set(serverHost.trimmingCharacters(in: .whitespacesAndNewlines), forKey: PrefKeys.host)
        ud.set(port, forKey: PrefKeys.port)
        ud.set(token.trimmingCharacters(in: .whitespacesAndNewlines), forKey: PrefKeys.token)
        ud.set(slot, forKey: PrefKeys.slot)
        ud.set(useTls, forKey: PrefKeys.useTls)
    }

    deinit {
        telemetryTimer?.invalidate()
        reconnectWorkItem?.cancel()
        session.invalidateAndCancel()
    }

    func connect() {
        saveSettings()
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            Task { @MainActor in self.lastStatus = "Укажите токен или отсканируйте QR" }
            return
        }
        manualDisconnect = false
        reconnectWorkItem?.cancel()
        task?.cancel(with: .goingAway, reason: nil)

        let scheme = useTls ? "wss" : "ws"
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        comps.port = port
        comps.path = "/ws/v1"
        comps.queryItems = [URLQueryItem(name: "token", value: trimmedToken)]

        guard let url = comps.url else {
            Task { @MainActor in self.lastStatus = "Неверный URL" }
            return
        }

        Task { @MainActor in self.lastStatus = "Подключение..." }
        let ws = session.webSocketTask(with: url)
        task = ws
        ws.resume()
        listen()
    }

    func disconnect() {
        manualDisconnect = true
        reconnectWorkItem?.cancel()
        telemetryTimer?.invalidate()
        telemetryTimer = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        Task { @MainActor in
            self.isConnected = false
            self.lastStatus = "Отключено"
        }
    }

    // MARK: - URLSessionWebSocketDelegate (true handshake state)
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        reconnectDelaySec = 1.5
        Task { @MainActor in
            self.isConnected = true
            self.lastStatus = "WS: Онлайн"
        }
        sendRegister()
        startTelemetryLoop()
        fetchInitialState()
    }

    private func fetchInitialState() {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else { return }
        let scheme = useTls ? "https" : "http"
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        comps.port = port
        comps.path = "/api/state"
        guard let url = comps.url else { return }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let score = json["score"] as? [String: Any] else { return }
            self.applyScorePayload(score)
        }.resume()
    }

    private func applyScorePayload(_ payload: [String: Any]) {
        Task { @MainActor in
            if let hs = payload["home_score"] as? Int { self.homeScore = hs }
            if let as_ = payload["away_score"] as? Int { self.awayScore = as_ }
            if let hf = payload["home_fouls"] as? Int { self.homeFouls = hf }
            if let af = payload["away_fouls"] as? Int { self.awayFouls = af }
            if let p = payload["period"] as? Int { self.period = p }
            if let cr = payload["clock_running"] as? Bool { self.clockRunning = cr }
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        telemetryTimer?.invalidate()
        telemetryTimer = nil
        Task { @MainActor in
            self.isConnected = false
            self.lastStatus = "Закрыто (\(closeCode.rawValue))"
        }
        if closeCode.rawValue != 4001 && closeCode.rawValue != 4003 && closeCode.rawValue != 4009 {
            scheduleReconnect()
        }
    }

    private func scheduleReconnect() {
        guard !manualDisconnect else { return }
        reconnectWorkItem?.cancel()
        let delay = reconnectDelaySec
        reconnectDelaySec = min(30.0, reconnectDelaySec * 2.0)
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        reconnectWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func startTelemetryLoop() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.telemetryTimer?.invalidate()
            self.telemetryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                self?.measurePingAndSendTelemetry()
            }
        }
    }

    private func measurePingAndSendTelemetry() {
        let pingStart = Date()
        task?.sendPing { [weak self] err in
            guard let self else { return }
            if err == nil {
                let rtt = Date().timeIntervalSince(pingStart) * 1000.0
                Task { @MainActor in self.measuredRttMs = rtt }
            }
            self.sendTelemetry()
            self.pollIntercomLatest()
            self.pollChatMessages()
        }
    }

    private func pollChatMessages() {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else { return }
        let scheme = useTls ? "https" : "http"
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        comps.port = port
        comps.path = "/api/chat/messages"
        guard let url = comps.url else { return }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let msgs = json["messages"] as? [[String: Any]] else { return }
            let formatted = msgs.suffix(3).compactMap { m -> String? in
                guard let text = m["text"] as? String else { return nil }
                let author = m["author"] as? String ?? "@viewer"
                return "\(author): \(text)"
            }
            Task { @MainActor in
                self.chatOverlayMessages = formatted
            }
        }.resume()
    }

    private func pollIntercomLatest() {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else { return }
        let scheme = useTls ? "https" : "http"
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        comps.port = port
        comps.path = "/api/intercom/latest"
        comps.queryItems = [URLQueryItem(name: "slot", value: String(slot))]
        guard let url = comps.url else { return }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let clip = json["clip"] as? [String: Any],
                  let clipId = clip["id"] as? String,
                  let b64 = clip["audio_b64"] as? String,
                  clipId != self.lastIntercomClipId,
                  let audioData = Data(base64Encoded: b64) else { return }
            self.lastIntercomClipId = clipId
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ptt_\(clipId).webm")
            try? audioData.write(to: tmp)
            Task { @MainActor in
                self.intercomPlayer = try? AVAudioPlayer(data: audioData)
                self.intercomPlayer?.prepareToPlay()
                self.intercomPlayer?.play()
            }
        }.resume()
    }

    func sendQuickCommand(type: String, payload: [String: Any]) {
        sendEnvelope(type: type, payload: payload)
    }

    private func sendEnvelope(type: String, payload: [String: Any]) {
        guard let task else { return }
        let env: [String: Any] = [
            "id": UUID().uuidString.lowercased(),
            "type": type,
            "ts_ms": Int64(Date().timeIntervalSince1970 * 1000),
            "token": token,
            "payload": payload
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: env),
              let text = String(data: data, encoding: .utf8) else { return }

        task.send(.string(text)) { [weak self] err in
            if let err {
                Task { @MainActor in
                    self?.lastStatus = "Ошибка отправки: \(err.localizedDescription)"
                }
            }
        }
    }

    func sendRegister() {
        let payload: [String: Any] = [
            "device_id": "ios-cam-\(slot)",
            "label": "КАМ \(slot) · iOS",
            "slot": slot,
            "tier": "tier1",
            "os": "iOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "caps": ["cfr60", "hevc", "oled_tally", "dockkit"],
            "srt_path": "cam\(slot)",
            "battery_temp_only": false
        ]
        sendEnvelope(type: "camera.register", payload: payload)
    }

    func sendTelemetry() {
        Task { @MainActor in
            guard let t = self.telemetryProvider?() else { return }
            let payload: [String: Any] = [
                "slot": self.slot,
                "fps_avg": t.fpsAvg,
                "fps_drop": t.fpsDrop,
                "temp_c": t.tempC,
                "bat_pct": t.batPct,
                "rtt_ms": self.measuredRttMs,
                "temp_source": t.tempSource,
                "thermal_state": t.thermalState
            ]
            self.sendEnvelope(type: "telemetry.report", payload: payload)
        }
    }

    private func listen() {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.telemetryTimer?.invalidate()
                self.telemetryTimer = nil
                Task { @MainActor in
                    self.isConnected = false
                    self.lastStatus = "Разрыв WS: \(error.localizedDescription)"
                }
                self.scheduleReconnect()
            case .success(let message):
                if case .string(let text) = message {
                    self.handleIncoming(text)
                }
                self.listen()
            }
        }
    }

    private func handleIncoming(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String,
              let payload = json["payload"] as? [String: Any] else { return }

        switch type {
        case "error":
            let code = payload["code"] as? Int ?? 4009
            let name = payload["name"] as? String ?? "ERROR"
            onProtocolError?(code, name)
            if code == 4001 || code == 4003 {
                manualDisconnect = true
                reconnectWorkItem?.cancel()
            }
        case "tally.set":
            let targetSlot = payload["slot"] as? Int ?? slot
            guard targetSlot == slot else { return }
            let stateStr = payload["state"] as? String ?? "OFF"
            let lockOled = payload["lock_oled"] as? Bool ?? false
            onTallyChanged?(TallyState(rawValue: stateStr) ?? .off, lockOled)
        case "recording.start":
            onRecordingCommand?(true, payload["match_id"] as? String)
        case "recording.stop":
            onRecordingCommand?(false, payload["match_id"] as? String)
        case "failover.promote":
            if let promoted = payload["promoted_slot"] as? Int {
                onFailoverPromoted?(promoted)
            }
        case "camera.control":
            let targetSlot = payload["slot"] as? Int ?? slot
            guard targetSlot == slot,
                  let param = payload["param"] as? String,
                  let value = payload["value"] as? Double else { return }
            onCameraControl?(param, value)
        case "camera.cue":
            let targetSlot = payload["slot"] as? Int ?? slot
            guard targetSlot == slot,
                  let cueText = payload["text"] as? String else { return }
            let durationMs = payload["duration_ms"] as? Int ?? 4000
            onCameraCue?(cueText, durationMs)
        case "score.update":
            applyScorePayload(payload)
        case "state.snapshot":
            if let score = payload["score"] as? [String: Any] {
                applyScorePayload(score)
            }
        default:
            break
        }
    }
}
