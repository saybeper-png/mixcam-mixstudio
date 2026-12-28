import AVFoundation
import CoreMotion
import SwiftUI

@MainActor
final class HorizonMonitor: ObservableObject {
    @Published var rollDeg: Double = 0.0
    private let motion = CMMotionManager()

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 0.1
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let g = data?.gravity else { return }
            let deg = atan2(g.x, -g.y) * 180.0 / .pi
            // Normalize to [-90..90] around landscape/portrait axis
            let normalized = abs(deg) > 90 ? (deg > 0 ? deg - 180 : deg + 180) : deg
            Task { @MainActor in
                self?.rollDeg = normalized
            }
        }
    }

    func stop() {
        if motion.isDeviceMotionActive {
            motion.stopDeviceMotionUpdates()
        }
    }
}

struct CameraPreviewLayer: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.videoPreviewLayer.session = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        view.updateRotation()
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.updateRotation()
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var videoPreviewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            updateRotation()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateRotation()
        }

        func updateRotation() {
            guard let connection = videoPreviewLayer.connection else { return }
            let angle: CGFloat
            switch window?.windowScene?.interfaceOrientation {
            case .landscapeRight:
                angle = 0
            case .landscapeLeft:
                angle = 180
            case .portraitUpsideDown:
                angle = 270
            default:
                angle = 90
            }
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }
    }
}

private struct AdaptiveToolbarButton: View {
    let title: String
    var tint: Color = .black.opacity(0.75)
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 36)
                .padding(.horizontal, 4)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.roundedRectangle(radius: 10))
        .tint(tint)
    }
}

struct ContentView: View {
    @EnvironmentObject var camera: CameraManager
    @EnvironmentObject var ws: ControlWebSocketClient
    @State private var showConnectSheet = false
    @State private var showStudioSheet = false
    @State private var showQrScanner = false
    @State private var showGridGuides = false
    @State private var showMiniConsole = false
    @State private var focusPoint: CGPoint?
    @State private var pinchStartZoom: CGFloat = 1.0
    @State private var miniHomeScore: Int = 0
    @State private var miniHomeFouls: Int = 0
    @StateObject private var horizon = HorizonMonitor()
    @State private var burnInOffset = CGSize.zero
    @AppStorage("mixcam_srt_port") private var srtPort: Int = 8890
    @AppStorage("mixcam_srt_passphrase") private var srtPassphrase: String = "dev-publish-pass"
    @AppStorage("mixcam_use_hevc") private var useHevc: Bool = false

    var tallyColor: Color {
        switch camera.tallyState {
        case .pgm: return .red
        case .pvw: return .green
        case .off: return .gray
        }
    }

    var body: some View {
        ZStack {
            if camera.isOledLockMode {
                Color.black.ignoresSafeArea()
                    .overlay(
                        RoundedRectangle(cornerRadius: 24)
                            .stroke(tallyColor, lineWidth: camera.tallyState == .off ? 2 : 10)
                            .padding(8)
                    )

                VStack(spacing: 14) {
                    Text(camera.tallyState == .pgm ? "В ЭФИРЕ · КАМ \(ws.slot)" :
                         camera.tallyState == .pvw ? "ПРЕВЬЮ · КАМ \(ws.slot)" : "ОЖИДАНИЕ · КАМ \(ws.slot)")
                        .font(.title2.bold())
                        .foregroundStyle(tallyColor)
                    Text("\(Int(camera.estimatedTempC))°C (\(camera.thermalLabel)) · \(Int(camera.batteryPercent))% · \(camera.isRecording ? "REC fMP4" : "STANDBY")")
                        .font(.footnote.monospaced())
                        .foregroundStyle(.white.opacity(0.65))
                    if let cue = camera.activeCueText {
                        Text("РЕЖИССЁР: \(cue)")
                            .font(.headline.bold())
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(.yellow.opacity(0.9))
                            .foregroundStyle(.black)
                            .clipShape(Capsule())
                    }
                    Text("Удерживайте, чтобы выйти из OLED Lock-Mode")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.4))
                }
                .offset(burnInOffset)
                .onLongPressGesture(minimumDuration: 1.0) {
                    camera.setOledLockMode(false)
                }
                .onReceive(Timer.publish(every: 12, on: .main, in: .common).autoconnect()) { _ in
                    burnInOffset = CGSize(
                        width: CGFloat.random(in: -8...8),
                        height: CGFloat.random(in: -8...8)
                    )
                }
            } else {
                GeometryReader { previewGeo in
                    CameraPreviewLayer(session: camera.session)
                        .ignoresSafeArea()
                        .gesture(
                            MagnificationGesture()
                                .onChanged { scale in
                                    camera.setZoom(pinchStartZoom * scale)
                                }
                                .onEnded { _ in
                                    pinchStartZoom = camera.zoomFactor
                                }
                        )
                        .onTapGesture(coordinateSpace: .local) { loc in
                            let nx = max(0, min(1, loc.x / max(1, previewGeo.size.width)))
                            let ny = max(0, min(1, loc.y / max(1, previewGeo.size.height)))
                            camera.focusAt(normalizedPoint: CGPoint(x: ny, y: 1.0 - nx))
                            focusPoint = loc
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(900))
                                if focusPoint == loc { focusPoint = nil }
                            }
                        }

