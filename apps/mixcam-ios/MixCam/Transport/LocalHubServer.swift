import Foundation
import Network
import UIKit
import Darwin
#if canImport(HaishinKit)
import HaishinKit
#endif

/// Embedded standalone video/switcher hub so an iPhone or iPad can act as
/// the central MixStudio host over Wi-Fi without any PC or Docker server.
/// Also handles lightweight K1..K4 JPEG thumbnail caching and polling.
final class LocalHubServer: ObservableObject {
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var localIp: String = "0.0.0.0"
    @Published private(set) var port: UInt16 = 8080
    @Published private(set) var statusText: String = "Хост выкл."
    @Published private(set) var pgmSlot: Int = 1
    @Published private(set) var pvwSlot: Int = 2
    @Published private(set) var homeScore: Int = 0
    @Published private(set) var awayScore: Int = 0
    @Published private(set) var homeFouls: Int = 0
    @Published private(set) var clockRunning: Bool = false
    @Published private(set) var period: Int = 1
    @Published private(set) var connectedPeers: Int = 0
    @Published private(set) var previewImages: [Int: UIImage] = [:]
    @Published private(set) var previewAgesMs: [Int: Int] = [:]
    @Published private(set) var pgmOutgestActive: Bool = false
    @Published private(set) var pgmOutgestTarget: String = ""
    @Published private(set) var pgmOutgestBytes: Int64 = 0
    let mixer = StandaloneVideoMixer()

    private let queue = DispatchQueue(label: "com.mixcam.localhub", qos: .userInitiated)
    private var listener: NWListener?
    private var outgestConn: NWConnection?
    private var outgestUrlString: String = ""
    #if canImport(HaishinKit)
    private var rtmpConnection: RTMPConnection?
    #endif
    private var frameStore: [Int: (data: Data, ts: TimeInterval)] = [:]
    private let storeLock = NSLock()
    private var pollTimer: Timer?
    private var lastReplaySummary: String?

    var onRemoteCommand: ((String, [String: Any]) -> Void)?

    func start(port: UInt16 = 8080) {
        stop()
        self.port = port
        self.localIp = Self.wifiIPv4() ?? "127.0.0.1"

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            DispatchQueue.main.async { self.statusText = "Неверный порт" }
            return
        }

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let nwListener = try NWListener(using: params, on: nwPort)
            nwListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                DispatchQueue.main.async {
                    switch state {
                    case .ready:
                        self.isRunning = true
                        self.localIp = Self.wifiIPv4() ?? "127.0.0.1"
                        self.statusText = "Хост: \(self.localIp):\(self.port)"
                    case .failed(let err):
                        self.isRunning = false
                        self.statusText = "Ошибка хоста: \(err.localizedDescription)"
                    case .cancelled:
                        self.isRunning = false
                        self.statusText = "Хост выкл."
                    default:
                        break
                    }
                }
            }
            nwListener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            nwListener.start(queue: queue)
            self.listener = nwListener
            self.mixer.start()
        } catch {
            DispatchQueue.main.async {
                self.isRunning = false
                self.statusText = "Не удалось запустить хост"
            }
        }
    }

    func stop() {
        stopPgmOutgest()
        mixer.stop()
        listener?.cancel()
        listener = nil
        DispatchQueue.main.async {
            self.isRunning = false
            self.statusText = "Хост выкл."
        }
    }

    /// Start direct PGM relay from the phone-host to YouTube / VK / custom RTMP or UDP/SRT endpoint.
    func startPgmOutgest(urlString: String, label: String) {
        stopPgmOutgest()
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty else {
            DispatchQueue.main.async { self.statusText = "Неверный URL эфира" }
            return
        }
        let defaultPort: UInt16 = url.scheme?.lowercased() == "rtmps" ? 443 : (url.scheme?.lowercased() == "rtmp" ? 1935 : 8890)
        let portVal = UInt16(url.port ?? Int(defaultPort))
        guard let nwPort = NWEndpoint.Port(rawValue: portVal) else { return }
        let useUdp = (url.scheme?.lowercased() == "udp" || url.scheme?.lowercased() == "srt")
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: useUdp ? .udp : .tcp)
        conn.stateUpdateHandler = { [weak self] st in
            guard let self else { return }
            DispatchQueue.main.async {
                switch st {
                case .ready:
                    self.pgmOutgestActive = true
                    self.pgmOutgestTarget = label
                    self.statusText = "PGM → \(label)"
                case .failed(let err):
                    self.pgmOutgestActive = false
                    self.statusText = "Ошибка PGM: \(err.localizedDescription)"
                case .cancelled:
                    self.pgmOutgestActive = false
                default:
                    break
                }
            }
        }
        outgestUrlString = trimmed
        let scheme = url.scheme?.lowercased() ?? ""
        #if canImport(HaishinKit)
        if scheme == "rtmp" || scheme == "rtmps" {
            let conn = RTMPConnection()
            rtmpConnection = conn
            Task {
                _ = try? await conn.connect(trimmed)
                await MainActor.run {
                    self.pgmOutgestActive = true
                    self.pgmOutgestTarget = label
                    self.statusText = "RTMP → \(label)"
                }
            }
            return
        }
        #endif
        outgestConn = conn
        conn.start(queue: queue)
        DispatchQueue.main.async {
            self.pgmOutgestBytes = 0
            self.pgmOutgestTarget = label
            self.pgmOutgestActive = true
        }
    }

    func stopPgmOutgest() {
        #if canImport(HaishinKit)
        if let rc = rtmpConnection {
            Task { await rc.close() }
            rtmpConnection = nil
        }
        #endif
        outgestConn?.cancel()
        outgestConn = nil
        DispatchQueue.main.async {
            self.pgmOutgestActive = false
            self.pgmOutgestTarget = ""
        }
    }

    /// Forward raw MPEG-TS bytes of the currently active PGM slot (host or remote camera) to outgest.
    func forwardPgmTsIfActive(slot: Int, data: Data) {
        guard pgmOutgestActive, slot == mixer.pgmSlot, !data.isEmpty, let conn = outgestConn else { return }
        conn.send(content: data, completion: .contentProcessed { _ in })
        DispatchQueue.main.async {
            self.pgmOutgestBytes += Int64(data.count)
        }
    }

    func applyLocalCommand(type: String, payload: [String: Any]) {
        if type == "scene.switch", let sceneId = payload["scene_id"] as? String {
            let digits = sceneId.filter { $0.isNumber }
            if let nextSlot = Int(digits), (1...9).contains(nextSlot) {
                let trStr = (payload["transition"] as? String ?? "CUT").uppercased()
                let trMode: MixerTransitionMode = (trStr == "MIX") ? .mix : .cut
                let dur = Int64(payload["dur_ms"] as? Int ?? 500)
                mixer.switchPgm(to: nextSlot, mode: trMode, durationMs: dur)
                DispatchQueue.main.async {
                    self.pvwSlot = self.pgmSlot
                    self.pgmSlot = nextSlot
                }
            }
        } else if type == "score.update" {
            DispatchQueue.main.async {
                if let hs = payload["home_score"] as? Int { self.homeScore = max(0, hs) }
                if let as_ = payload["away_score"] as? Int { self.awayScore = max(0, as_) }
                if let hf = payload["home_fouls"] as? Int { self.homeFouls = max(0, hf) }
                if let run = payload["clock_running"] as? Bool { self.clockRunning = run }
                if let p = payload["period"] as? Int { self.period = max(1, p) }
            }
        } else if type == "replay.trigger" {
            let win = payload["window_sec"] as? Int ?? 12
            let s = payload["slot"] as? Int ?? pgmSlot
            lastReplaySummary = "Повтор К\(s) · \(win)с"
        }
    }

    /// Store a preview JPEG locally (e.g. from this phone's camera or an incoming HTTP POST).
    func storePreviewFrame(slot: Int, jpegData: Data) {
        guard (1...9).contains(slot), !jpegData.isEmpty, jpegData.count <= 400_000 else { return }
        storeLock.lock()
        frameStore[slot] = (jpegData, Date().timeIntervalSince1970)
        let activeCount = frameStore.values.filter { Date().timeIntervalSince1970 - $0.ts < 6.0 }.count
        storeLock.unlock()

        if let img = UIImage(data: jpegData) {
            DispatchQueue.main.async {
                self.previewImages[slot] = img
                self.previewAgesMs[slot] = 0
                self.connectedPeers = activeCount
            }
        }
    }

    func isSlotOnline(_ slot: Int) -> Bool {
        storeLock.lock()
        let entry = frameStore[slot]
        storeLock.unlock()
        guard let ts = entry?.ts else { return false }
        return (Date().timeIntervalSince1970 - ts) < 6.0
    }

    /// Poll a remote PC Control Plane OR another Phone-as-Host for K1..K4 thumbnails.
    func startThumbnailPolling(baseURL: String, interval: TimeInterval = 0.14) {
        stopThumbnailPolling()
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmed.isEmpty else { return }

        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.isRunning {
                self.refreshLocalAges()
                return
            }
            for s in 1...4 {
                guard let url = URL(string: "\(trimmed)/api/preview/frame/\(s)") else { continue }
                var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1.5)
                req.httpMethod = "GET"
                URLSession.shared.dataTask(with: req) { [weak self] data, resp, _ in
                    guard let self,
                          let http = resp as? HTTPURLResponse,
                          http.statusCode == 200,
                          let data, !data.isEmpty else { return }
                    self.storePreviewFrame(slot: s, jpegData: data)
                }.resume()
            }
        }
    }

    func stopThumbnailPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func uploadPreviewFrame(to baseURL: String, slot: Int, jpegData: Data) {
        guard !isRunning else {
            storePreviewFrame(slot: slot, jpegData: jpegData)
            return
        }
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(trimmed)/api/preview/frame?slot=\(slot)") else { return }
        var req = URLRequest(url: url, timeoutInterval: 2.0)
        req.httpMethod = "POST"
        req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        req.httpBody = jpegData
        URLSession.shared.dataTask(with: req).resume()
    }

    private func refreshLocalAges() {
        let now = Date().timeIntervalSince1970
        storeLock.lock()
        var ages: [Int: Int] = [:]
        var active = 0
        for (s, entry) in frameStore {
            let age = max(0, Int((now - entry.ts) * 1000))
            ages[s] = age
            if age < 6000 { active += 1 }
        }
        storeLock.unlock()
        DispatchQueue.main.async {
            self.previewAgesMs = ages
            self.connectedPeers = active
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        var buffer = Data()

        func receiveNext() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                guard let self else {
                    connection.cancel()
                    return
                }
                if let data, !data.isEmpty {
                    buffer.append(data)
                }

                if let separatorRange = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let headerData = buffer[..<separatorRange.lowerBound]
                    let headerString = String(decoding: headerData, as: UTF8.self)
                    let lines = headerString.split(separator: "\r\n", omittingEmptySubsequences: false)
                    let reqLine = lines.first.map(String.init) ?? ""
                    let parts = reqLine.split(separator: " ")
                    let method = parts.count > 0 ? String(parts[0]) : "GET"
                    let target = parts.count > 1 ? String(parts[1]) : "/"

                    var contentLength = 0
                    for line in lines.dropFirst() {
                        let lower = line.lowercased()
                        if lower.hasPrefix("content-length:") {
                            let val = lower.replacingOccurrences(of: "content-length:", with: "").trimmingCharacters(in: .whitespaces)
                            contentLength = Int(val) ?? 0
                        }
                    }

                    let bodyStart = separatorRange.upperBound
                    let bodyReceived = buffer.count - bodyStart
                    if bodyReceived >= contentLength || isComplete || error != nil {
                        let body = buffer.subdata(in: bodyStart..<min(buffer.count, bodyStart + max(0, contentLength)))
                        self.routeRequest(method: method, target: target, body: body, connection: connection)
                        return
                    }
                }

                if isComplete || error != nil || buffer.count > 512_000 {
                    connection.cancel()
                    return
                }
                receiveNext()
            }
        }

        receiveNext()
    }

    private func routeRequest(method: String, target: String, body: Data, connection: NWConnection) {
        let comps = URLComponents(string: "http://local\(target)")
        let path = comps?.path ?? "/"

        if method == "OPTIONS" {
            sendResponse(connection, status: "204 No Content", contentType: "text/plain", body: Data())
            return
        }

        if method == "GET" && path == "/health" {
            let json = "{\"ok\":true,\"mode\":\"phone-host\",\"host_ip\":\"\(localIp)\"}"
            sendResponse(connection, status: "200 OK", contentType: "application/json", body: Data(json.utf8))
            return
        }

        if method == "GET" && path == "/api/state" {
            let payload: [String: Any] = [
                "mode": "phone-host",
                "pgm_slot": pgmSlot,
                "pvw_slot": pvwSlot,
                "last_replay": lastReplaySummary ?? "",
                "score": [
                    "home_score": homeScore,
                    "away_score": awayScore,
                    "home_fouls": homeFouls,
                    "clock_running": clockRunning,
                    "period": period
                ]
            ]
            let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
            sendResponse(connection, status: "200 OK", contentType: "application/json", body: data)
            return
        }

        if method == "POST" && path == "/api/preview/frame" {
            let slotVal = comps?.queryItems?.first(where: { $0.name == "slot" })?.value.flatMap(Int.init) ?? 1
            storePreviewFrame(slot: slotVal, jpegData: body)
            let json = "{\"ok\":true,\"slot\":\(slotVal),\"bytes\":\(body.count)}"
            sendResponse(connection, status: "200 OK", contentType: "application/json", body: Data(json.utf8))
            return
        }

        if method == "GET" && path.hasPrefix("/api/preview/frame/") {
            let suffix = String(path.dropFirst("/api/preview/frame/".count))
            guard let slotVal = Int(suffix) else {
                sendResponse(connection, status: "400 Bad Request", contentType: "application/json", body: Data("{\"error\":\"bad_slot\"}".utf8))
                return
            }
            storeLock.lock()
            let entry = frameStore[slotVal]
            storeLock.unlock()
            guard let jpeg = entry?.data else {
                sendResponse(connection, status: "404 Not Found", contentType: "application/json", body: Data("{\"error\":\"no_frame\"}".utf8))
                return
            }
            sendResponse(connection, status: "200 OK", contentType: "image/jpeg", body: jpeg)
            return
        }

        if method == "GET" && path == "/api/preview/status" {
            let now = Date().timeIntervalSince1970
            var slotsDict: [String: Any] = [:]
            storeLock.lock()
            for s in 1...4 {
                if let ts = frameStore[s]?.ts {
                    let age = max(0, Int((now - ts) * 1000))
                    slotsDict["\(s)"] = ["online": age < 6000, "age_ms": age]
                } else {
                    slotsDict["\(s)"] = ["online": false, "age_ms": NSNull()]
                }
            }
            storeLock.unlock()
            let data = (try? JSONSerialization.data(withJSONObject: ["slots": slotsDict])) ?? Data("{}".utf8)
            sendResponse(connection, status: "200 OK", contentType: "application/json", body: data)
            return
        }

        if method == "POST" && path == "/api/stream/ts" {
            let slotVal = comps?.queryItems?.first(where: { $0.name == "slot" })?.value.flatMap(Int.init) ?? 1
            mixer.ingestTsData(slot: slotVal, data: body)
            let json = "{\"ok\":true,\"slot\":\(slotVal),\"bytes\":\(body.count),\"pgm_slot\":\(mixer.pgmSlot)}"
            forwardPgmTsIfActive(slot: slotVal, data: body)
            sendResponse(connection, status: "200 OK", contentType: "application/json", body: Data(json.utf8))
            return
        }

        if method == "GET" && path == "/api/mixer/status" {
            let snap = mixer.statusSnapshot()
            let slotsArr = snap.slots.map { s -> [String: Any] in
                [
                    "slot": s.slot,
                    "bytes": s.bytesReceived,
                    "packets": s.packetsReceived,
                    "online": s.isOnline
                ]
            }
            let payload: [String: Any] = [
                "running": snap.running,
                "pgm_slot": snap.pgmSlot,
                "pvw_slot": snap.pvwSlot,
                "transition": snap.transition,
                "mix_progress": snap.mixProgress,
                "pgm_packets": snap.pgmPacketsForwarded,
                "pgm_bytes": snap.pgmBytesForwarded,
                "bitrate_mbps": mixer.bitrateMbps,
                "resolution": snap.resolution,
                "target_fps": snap.targetFps,
                "pgm_outgest_active": pgmOutgestActive,
                "pgm_outgest_target": pgmOutgestTarget,
                "pgm_outgest_bytes": pgmOutgestBytes,
                "slots": slotsArr
            ]
            let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
            sendResponse(connection, status: "200 OK", contentType: "application/json", body: data)
            return
        }

        if method == "POST" && path == "/api/command" {
            if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let type = obj["type"] as? String {
                let payload = obj["payload"] as? [String: Any] ?? [:]
                applyLocalCommand(type: type, payload: payload)
                DispatchQueue.main.async {
                    self.onRemoteCommand?(type, payload)
                }
                sendResponse(connection, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
                return
            }
            sendResponse(connection, status: "400 Bad Request", contentType: "application/json", body: Data("{\"error\":\"invalid_command\"}".utf8))
            return
        }

        sendResponse(connection, status: "404 Not Found", contentType: "application/json", body: Data("{\"error\":\"not_found\"}".utf8))
    }

    private func sendResponse(_ connection: NWConnection, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\n" +
            "Content-Type: \(contentType)\r\n" +
            "Content-Length: \(body.count)\r\n" +
            "Cache-Control: no-store\r\n" +
            "Access-Control-Allow-Origin: *\r\n" +
            "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n" +
            "Access-Control-Allow-Headers: Content-Type, Authorization\r\n" +
            "Connection: close\r\n\r\n"
        var responseData = Data(header.utf8)
        responseData.append(body)
        connection.send(content: responseData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    static func wifiIPv4() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            let addrFamily = interface.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name == "en0" || name == "en1" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(
                        interface.ifa_addr,
                        socklen_t(interface.ifa_addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    address = String(cString: hostname)
                    if name == "en0" { break }
                }
            }
        }
        return address
    }
}