                    if let fp = focusPoint {
                        Rectangle()
                            .stroke(Color.yellow, lineWidth: 2)
                            .frame(width: 64, height: 64)
                            .position(fp)
                            .allowsHitTesting(false)
                    }
                }
                .ignoresSafeArea()

                if showGridGuides {
                    GeometryReader { geo in
                        let w = geo.size.width
                        let h = geo.size.height
                        let levelOk = abs(horizon.rollDeg) <= 1.5
                        Path { p in
                            p.move(to: CGPoint(x: w / 3, y: 0)); p.addLine(to: CGPoint(x: w / 3, y: h))
                            p.move(to: CGPoint(x: 2 * w / 3, y: 0)); p.addLine(to: CGPoint(x: 2 * w / 3, y: h))
                            p.move(to: CGPoint(x: 0, y: h / 3)); p.addLine(to: CGPoint(x: w, y: h / 3))
                            p.move(to: CGPoint(x: 0, y: 2 * h / 3)); p.addLine(to: CGPoint(x: w, y: 2 * h / 3))
                        }
                        .stroke(.yellow.opacity(0.45), lineWidth: 1)

                        // 80% Safe Title margin (Zebra/Broadcast guide)
                        Rectangle()
                            .stroke(.cyan.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .frame(width: w * 0.8, height: h * 0.8)
                            .position(x: w / 2, y: h / 2)

                        // 90% Safe Action margin
                        Rectangle()
                            .stroke(.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                            .frame(width: w * 0.9, height: h * 0.9)
                            .position(x: w / 2, y: h / 2)

                        // Live Gyroscope Horizon Level
                        ZStack {
                            Capsule()
                                .fill(levelOk ? Color.green : Color.orange)
                                .frame(width: 92, height: 3)
                                .rotationEffect(.degrees(-horizon.rollDeg))
                            Text(String(format: "%.1f°", horizon.rollDeg))
                                .font(.caption2.monospaced().bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.black.opacity(0.65))
                                .foregroundStyle(levelOk ? .green : .orange)
                                .clipShape(Capsule())
                                .offset(y: 16)
                        }
                        .position(x: w / 2, y: h / 2)
                    }
                    .allowsHitTesting(false)
                    .onAppear { horizon.start() }
                    .onDisappear { horizon.stop() }
                }

                VStack {
                    HStack(spacing: 8) {
                        Text(camera.tallyState.rawValue)
                            .font(.caption.bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(tallyColor)
                            .foregroundStyle(.white)
                            .clipShape(Capsule())

                        Text("CFR \(camera.targetFPS)fps")
                        Text("\(Int(camera.estimatedTempC))°C")
                        Text("\(Int(camera.batteryPercent))%")
                        // Live Microphone VU-bar
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.2)).frame(width: 34, height: 6)
                            Capsule()
                                .fill(camera.audioLevelPct > 85 ? Color.red : camera.audioLevelPct > 60 ? Color.yellow : Color.green)
                                .frame(width: max(2, 34 * CGFloat(camera.audioLevelPct / 100.0)), height: 6)
                        }
                        if camera.isStreaming {
                            Text("SRT \(camera.srtBytesSent / 1024)KB")
                                .foregroundStyle(.cyan)
                        }
                        if camera.isRecording {
                            Text("REC")
                                .foregroundStyle(.red)
                                .bold()
                        }
                        Spacer(minLength: 4)
                        Text(ws.isConnected ? "WS OK (\(Int(ws.measuredRttMs))ms)" : ws.lastStatus)
                            .foregroundStyle(ws.isConnected ? .green : .orange)
                    }
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .padding(10)
                    .background(.black.opacity(0.62))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 12)
                    .padding(.top, 8)

                    if let err = camera.permissionError {
                        Text(err)
                            .font(.caption.bold())
                            .padding(8)
                            .background(.red.opacity(0.85))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    if let recSummary = camera.lastRecordingSummary {
                        Text("fMP4: \(recSummary)")
                            .font(.caption2.monospaced())
                            .padding(6)
                            .background(.black.opacity(0.65))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }

                    Spacer()

                    if showMiniConsole {
                        VStack(spacing: 6) {
                            HStack(spacing: 6) {
                                ForEach(1...4, id: \.self) { camSlot in
                                    AdaptiveToolbarButton(title: "КАМ \(camSlot)", tint: camSlot == ws.slot ? .red.opacity(0.85) : .black.opacity(0.8)) {
                                        ws.sendQuickCommand(type: "scene.switch", payload: ["scene_id": "cam\(camSlot)_main", "transition": "CUT", "dur_ms": 0])
                                    }
                                }
                            }
                            HStack(spacing: 6) {
                                AdaptiveToolbarButton(title: "+1 ГОЛ (\(miniHomeScore))", tint: .green.opacity(0.85)) {
                                    miniHomeScore += 1
                                    ws.sendQuickCommand(type: "score.update", payload: ["home_score": miniHomeScore])
                                }
                                AdaptiveToolbarButton(title: "+1 ФОЛ (\(miniHomeFouls))", tint: .orange.opacity(0.85)) {
                                    miniHomeFouls += 1
                                    ws.sendQuickCommand(type: "score.update", payload: ["home_fouls": miniHomeFouls])
                                }
                                AdaptiveToolbarButton(title: "ПОВТОР 12с", tint: .purple.opacity(0.85)) {
                                    ws.sendQuickCommand(type: "replay.trigger", payload: ["slot": ws.slot, "window_sec": 12, "aspect": "16:9", "tag": "HIGHLIGHT"])
                                }
                            }
                        }
                        .padding(8)
                        .background(.black.opacity(0.65))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 10)
                    }

                    // Lens zoom pills + Camera Flip + Native Mini-Console toggle
                    HStack(spacing: 8) {
                        ForEach([1.0, 2.0, 3.0], id: \.self) { z in
                            let selected = abs(Double(camera.zoomFactor) - z) < 0.25
                            Button(String(format: "%.0f×", z)) {
                                camera.setZoom(CGFloat(z))
                                pinchStartZoom = CGFloat(z)
                            }
                            .font(.caption2.bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(selected ? Color.yellow : Color.black.opacity(0.65))
                            .foregroundStyle(selected ? .black : .white)
                            .clipShape(Capsule())
                        }
                        Button {
                            camera.switchCameraPosition()
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath.camera")
                                .font(.caption.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.black.opacity(0.65))
                                .foregroundStyle(.white)
                                .clipShape(Capsule())
                        }
                        Button(showMiniConsole ? "✕ Мини" : "⚡ Мини") {
                            showMiniConsole.toggle()
                        }
                        .font(.caption2.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(showMiniConsole ? Color.green : Color.black.opacity(0.65))
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                    }
                    .padding(.bottom, 4)

                    GeometryReader { barGeo in
                        let isLandscape = barGeo.size.width > 560
                        let columns = Array(
                            repeating: GridItem(.flexible(), spacing: 6),
                            count: isLandscape ? 8 : 4
                        )
                        LazyVGrid(columns: columns, spacing: 6) {
                            AdaptiveToolbarButton(
                                title: camera.isStreaming ? "Стоп SRT" : "SRT Live",
                                tint: camera.isStreaming ? .red.opacity(0.85) : .blue.opacity(0.85)
                            ) {
                                if camera.isStreaming {
                                    camera.stopStreaming()
                                } else {
                                    let profile: VideoCodecProfile = useHevc ? .hevc1080p60 : .h2641080p60
                                    camera.startStreaming(
                                        host: ws.serverHost,
                                        port: srtPort,
                                        slot: ws.slot,
                                        passphrase: srtPassphrase,
                                        profile: profile
                                    )
                                }
                            }
                            AdaptiveToolbarButton(
                                title: camera.isRecording ? "Стоп REC" : "REC fMP4",
                                tint: camera.isRecording ? .red.opacity(0.85) : .black.opacity(0.75)
                            ) {
                                if camera.isRecording { camera.stopRecording() }
                                else { camera.startRecording(matchId: camera.currentMatchId) }
                            }
                            AdaptiveToolbarButton(
                                title: "AE/AF: \(camera.isAeAfLocked ? "ВКЛ" : "ВЫКЛ")"
                            ) {
                                camera.toggleExposureFocusLock()
                            }
                            AdaptiveToolbarButton(title: "OLED") {
                                camera.setOledLockMode(true)
                            }
                            AdaptiveToolbarButton(
                                title: "🎛 Пульт",
                                tint: .blue.opacity(0.85)
                            ) {
                                showStudioSheet = true
                            }
                            AdaptiveToolbarButton(title: showGridGuides ? "Сетка: ВКЛ" : "Сетка") {
                                showGridGuides.toggle()
                            }
                            AdaptiveToolbarButton(title: "Настройки") {
                                showConnectSheet = true
                            }
                            AdaptiveToolbarButton(title: ws.isConnected ? "Откл. WS" : "Подкл. WS") {
                                if ws.isConnected { ws.disconnect() }
                                else if ws.token.isEmpty { showConnectSheet = true }
                                else { ws.connect() }
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                    .frame(height: 86)
                    .padding(.bottom, 10)
                }
            }
        }
        .onAppear {
            camera.requestAndStart(fps: 60)
            if !ws.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !ws.isConnected {
                ws.connect()
            }
        }
        .sheet(isPresented: $showStudioSheet) {
            StudioSheetView(
                serverHost: ws.serverHost,
                port: ws.port,
                useTls: ws.useTls,
                token: ws.token
            )
        }
        .sheet(isPresented: $showConnectSheet) {
            NavigationStack {
                Form {
                    Section("Control Plane (MixCam Control v0.1)") {
                        TextField("IP ПК / пульта", text: $ws.serverHost)
                            .keyboardType(.URL)
                        TextField("Порт (8443 WSS / 8080 WS)", value: $ws.port, format: .number)
                            .keyboardType(.numberPad)
                        Stepper("Слот камеры: \(ws.slot)", value: $ws.slot, in: 1...9)
                        Toggle("Использовать TLS (wss://)", isOn: $ws.useTls)
                        SecureField("Токен / JWT из QR-инвайта", text: $ws.token)
                    }
                    Section("SRT Поток (MediaMTX)") {
                        TextField("SRT Порт (8890)", value: $srtPort, format: .number)
                            .keyboardType(.numberPad)
                        SecureField("SRT Пароль (publish pass)", text: $srtPassphrase)
                        Toggle("Использовать HEVC (H.265)", isOn: $useHevc)
                    }
                    Section {
                        Button("📷 Сканировать QR-инвайт") {
                            showQrScanner = true
                        }
                        Button("Подключиться") {
                            showConnectSheet = false
                            ws.connect()
                        }
                    }
                }
                .sheet(isPresented: $showQrScanner) {
                    QrScannerSheet { code in
                        if let comps = URLComponents(string: code),
                           let items = comps.queryItems {
                            if let h = items.first(where: { $0.name == "host" })?.value { ws.serverHost = h }
                            if let p = items.first(where: { $0.name == "port" })?.value, let pi = Int(p) { ws.port = pi }
                            if let s = items.first(where: { $0.name == "slot" })?.value, let si = Int(s) { ws.slot = si }
                            if let t = items.first(where: { $0.name == "token" })?.value { ws.token = t }
                        } else {
                            ws.token = code
                        }
                        ws.saveSettings()
                    }
                }
                .navigationTitle("Подключение MixStudio")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть") { showConnectSheet = false }
                    }
                }
            }
        }
    }
}
