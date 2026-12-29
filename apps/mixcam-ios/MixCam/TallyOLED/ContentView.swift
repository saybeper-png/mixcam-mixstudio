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

private enum Haptics {
    @MainActor static func tap() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
    @MainActor static func heavy() {
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
    }
}

private func fmtDuration(_ sec: Int) -> String {
    let s = max(0, sec)
    let h = s / 3600
    let m = (s % 3600) / 60
    let r = s % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, r) }
    return String(format: "%02d:%02d", m, r)
}

private struct MixCamPluginProfile: Identifiable {
    let id: String
    let name: String
    let heroLabel: String
    let windowSec: Int
    let tag: String
    let addsScore: Bool

    static let all: [MixCamPluginProfile] = [
        .init(id: "futsal", name: "⚽ Футзал", heroLabel: "ГОЛ+12с", windowSec: 12, tag: "GOAL", addsScore: true),
        .init(id: "football", name: "⚽ Футбол", heroLabel: "ГОЛ+12с", windowSec: 12, tag: "GOAL", addsScore: true),
        .init(id: "basketball", name: "🏀 Баскетбол", heroLabel: "ДАНК+10с", windowSec: 10, tag: "HIGHLIGHT", addsScore: true),
        .init(id: "volleyball", name: "🏐 Волейбол", heroLabel: "РОЗ.+10с", windowSec: 10, tag: "RALLY", addsScore: true),
        .init(id: "table_tennis", name: "🏓 Наст. теннис", heroLabel: "ОЧКО+8с", windowSec: 8, tag: "POINT", addsScore: true),
        .init(id: "tennis", name: "🎾 Б. теннис", heroLabel: "ЭЙС+10с", windowSec: 10, tag: "ACE", addsScore: true),
        .init(id: "chess", name: "♟ Шахматы 50", heroLabel: "ЗЕВОК+12с", windowSec: 12, tag: "BLUNDER", addsScore: false),
        .init(id: "checkers", name: "⛀ Шашки 50", heroLabel: "УДАР+10с", windowSec: 10, tag: "CAPTURE", addsScore: false),
        .init(id: "go", name: "⚫⚪ Го 50", heroLabel: "КО+12с", windowSec: 12, tag: "KO_FIGHT", addsScore: false)
    ]
}

private struct ProHudButton: View {
    let icon: String
    let title: String
    var activeColor: Color? = nil
    var foreground: Color = .white
    var compact: Bool = false
    var minHeight: CGFloat = 42
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if compact {
                    HStack(spacing: 3) {
                        Image(systemName: icon)
                            .font(.system(size: 10, weight: .bold))
                        Text(title)
                            .font(.system(size: 9.5, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.55)
                    }
                    .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 28)
                    .padding(.horizontal, 4)
                    .background {
                        if let activeColor {
                            Capsule().fill(activeColor)
                        } else {
                            Capsule().fill(.ultraThinMaterial)
                        }
                    }
                    .overlay(
                        Capsule()
                            .stroke(.white.opacity(activeColor == nil ? 0.18 : 0.35), lineWidth: 1)
                    )
                } else {
                    VStack(spacing: 2) {
                        Image(systemName: icon)
                            .font(.system(size: 13, weight: .semibold))
                        Text(title)
                            .font(.system(size: 10, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    .frame(maxWidth: .infinity, minHeight: minHeight)
                    .padding(.horizontal, 4)
                    .background {
                        if let activeColor {
                            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(activeColor)
                        } else {
                            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.ultraThinMaterial)
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(.white.opacity(activeColor == nil ? 0.18 : 0.35), lineWidth: 1)
                    )
                }
            }
            .foregroundStyle(foreground)
        }
        .buttonStyle(.plain)
    }
}

struct ContentView: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @EnvironmentObject var camera: CameraManager
    @EnvironmentObject var ws: ControlWebSocketClient
    @State private var showConnectSheet = false
    @State private var showStudioSheet = false
    @State private var showRecordingsSheet = false
    @State private var showInstantReplaySheet = false
    @AppStorage("mixcam_outgest_preset") private var outgestPreset: String = "youtube"
    @AppStorage("mixcam_outgest_url") private var outgestCustomUrl: String = ""
    @AppStorage("mixcam_outgest_key") private var outgestKey: String = ""
    @State private var showQrScanner = false
    @State private var showGridGuides = false
    @State private var showMiniConsole = false
    @AppStorage("mixcam_app_mode") private var appMode: String = "hybrid"
    @AppStorage("mixcam_mixer_fps") private var mixerFps: Int = 60
    @AppStorage("mixcam_simple_operator") private var simpleOperatorMode: Bool = false
    @AppStorage("mixcam_active_plugin") private var activePluginId: String = "futsal"
    private var activePlugin: MixCamPluginProfile {
        MixCamPluginProfile.all.first { $0.id == activePluginId } ?? MixCamPluginProfile.all[0]
    }
    @State private var shotClockSec: Int = 24
    @State private var shotClockRunning: Bool = false
    @State private var serveIsHome: Bool = true
    @State private var boardSummaries: [(id: String, evalCp: Double, autoPgm: Bool, clockSec: Int)] = []
    @State private var showManualWheel = false
    @State private var manualParam: String = "ev"
    @State private var manualEv: Double = 0.0
    @State private var manualWb: Double = 5200.0
    @State private var manualFocus: Double = 50.0
    @State private var manualIso: Double = 400.0
    @State private var manualShutter: Int32 = 120
    @State private var showChatOverlay = false
    @State private var showZebraGuides = false
    @State private var showHistogram = false
    @State private var showArcControls = false
    @State private var showCamTools = false
    @State private var showVirtualCams = false
    @State private var activeVirtualCam: String = "wide"
    @State private var vcamScale: CGFloat = 1.0
    @State private var vcamPanX: CGFloat = 0.0
    @State private var lumaBins: [Double] = Array(repeating: 0.0, count: 20)
    @State private var showNetGraph = false
    @State private var bitrateHistory: [Double] = []
    @State private var rttHistory: [Double] = []
    @State private var goalFlash = false
    @State private var showAiFraming = false
    @State private var aiFrameState = AutoFrameState(centerX: 0.5, centerY: 0.5, targetZoom: 1.0, ballSpeed: 0.0, modeLabel: "ШИРОКИЙ")
    private let aiController = AutoFramingController()
    @State private var intercomStatusText: String?
    @State private var hudToastText: String?
    @State private var suppressTapUntil: Date = .distantPast
    @State private var hudHidden = false
    @State private var latestVersionText: String?
    @State private var latestDownloadUrl: URL?
    @StateObject private var bonjour = BonjourDiscovery()
    @StateObject private var localHub = LocalHubServer()
    @StateObject private var liveKit = LiveKitIntercomClient()
    @State private var focusPoint: CGPoint?
    @State private var pinchStartZoom: CGFloat = 1.0
    @State private var miniTransition: String = "CUT"
    @State private var recPulse = false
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
                    if showChatOverlay && !ws.chatOverlayMessages.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(ws.chatOverlayMessages, id: \.self) { msg in
                                Text(msg)
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                    }

                    if let ht = hudToastText {
                        Text(ht)
                            .font(.caption2.bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.75), in: Capsule())
                            .foregroundStyle(.yellow)
                    }

                    if let ist = intercomStatusText {
                        Text(ist)
                            .font(.caption2.bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.75), in: Capsule())
                            .foregroundStyle(.green)
                    }

                    if showZebraGuides {
                        Text("ZEBRA + PEAKING ON · ISO \(Int(manualIso)) · 1/\(manualShutter) · \(Int(manualWb))K")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: Capsule())
                            .allowsHitTesting(false)
                    }

                    // Compact Larix-style Network Sparkline Card (tap Mbps / RTT in telemetry bar)
                    if showNetGraph {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(String(format: "BITRATE %.1f Mbps", camera.currentBitrateMbps))
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.cyan)
                                HStack(alignment: .bottom, spacing: 2) {
                                    ForEach(Array(bitrateHistory.suffix(15).enumerated()), id: \.offset) { _, val in
                                        RoundedRectangle(cornerRadius: 1.5)
                                            .fill(Color.cyan.opacity(0.85))
                                            .frame(width: 5, height: max(3, min(26, CGFloat(val / 10.0) * 26)))
                                    }
                                }
                                .frame(height: 26, alignment: .bottom)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text("RTT \(Int(ws.measuredRttMs)) ms · \(camera.thermalLabel)")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(ws.measuredRttMs > 100 ? .red : .green)
                                HStack(alignment: .bottom, spacing: 2) {
                                    ForEach(Array(rttHistory.suffix(15).enumerated()), id: \.offset) { _, val in
                                        RoundedRectangle(cornerRadius: 1.5)
                                            .fill(val > 100 ? Color.red : (val > 40 ? Color.yellow : Color.green))
                                            .frame(width: 5, height: max(3, min(26, CGFloat(val / 150.0) * 26)))
                                    }
                                }
                                .frame(height: 26, alignment: .bottom)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.2), lineWidth: 1))
                    }

                    // Compact Blackmagic-style Live Luminance Histogram (toggle via HIST pill)
                    if showHistogram {
                        HStack {
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("HIST")
                                    .font(.system(size: 8, weight: .black, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.8))
                                HStack(alignment: .bottom, spacing: 1.5) {
                                    ForEach(Array(lumaBins.enumerated()), id: \.offset) { idx, val in
                                        RoundedRectangle(cornerRadius: 1)
                                            .fill(idx >= 18 ? Color.yellow : (idx <= 1 ? Color.cyan : Color.white.opacity(0.88)))
                                            .frame(width: 3.5, height: max(2, CGFloat(val) * 30))
                                    }
                                }
                                .frame(height: 30, alignment: .bottom)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .padding(.trailing, verticalSizeClass == .compact ? 82 : 12)
                        }
                        .allowsHitTesting(false)
                    }

                    if showAiFraming {
                        let srcTag = camera.aiDetectedCount > 0 ? "\(camera.aiTrackingSource):\(camera.aiDetectedCount)" : "демо"
                        Text(String(format: "AI PTZ · %.1f× · %@ · %@ (v=%.2f)", aiFrameState.targetZoom, aiFrameState.modeLabel, srcTag, aiFrameState.ballSpeed))
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.9), in: Capsule())
                            .allowsHitTesting(false)
                    }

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
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 36)
                                .onEnded { value in
                                    if abs(value.translation.height) > abs(value.translation.width) * 1.4 {
                                        if value.translation.height < -44 {
                                            Haptics.tap()
                                            withAnimation(.snappy(duration: 0.25)) {
                                                if hudHidden {
                                                    hudHidden = false
                                                } else if !showMiniConsole {
                                                    showMiniConsole = true
                                                } else {
                                                    showManualWheel = true
                                                }
                                            }
                                        } else if value.translation.height > 44 {
                                            Haptics.tap()
                                            withAnimation(.snappy(duration: 0.25)) {
                                                if showManualWheel {
                                                    showManualWheel = false
                                                } else if showMiniConsole {
                                                    showMiniConsole = false
                                                } else {
                                                    hudHidden = true
                                                }
                                            }
                                        }
                                    }
                                }
                        )
                        .onTapGesture(count: 2) {
                            Haptics.tap()
                            camera.setZoom(1.0)
                            pinchStartZoom = 1.0
                            withAnimation(.spring(duration: 0.3)) {
                                activeVirtualCam = "wide"
                                vcamScale = 1.0
                                vcamPanX = 0
                            }
                        }
                        .onTapGesture(coordinateSpace: .local) { loc in
                            if hudHidden {
                                withAnimation(.easeOut(duration: 0.2)) { hudHidden = false }
                                return
                            }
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
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.yellow, lineWidth: 2)
                            .frame(width: 64, height: 64)
                            .position(fp)
                            .allowsHitTesting(false)
                    }
                    if showZebraGuides, let scopeImg = camera.scopeOverlayImage {
                        Image(uiImage: scopeImg)
                            .resizable()
                            .scaledToFill()
                            .opacity(0.85)
                            .allowsHitTesting(false)
                    }
                    if showAiFraming {
                        GeometryReader { geo in
                            let fw = geo.size.width / CGFloat(aiFrameState.targetZoom)
                            let fh = geo.size.height / CGFloat(aiFrameState.targetZoom)
                            let cx = max(fw / 2, min(geo.size.width - fw / 2, geo.size.width * CGFloat(aiFrameState.centerX)))
                            let cy = max(fh / 2, min(geo.size.height - fh / 2, geo.size.height * CGFloat(aiFrameState.centerY)))
                            ZStack {
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.green.opacity(0.88), style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                                    .frame(width: fw, height: fh)
                                    .position(x: cx, y: cy)
                                Circle()
                                    .fill(Color.yellow)
                                    .frame(width: 10, height: 10)
                                    .position(x: geo.size.width * CGFloat(aiFrameState.centerX), y: geo.size.height * CGFloat(aiFrameState.centerY))
                            }
                            .task {
                                aiController.reset()
                                while !Task.isCancelled && showAiFraming {
                                    if camera.aiDetectedCount == 0 {
                                        aiFrameState = aiController.stepDemo(dt: 0.08)
                                    }
                                    try? await Task.sleep(for: .milliseconds(80))
                                }
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
                .scaleEffect(vcamScale)
                .offset(x: vcamPanX)
                .clipped()
                .ignoresSafeArea()

                // Full-screen Tally border (visible peripherally on PGM/PVW)
                if camera.tallyState != .off {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(tallyColor, lineWidth: camera.tallyState == .pgm ? 5 : 4)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }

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

                        Rectangle()
                            .stroke(.cyan.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .frame(width: w * 0.8, height: h * 0.8)
                            .position(x: w / 2, y: h / 2)

                        Rectangle()
                            .stroke(.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                            .frame(width: w * 0.9, height: h * 0.9)
                            .position(x: w / 2, y: h / 2)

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

                VStack(spacing: 6) {
                    // Top Glass Telemetry Bar
                    HStack(spacing: 7) {
                        Text(camera.tallyState.rawValue)
                            .font(.system(size: 11, weight: .black))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(tallyColor)
                            .foregroundStyle(.white)
                            .clipShape(Capsule())

                        Text("\(camera.targetFPS)p")
                        Text("\(Int(camera.estimatedTempC))°C")
                            .foregroundStyle(camera.estimatedTempC >= 44 ? .red : (camera.estimatedTempC >= 40 ? .yellow : .white))
                        Text("CPU \(Int(camera.cpuUsagePercent))%")
                            .foregroundStyle(camera.cpuUsagePercent >= 85 ? .red : (camera.cpuUsagePercent >= 65 ? .yellow : .white.opacity(0.9)))
                        if camera.batteryPercent <= 20 || showMiniConsole || showManualWheel {
                            Text("\(Int(camera.batteryPercent))%")
                                .foregroundStyle(camera.batteryPercent <= 20 ? .red : .white)
                        }
                        if camera.isStreaming {
                            Button {
                                Haptics.tap()
                                withAnimation(.easeOut(duration: 0.2)) { showNetGraph.toggle() }
                            } label: {
                                Text(String(format: "%.1fM", camera.currentBitrateMbps))
                                    .foregroundStyle(.cyan)
                                    .underline(showNetGraph)
                            }
                            .buttonStyle(.plain)
                        }
                        if ws.isConnected && ws.measuredRttMs > 0 {
                            let rtt = Int(ws.measuredRttMs)
                            Button {
                                Haptics.tap()
                                withAnimation(.easeOut(duration: 0.2)) { showNetGraph.toggle() }
                            } label: {
                                Text("\(rtt)ms")
                                    .foregroundStyle(rtt < 40 ? .green : (rtt < 100 ? .yellow : .red))
                            }
                            .buttonStyle(.plain)
                        }
                        if camera.thermalAutoThrottled {
                            Text("🔥30p")
                                .font(.system(size: 9.5, weight: .black))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.9), in: Capsule())
                                .foregroundStyle(.black)
                        }
                        // Live Microphone VU-bar with Peak Hold marker
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.22)).frame(width: 38, height: 6)
                            Capsule()
                                .fill(camera.audioLevelPct > 85 ? Color.red : camera.audioLevelPct > 60 ? Color.yellow : Color.green)
                                .frame(width: max(2, 38 * CGFloat(camera.audioLevelPct / 100.0)), height: 6)
                            Rectangle()
                                .fill(camera.audioPeakPct >= 90 ? Color.red : Color.white.opacity(0.9))
                                .frame(width: 2, height: 8)
                                .offset(x: min(36, 38 * CGFloat(camera.audioPeakPct / 100.0)))
                        }
                        if camera.isRecording {
                            HStack(spacing: 3) {
                                Circle()
                                    .fill(.red)
                                    .frame(width: 8, height: 8)
                                    .opacity(recPulse ? 0.35 : 1.0)
                                    .onAppear {
                                        withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                                            recPulse = true
                                        }
                                    }
                                    .onDisappear { recPulse = false }
                                Text(fmtDuration(camera.recordingElapsedSec))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.6), in: Capsule())
                        }
                        Spacer(minLength: 4)
                        if liveKit.isConnected {
                            Button {
                                Haptics.tap()
                                Task {
                                    await liveKit.setMicEnabled(!liveKit.isMicEnabled)
                                    intercomStatusText = liveKit.isMicEnabled ? "Интерком: микрофон ВКЛ" : "Интерком: микрофон MUTE"
                                    try? await Task.sleep(for: .seconds(2))
                                    intercomStatusText = nil
                                }
                            } label: {
                                Text(liveKit.isMicEnabled ? "ON AIR" : "MUTE")
                                    .font(.system(size: 8.5, weight: .black))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(liveKit.isMicEnabled ? Color.green : Color.orange.opacity(0.9), in: Capsule())
                                    .foregroundStyle(.black)
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            Haptics.tap()
                            Task {
                                if liveKit.isConnected {
                                    await liveKit.disconnect()
                                } else {
                                    await liveKit.connect(
                                        serverHost: ws.serverHost,
                                        port: ws.port,
                                        useTls: ws.useTls,
                                        authToken: ws.token,
                                        roomName: "mixcam",
                                        identity: "cam\(ws.slot)"
                                    )
                                }
                                intercomStatusText = liveKit.statusMessage
                                try? await Task.sleep(for: .seconds(3))
                                intercomStatusText = nil
                            }
                        } label: {
                            Image(systemName: liveKit.isConnected ? "mic.fill" : "mic")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(liveKit.isConnected ? .green : .white.opacity(0.85))
                        }
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) { showChatOverlay.toggle() }
                        } label: {
                            Image(systemName: showChatOverlay ? "bubble.left.fill" : "bubble.left")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(showChatOverlay ? .cyan : .white.opacity(0.85))
                        }
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) { hudHidden.toggle() }
                        } label: {
                            Image(systemName: hudHidden ? "eye.slash.fill" : "eye.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        Image(systemName: ws.isConnected ? "wifi" : "wifi.slash")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(ws.isConnected ? .green : .orange)
                    }
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(.white.opacity(0.16), lineWidth: 1)
                    )
                    .padding(.horizontal, verticalSizeClass == .compact ? 78 : 10)
                    .padding(.top, 6)

                    if showChatOverlay && !ws.chatOverlayMessages.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(ws.chatOverlayMessages, id: \.self) { msg in
                                Text(msg)
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                    }

                    if let ht = hudToastText {
                        Text(ht)
                            .font(.caption2.bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.75), in: Capsule())
                            .foregroundStyle(.yellow)
                    }

                    if let ist = intercomStatusText {
                        Text(ist)
                            .font(.caption2.bold())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.75), in: Capsule())
                            .foregroundStyle(.green)
                    }

                    if showZebraGuides {
                        Text("ZEBRA + PEAKING ON · ISO \(Int(manualIso)) · 1/\(manualShutter) · \(Int(manualWb))K")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: Capsule())
                            .allowsHitTesting(false)
                    }

                    // Compact Larix-style Network Sparkline Card (tap Mbps / RTT in telemetry bar)
                    if showNetGraph {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(String(format: "BITRATE %.1f Mbps", camera.currentBitrateMbps))
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.cyan)
                                HStack(alignment: .bottom, spacing: 2) {
                                    ForEach(Array(bitrateHistory.suffix(15).enumerated()), id: \.offset) { _, val in
                                        RoundedRectangle(cornerRadius: 1.5)
                                            .fill(Color.cyan.opacity(0.85))
                                            .frame(width: 5, height: max(3, min(26, CGFloat(val / 10.0) * 26)))
                                    }
                                }
                                .frame(height: 26, alignment: .bottom)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text("RTT \(Int(ws.measuredRttMs)) ms · \(camera.thermalLabel)")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(ws.measuredRttMs > 100 ? .red : .green)
                                HStack(alignment: .bottom, spacing: 2) {
                                    ForEach(Array(rttHistory.suffix(15).enumerated()), id: \.offset) { _, val in
                                        RoundedRectangle(cornerRadius: 1.5)
                                            .fill(val > 100 ? Color.red : (val > 40 ? Color.yellow : Color.green))
                                            .frame(width: 5, height: max(3, min(26, CGFloat(val / 150.0) * 26)))
                                    }
                                }
                                .frame(height: 26, alignment: .bottom)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.2), lineWidth: 1))
                    }

                    // Compact Blackmagic-style Live Luminance Histogram (toggle via HIST pill)
                    if showHistogram {
                        HStack {
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("HIST")
                                    .font(.system(size: 8, weight: .black, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.8))
                                HStack(alignment: .bottom, spacing: 1.5) {
                                    ForEach(Array(lumaBins.enumerated()), id: \.offset) { idx, val in
                                        RoundedRectangle(cornerRadius: 1)
                                            .fill(idx >= 18 ? Color.yellow : (idx <= 1 ? Color.cyan : Color.white.opacity(0.88)))
                                            .frame(width: 3.5, height: max(2, CGFloat(val) * 30))
                                    }
                                }
                                .frame(height: 30, alignment: .bottom)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .padding(.trailing, verticalSizeClass == .compact ? 82 : 12)
                        }
                        .allowsHitTesting(false)
                    }

                    if showAiFraming {
                        let srcTag = camera.aiDetectedCount > 0 ? "\(camera.aiTrackingSource):\(camera.aiDetectedCount)" : "демо"
                        Text(String(format: "AI PTZ · %.1f× · %@ · %@ (v=%.2f)", aiFrameState.targetZoom, aiFrameState.modeLabel, srcTag, aiFrameState.ballSpeed))
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.9), in: Capsule())
                            .allowsHitTesting(false)
                    }

                    if let cue = camera.activeCueText {
                        Text("РЕЖИССЁР: \(cue)")
                            .font(.caption.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(.yellow.opacity(0.92))
                            .foregroundStyle(.black)
                            .clipShape(Capsule())
                    }

                    if let err = camera.permissionError {
                        Text(err)
                            .font(.caption.bold())
                            .padding(8)
                            .background(.red.opacity(0.85))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    if !hudHidden {
                        if let recSummary = camera.lastRecordingSummary {
                            Button {
                                Haptics.tap()
                                showRecordingsSheet = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                    Text("\(recSummary) · Открыть →")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().stroke(.green.opacity(0.55), lineWidth: 1))
                            }
                        }

                        Spacer()

                        if showMiniConsole || appMode == "console" {
                            VStack(spacing: 6) {
                                // Honest connection, Phone-as-Host & Recordings header
                                HStack(spacing: 6) {
                                    Button {
                                        if !ws.isConnected && !localHub.isRunning { showConnectSheet = true }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Circle()
                                                .fill(localHub.isRunning ? Color.cyan : (ws.isConnected ? Color.green : Color.orange))
                                                .frame(width: 7, height: 7)
                                            Text(localHub.isRunning ? "ХОСТ · \(localHub.localIp):\(localHub.port)" : (ws.isConnected ? "Онлайн · \(ws.serverHost)" : "Автономно"))
                                                .font(.system(size: 10, weight: .bold))
                                                .lineLimit(1)
                                        }
                                        .foregroundStyle(localHub.isRunning ? .cyan : (ws.isConnected ? .green : .orange))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(.black.opacity(0.55), in: Capsule())
                                    }
                                    Spacer()
                                    Button {
                                        Haptics.tap()
                                        if localHub.isRunning {
                                            localHub.stop()
                                        } else {
                                            localHub.start(port: 8080)
                                        }
                                    } label: {
                                        Label(localHub.isRunning ? "Хост ВКЛ" : "Хост без ПК", systemImage: localHub.isRunning ? "antenna.radiowaves.left.and.right" : "iphone.radiowaves.left.and.right")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(localHub.isRunning ? .black : .cyan)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3)
                                            .background(localHub.isRunning ? Color.cyan : Color.black.opacity(0.55), in: Capsule())
                                    }
                                    if localHub.isRunning {
                                        Button {
                                            Haptics.tap()
                                            let nextFps = (mixerFps == 60) ? 30 : 60
                                            mixerFps = nextFps
                                            localHub.mixer.setTargetFps(nextFps)
                                        } label: {
                                            Text("1080p\(mixerFps) ⇄")
                                                .font(.system(size: 9, weight: .black))
                                                .foregroundStyle(.black)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 3)
                                                .background(mixerFps == 60 ? Color.green : Color.yellow, in: Capsule())
                                        }
                                    }
                                    Button {
                                        Haptics.tap()
                                        showInstantReplaySheet = true
                                    } label: {
                                        Label("Повтор", systemImage: "arrow.counterclockwise.circle.fill")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.purple)
                                    }
                                    Button {
                                        Haptics.tap()
                                        showRecordingsSheet = true
                                    } label: {
                                        Label("Записи", systemImage: "folder.fill")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.white.opacity(0.9))
                                    }
                                }

                                // Row 1: Live Preview Thumbnail Cards K1..K4 + CUT/MIX
                                HStack(spacing: 6) {
                                    ForEach(1...4, id: \.self) { camSlot in
                                        let isPgm = camSlot == (localHub.isRunning ? localHub.pgmSlot : ws.slot)
                                        let isPvw = localHub.isRunning && camSlot == localHub.pvwSlot && !isPgm
                                        let isOnline = localHub.isSlotOnline(camSlot)
                                        Button {
                                            Haptics.tap()
                                            let dur = miniTransition == "MIX" ? 500 : 0
                                            let payload: [String: Any] = ["scene_id": "cam\(camSlot)_main", "transition": miniTransition, "dur_ms": dur]
                                            localHub.applyLocalCommand(type: "scene.switch", payload: payload)
                                            ws.sendQuickCommand(type: "scene.switch", payload: payload)
                                        } label: {
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .fill(Color.black.opacity(0.75))
                                                if let img = localHub.previewImages[camSlot] {
                                                    Image(uiImage: img)
                                                        .resizable()
                                                        .scaledToFill()
                                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                } else {
                                                    Image(systemName: "video.slash")
                                                        .font(.system(size: 12))
                                                        .foregroundStyle(.white.opacity(0.35))
                                                }
                                                VStack {
                                                    HStack(spacing: 3) {
                                                        Circle()
                                                            .fill(isOnline ? Color.green : Color.gray.opacity(0.6))
                                                            .frame(width: 5, height: 5)
                                                        Text("К\(camSlot)")
                                                            .font(.system(size: 9.5, weight: .black))
                                                            .foregroundStyle(.white)
                                                        Spacer()
                                                        if isPgm {
                                                            Text("PGM")
                                                                .font(.system(size: 7.5, weight: .black))
                                                                .foregroundStyle(.white)
                                                                .padding(.horizontal, 3)
                                                                .background(Color.red, in: Capsule())
                                                        } else if isPvw {
                                                            Text("PVW")
                                                                .font(.system(size: 7.5, weight: .black))
                                                                .foregroundStyle(.black)
                                                                .padding(.horizontal, 3)
                                                                .background(Color.green, in: Capsule())
                                                        }
                                                    }
                                                    .padding(.horizontal, 4)
                                                    .padding(.vertical, 2)
                                                    .background(.black.opacity(0.55))
                                                    Spacer()
                                                }
                                            }
                                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .stroke(isPgm ? Color.red : (isPvw ? Color.green : Color.white.opacity(0.22)), lineWidth: isPgm ? 2.5 : 1)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    ProHudButton(
                                        icon: "arrow.left.arrow.right",
                                        title: miniTransition,
                                        activeColor: miniTransition == "MIX" ? .blue.opacity(0.85) : .black.opacity(0.7)
                                    ) {
                                        Haptics.tap()
                                        miniTransition = (miniTransition == "CUT") ? "MIX" : "CUT"
                                    }
                                    .frame(maxWidth: 52)
                                }

                                // Row 2: Live Score (Home +1/-1, Away +1/-1) + 1-tap Goal+Replay combo (compact half-height in landscape!)
                                let useCompactRows = (verticalSizeClass == .compact)
                                HStack(spacing: 5) {
                                    ProHudButton(icon: "minus.circle", title: "ДОМ", activeColor: .black.opacity(0.65), compact: useCompactRows) {
                                        Haptics.tap()
                                        let next = max(0, ws.homeScore - 1)
                                        ws.homeScore = next
                                        ws.sendQuickCommand(type: "score.update", payload: ["home_score": next])
                                    }
                                    ProHudButton(icon: "soccerball", title: "ДОМ +1 (\(ws.homeScore))", activeColor: .green.opacity(0.82), compact: useCompactRows) {
                                        Haptics.heavy()
                                        let next = ws.homeScore + 1
                                        ws.homeScore = next
                                        ws.sendQuickCommand(type: "score.update", payload: ["home_score": next])
                                    }
                                    ProHudButton(icon: "bolt.circle.fill", title: activePlugin.heroLabel, activeColor: .purple.opacity(0.88), compact: useCompactRows) {
                                        Haptics.heavy()
                                        goalFlash = true
                                        Task { @MainActor in
                                            try? await Task.sleep(for: .milliseconds(450))
                                            goalFlash = false
                                        }
                                        if activePlugin.addsScore {
                                            let next = ws.homeScore + 1
                                            ws.homeScore = next
                                            ws.sendQuickCommand(type: "score.update", payload: ["home_score": next])
                                        }
                                        ws.sendQuickCommand(type: "replay.trigger", payload: ["slot": ws.slot, "window_sec": activePlugin.windowSec, "aspect": "16:9", "tag": activePlugin.tag])
                                    }
                                    ProHudButton(icon: "soccerball.inverse", title: "ГОСТЬ +1 (\(ws.awayScore))", activeColor: .green.opacity(0.68), compact: useCompactRows) {
                                        Haptics.heavy()
                                        let next = ws.awayScore + 1
                                        ws.awayScore = next
                                        ws.sendQuickCommand(type: "score.update", payload: ["away_score": next])
                                    }
                                    ProHudButton(icon: "minus.circle", title: "ГОСТЬ", activeColor: .black.opacity(0.65), compact: useCompactRows) {
                                        Haptics.tap()
                                        let next = max(0, ws.awayScore - 1)
                                        ws.awayScore = next
                                        ws.sendQuickCommand(type: "score.update", payload: ["away_score": next])
                                    }
                                }

                                // Row 3: Clock, Fouls, Replay 5/12/20s (compact half-height in landscape!)
                                HStack(spacing: 5) {
                                    ProHudButton(
                                        icon: ws.clockRunning ? "pause.fill" : "play.fill",
                                        title: ws.clockRunning ? "ПАУЗА" : "ТАЙМЕР",
                                        activeColor: ws.clockRunning ? .yellow.opacity(0.88) : .blue.opacity(0.75),
                                        foreground: ws.clockRunning ? .black : .white,
                                        compact: useCompactRows
                                    ) {
                                        Haptics.tap()
                                        let next = !ws.clockRunning
                                        ws.clockRunning = next
                                        ws.sendQuickCommand(type: "score.update", payload: ["clock_running": next])
                                    }
                                    ProHudButton(icon: "exclamationmark.triangle.fill", title: "ФОЛ (\(ws.homeFouls))", activeColor: .orange.opacity(0.85), compact: useCompactRows) {
                                        Haptics.tap()
                                        let next = ws.homeFouls + 1
                                        ws.homeFouls = next
                                        ws.sendQuickCommand(type: "score.update", payload: ["home_fouls": next])
                                    }
                                    ProHudButton(icon: "arrow.counterclockwise", title: "5с", activeColor: .purple.opacity(0.8), compact: useCompactRows) {
                                        Haptics.heavy()
                                        ws.sendQuickCommand(type: "replay.trigger", payload: ["slot": ws.slot, "window_sec": 5, "aspect": "16:9", "tag": "HIGHLIGHT"])
                                    }
                                    ProHudButton(icon: "arrow.counterclockwise.circle.fill", title: "12с", activeColor: .purple.opacity(0.88), compact: useCompactRows) {
                                        Haptics.heavy()
                                        ws.sendQuickCommand(type: "replay.trigger", payload: ["slot": ws.slot, "window_sec": 12, "aspect": "16:9", "tag": "HIGHLIGHT"])
                                    }
                                    ProHudButton(icon: "clock.arrow.circlepath", title: "20с", activeColor: .purple.opacity(0.75), compact: useCompactRows) {
                                        Haptics.heavy()
                                        ws.sendQuickCommand(type: "replay.trigger", payload: ["slot": ws.slot, "window_sec": 20, "aspect": "16:9", "tag": "HIGHLIGHT"])
                                    }
                                }

                                // Dynamic Plugin Row 4: Basketball (+2/+3 & 24s), Serve indicator, or Board-Games live list
                                if activePluginId == "basketball" {
                                    HStack(spacing: 5) {
                                        ProHudButton(icon: "plus.circle.fill", title: "Д+2", activeColor: .orange.opacity(0.85), compact: true) {
                                            Haptics.heavy()
                                            let next = ws.homeScore + 2
                                            ws.homeScore = next
                                            ws.sendQuickCommand(type: "score.update", payload: ["home_score": next])
                                        }
                                        ProHudButton(icon: "plus.circle.fill", title: "Д+3", activeColor: .orange.opacity(0.95), compact: true) {
                                            Haptics.heavy()
                                            let next = ws.homeScore + 3
                                            ws.homeScore = next
                                            ws.sendQuickCommand(type: "score.update", payload: ["home_score": next])
                                        }
                                        Button {
                                            Haptics.tap()
                                            shotClockRunning.toggle()
                                            ws.sendQuickCommand(type: "score.update", payload: ["shot_clock_sec": shotClockSec, "shot_clock_running": shotClockRunning])
                                        } label: {
                                            Text(shotClockRunning ? "⏸ \(shotClockSec)с" : "▶ \(shotClockSec)с")
                                                .font(.system(size: 11, weight: .black, design: .monospaced))
                                                .foregroundStyle(shotClockSec <= 5 ? .white : .black)
                                                .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 28)
                                                .background(shotClockSec <= 5 ? Color.red : Color.yellow, in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        ProHudButton(icon: "arrow.counterclockwise", title: "24с", activeColor: .black.opacity(0.65), compact: true) {
                                            Haptics.tap(); shotClockSec = 24
                                            ws.sendQuickCommand(type: "score.update", payload: ["shot_clock_sec": 24, "shot_clock_running": shotClockRunning])
                                        }
                                        ProHudButton(icon: "arrow.counterclockwise", title: "14с", activeColor: .black.opacity(0.65), compact: true) {
                                            Haptics.tap(); shotClockSec = 14
                                            ws.sendQuickCommand(type: "score.update", payload: ["shot_clock_sec": 14, "shot_clock_running": shotClockRunning])
                                        }
                                        ProHudButton(icon: "plus.circle.fill", title: "Г+2", activeColor: .green.opacity(0.75), compact: true) {
                                            Haptics.heavy()
                                            let next = ws.awayScore + 2
                                            ws.awayScore = next
                                            ws.sendQuickCommand(type: "score.update", payload: ["away_score": next])
                                        }
                                        ProHudButton(icon: "plus.circle.fill", title: "Г+3", activeColor: .green.opacity(0.9), compact: true) {
                                            Haptics.heavy()
                                            let next = ws.awayScore + 3
                                            ws.awayScore = next
                                            ws.sendQuickCommand(type: "score.update", payload: ["away_score": next])
                                        }
                                    }
                                } else if ["volleyball", "table_tennis", "tennis"].contains(activePluginId) {
                                    HStack(spacing: 6) {
                                        Button {
                                            Haptics.tap()
                                            serveIsHome.toggle()
                                            ws.sendQuickCommand(type: "score.update", payload: ["serve": serveIsHome ? "home" : "away"])
                                        } label: {
                                            HStack(spacing: 6) {
                                                Circle().fill(serveIsHome ? Color.yellow : Color.gray.opacity(0.35)).frame(width: 8, height: 8)
                                                Text(serveIsHome ? "ПОДАЧА: ДОМ" : "ПОДАЧА: ГОСТЬ")
                                                    .font(.system(size: 10, weight: .black))
                                                    .foregroundStyle(.white)
                                                Circle().fill(!serveIsHome ? Color.yellow : Color.gray.opacity(0.35)).frame(width: 8, height: 8)
                                            }
                                            .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 28)
                                            .background(Color.black.opacity(0.55), in: Capsule())
                                            .overlay(Capsule().stroke(Color.yellow.opacity(0.45), lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                } else if ["chess", "checkers", "go"].contains(activePluginId) {
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 5) {
                                            if boardSummaries.isEmpty {
                                                Text("Нет активных досок (/api/plugins/board/state?game=\(activePluginId))")
                                                    .font(.system(size: 9.5, weight: .bold))
                                                    .foregroundStyle(.white.opacity(0.7))
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 4)
                                            } else {
                                                ForEach(boardSummaries, id: \.id) { b in
                                                    Button {
                                                        Haptics.heavy()
                                                        let digits = b.id.filter { $0.isNumber }
                                                        let camSlot = Int(digits) ?? ws.slot
                                                        let payload: [String: Any] = ["scene_id": "cam\(camSlot)_main", "transition": miniTransition, "dur_ms": 0]
                                                        localHub.applyLocalCommand(type: "scene.switch", payload: payload)
                                                        ws.sendQuickCommand(type: "scene.switch", payload: payload)
                                                        hudToastText = "В эфир: \(b.id)"
                                                    } label: {
                                                        Text("\(b.autoPgm ? "🔥 " : "")\(b.id) · \(Int(b.evalCp))cp · \(b.clockSec)с")
                                                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                                            .foregroundStyle(.white)
                                                            .padding(.horizontal, 8)
                                                            .padding(.vertical, 4)
                                                            .background(b.autoPgm ? Color.purple.opacity(0.9) : Color.black.opacity(0.6), in: Capsule())
                                                            .overlay(Capsule().stroke(b.autoPgm ? Color.yellow : Color.white.opacity(0.2), lineWidth: 1))
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(8)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(.white.opacity(0.18), lineWidth: 1)
                            )
                            .padding(.horizontal, verticalSizeClass == .compact ? 78 : 10)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }

                        // Expandable compact tools strip (keeps bottom zoom pill ultra-clean!)
                        if showCamTools {
                            HStack(spacing: 6) {
                                Button {
                                    camera.switchCameraPosition()
                                } label: {
                                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                                        .font(.system(size: 12, weight: .bold))
                                        .frame(minWidth: 34, minHeight: 30)
                                        .background(.ultraThinMaterial, in: Capsule())
                                        .foregroundStyle(.white)
                                }
                                Button {
                                    withAnimation(.spring(duration: 0.25)) {
                                        let next = !showManualWheel
                                        showManualWheel = next
                                        if next { showMiniConsole = false }
                                    }
                                } label: {
                                    Image(systemName: "dial.medium.fill")
                                        .font(.system(size: 12, weight: .bold))
                                        .frame(minWidth: 34, minHeight: 30)
                                        .background(showManualWheel ? AnyShapeStyle(Color.yellow) : AnyShapeStyle(.ultraThinMaterial))
                                        .foregroundStyle(showManualWheel ? .black : .white)
                                        .clipShape(Capsule())
                                }
                                Button {
                                    Haptics.tap()
                                    let next = !showZebraGuides
                                    withAnimation(.easeOut(duration: 0.2)) { showZebraGuides = next }
                                    camera.setScopeOverlayEnabled(next)
                                } label: {
                                    Text("ZEB")
                                        .font(.system(size: 9.5, weight: .black))
                                        .frame(minWidth: 32, minHeight: 30)
                                        .background(showZebraGuides ? AnyShapeStyle(Color.yellow) : AnyShapeStyle(.ultraThinMaterial))
                                        .foregroundStyle(showZebraGuides ? .black : .white)
                                        .clipShape(Capsule())
                                }
                                Button {
                                    Haptics.tap()
                                    withAnimation(.easeOut(duration: 0.2)) { showHistogram.toggle() }
                                } label: {
                                    Text("HIST")
                                        .font(.system(size: 8.5, weight: .black))
                                        .frame(minWidth: 34, minHeight: 30)
                                        .background(showHistogram ? AnyShapeStyle(Color.cyan) : AnyShapeStyle(.ultraThinMaterial))
                                        .foregroundStyle(showHistogram ? .black : .white)
                                        .clipShape(Capsule())
                                }
                                Button {
                                    Haptics.tap()
                                    withAnimation(.easeOut(duration: 0.2)) { showArcControls.toggle() }
                                } label: {
                                    Text("ARC")
                                        .font(.system(size: 8.5, weight: .black))
                                        .frame(minWidth: 32, minHeight: 30)
                                        .background(showArcControls ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.ultraThinMaterial))
                                        .foregroundStyle(showArcControls ? .black : .white)
                                        .clipShape(Capsule())
                                }
                                if verticalSizeClass != .compact {
                                    Button {
                                        Haptics.tap()
                                        let next = !showAiFraming
                                        withAnimation(.easeOut(duration: 0.2)) { showAiFraming = next }
                                        if next {
                                            aiController.reset()
                                            camera.setAiTrackingEnabled(true) { res in
                                                if res.detectedCount > 0 {
                                                    let st = aiController.update(targetX: res.centerX, targetY: res.centerY, dt: 0.066)
                                                    Task { @MainActor in
                                                        aiFrameState = st
                                                    }
                                                }
                                            }
                                        } else {
                                            camera.setAiTrackingEnabled(false) { _ in }
                                        }
                                    } label: {
                                        Text("AI")
                                            .font(.system(size: 9.5, weight: .black))
                                            .frame(minWidth: 30, minHeight: 30)
                                            .background(showAiFraming ? AnyShapeStyle(Color.green) : AnyShapeStyle(.ultraThinMaterial))
                                            .foregroundStyle(showAiFraming ? .black : .white)
                                            .clipShape(Capsule())
                                    }
                                }
                                Button {
                                    Haptics.tap()
                                    withAnimation(.spring(duration: 0.22)) {
                                        showVirtualCams.toggle()
                                    }
                                } label: {
                                    Text("VCAM")
                                        .font(.system(size: 8.0, weight: .black))
                                        .frame(minWidth: 36, minHeight: 30)
                                        .background(showVirtualCams ? AnyShapeStyle(Color.purple) : AnyShapeStyle(.ultraThinMaterial))
                                        .foregroundStyle(.white)
                                        .clipShape(Capsule())
                                }
                                Button {
                                    Haptics.tap()
                                    camera.isOrientationLocked.toggle()
                                    if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                                        let mask: UIInterfaceOrientationMask = camera.isOrientationLocked
                                            ? (scene.interfaceOrientation.isLandscape ? .landscape : .portrait)
                                            : [.portrait, .landscapeLeft, .landscapeRight]
                                        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
                                    }
                                } label: {
                                    Image(systemName: camera.isOrientationLocked ? "lock.rotation" : "arrow.up.left.and.down.right.magnifyingglass")
                                        .font(.system(size: 11, weight: .bold))
                                        .frame(minWidth: 32, minHeight: 30)
                                        .background(camera.isOrientationLocked ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.ultraThinMaterial))
                                        .foregroundStyle(.white)
                                        .clipShape(Capsule())
                                }
                            }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }

                        // Mevo-style Virtual Cameras from 1 phone (Wide / Left / Center / Right with real pan offset!)
                        if showVirtualCams && !simpleOperatorMode {
                            HStack(spacing: 6) {
                                ForEach([
                                    ("wide", "Общий", 1.0, 0.0),
                                    ("left", "Лево", 1.8, 120.0),
                                    ("center", "Центр", 2.0, 0.0),
                                    ("right", "Право", 1.8, -120.0)
                                ], id: \.0) { id, label, zoom, panX in
                                    let active = (activeVirtualCam == id)
                                    Button(label) {
                                        Haptics.tap()
                                        withAnimation(.spring(duration: 0.35)) {
                                            activeVirtualCam = id
                                            vcamScale = CGFloat(zoom)
                                            vcamPanX = CGFloat(panX)
                                        }
                                        hudToastText = "VCAM: \(label) (\(String(format: "%.1f×", zoom)))"
                                    }
                                    .font(.system(size: 10, weight: .bold))
                                    .padding(.horizontal, 10)
                                    .frame(minHeight: 28)
                                    .background(active ? AnyShapeStyle(Color.purple) : AnyShapeStyle(.ultraThinMaterial))
                                    .foregroundStyle(.white)
                                    .clipShape(Capsule())
                                }
                            }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }

                        // Compact Zoom Pill (only 1x / 2x / 3x + expandable tools button!)
                        HStack(spacing: 6) {
                            ForEach(simpleOperatorMode ? [1.0, 2.0] : [1.0, 2.0, 3.0], id: \.self) { z in
                                let selected = abs(Double(camera.zoomFactor) - z) < 0.25
                                Button(String(format: "%.0f×", z)) {
                                    camera.setZoom(CGFloat(z))
                                    pinchStartZoom = CGFloat(z)
                                }
                                .font(.system(size: 11, weight: .bold))
                                .frame(minWidth: 34, minHeight: 30)
                                .background(selected ? AnyShapeStyle(Color.yellow) : AnyShapeStyle(.ultraThinMaterial))
                                .foregroundStyle(selected ? .black : .white)
                                .clipShape(Capsule())
                            }
                            if !simpleOperatorMode {
                                Button {
                                    Haptics.tap()
                                    withAnimation(.spring(duration: 0.22)) {
                                        let next = !showCamTools
                                        showCamTools = next
                                        if next { showMiniConsole = false }
                                    }
                                } label: {
                                    Image(systemName: showCamTools ? "chevron.down" : "ellipsis")
                                        .font(.system(size: 12, weight: .bold))
                                        .frame(minWidth: 36, minHeight: 30)
                                        .background(showCamTools ? AnyShapeStyle(Color.cyan) : AnyShapeStyle(.ultraThinMaterial))
                                        .foregroundStyle(showCamTools ? .black : .white)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                        .padding(.bottom, 2)

                        if showManualWheel {
                            VStack(spacing: 6) {
                                HStack(spacing: 5) {
                                    ForEach(["ev", "iso", "wb", "focus"], id: \.self) { p in
                                        Button(p == "ev" ? "EV" : p == "iso" ? "ISO/S" : p == "wb" ? "WB" : "FOCUS") {
                                            manualParam = p
                                        }
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(manualParam == p ? Color.yellow : Color.black.opacity(0.6))
                                        .foregroundStyle(manualParam == p ? .black : .white)
                                        .clipShape(Capsule())
                                    }
                                    Spacer()
                                    Text(
                                        manualParam == "ev" ? String(format: "%+.1f", manualEv) :
                                        manualParam == "iso" ? "ISO \(Int(manualIso)) · 1/\(manualShutter)" :
                                        manualParam == "wb" ? "\(Int(manualWb))K" :
                                        (camera.isAutoFocusEnabled ? "AF авто" : "MF \(Int(manualFocus))%")
                                    )
                                    .font(.caption2.monospaced().bold())
                                    .foregroundStyle(.yellow)
                                }
                                if manualParam == "ev" {
                                    Slider(value: $manualEv, in: -2.0...2.0, step: 0.1)
                                        .onChange(of: manualEv) { _, v in camera.applyRemoteControl(param: "ev", value: v) }
                                } else if manualParam == "iso" {
                                    Slider(value: $manualIso, in: 50...1600, step: 50)
                                        .onChange(of: manualIso) { _, v in camera.setManualExposure(iso: Float(v), shutterDenom: manualShutter) }
                                    HStack(spacing: 6) {
                                        ForEach([Int32(60), Int32(120), Int32(250), Int32(500)], id: \.self) { denom in
                                            Button("1/\(denom)") {
                                                manualShutter = denom
                                                camera.setManualExposure(iso: Float(manualIso), shutterDenom: denom)
                                            }
                                            .font(.system(size: 10, weight: .bold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(manualShutter == denom ? Color.cyan : Color.black.opacity(0.55))
                                            .foregroundStyle(manualShutter == denom ? .black : .white)
                                            .clipShape(Capsule())
                                        }
                                    }
                                } else if manualParam == "wb" {
                                    Slider(value: $manualWb, in: 2800...7500, step: 100)
                                        .onChange(of: manualWb) { _, v in camera.applyRemoteControl(param: "wb", value: v) }
                                } else {
                                    HStack(spacing: 8) {
                                        Button(camera.isAutoFocusEnabled ? "AF ✓" : "AF авто") {
                                            Haptics.tap()
                                            camera.setAutoFocusEnabled(true)
                                        }
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(camera.isAutoFocusEnabled ? Color.green : Color.black.opacity(0.6))
                                        .foregroundStyle(.white)
                                        .clipShape(Capsule())
                                        Slider(value: $manualFocus, in: 0...100, step: 1)
                                            .onChange(of: manualFocus) { _, v in
                                                camera.setAutoFocusEnabled(false)
                                                camera.applyRemoteControl(param: "focus", value: v)
                                            }
                                    }
                                }
                                // 1-tap camera scene presets (Filmic Pro style)
                                HStack(spacing: 6) {
                                    Button("Зал ярк.") {
                                        manualIso = 200; manualShutter = 120; manualWb = 4200
                                        camera.setManualExposure(iso: 200, shutterDenom: 120)
                                        camera.applyRemoteControl(param: "wb", value: 4200)
                                    }
                                    Button("Зал тёмн.") {
                                        manualIso = 800; manualShutter = 120; manualWb = 3800
                                        camera.setManualExposure(iso: 800, shutterDenom: 120)
                                        camera.applyRemoteControl(param: "wb", value: 3800)
                                    }
                                    Button("Улица") {
                                        manualIso = 100; manualShutter = 250; manualWb = 5600
                                        camera.setManualExposure(iso: 100, shutterDenom: 250)
                                        camera.applyRemoteControl(param: "wb", value: 5600)
                                    }
                                }
                                .font(.system(size: 9.5, weight: .bold))
                                .buttonStyle(.bordered)
                                .tint(.white.opacity(0.8))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(.white.opacity(0.18), lineWidth: 1)
                            )
                            .padding(.horizontal, verticalSizeClass == .compact ? 78 : 10)
                            .padding(.bottom, 2)
                        }

                        // Adaptive Glass Toolbar:
                        // - Landscape: vertical LEFT/RIGHT thumb rails are rendered as a full-height overlay
                        //   inside the outer ZStack so they NEVER push the top telemetry bar or clip at bottom.
                        // - Portrait: 2x4 grid flush to bottom.
                        if verticalSizeClass != .compact {
                            let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)
                            LazyVGrid(columns: columns, spacing: 6) {
                                ProHudButton(
                                    icon: "dot.radiowaves.left.and.right",
                                    title: camera.isStreaming ? "СТОП*" : "LIVE",
                                    activeColor: camera.isStreaming ? .red.opacity(0.9) : nil
                                ) {
                                    guard Date() >= suppressTapUntil else { return }
                                    Haptics.heavy()
                                    if camera.isStreaming {
                                        hudToastText = "Удерживайте СТОП* для остановки эфира"
                                        Task { @MainActor in
                                            try? await Task.sleep(for: .seconds(2))
                                            hudToastText = nil
                                        }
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
                                .simultaneousGesture(
                                    LongPressGesture(minimumDuration: 0.6).onEnded { _ in
                                        if camera.isStreaming {
                                            suppressTapUntil = Date().addingTimeInterval(0.7)
                                            Haptics.heavy()
                                            camera.stopStreaming()
                                            hudToastText = nil
                                        }
                                    }
                                )
                                ProHudButton(
                                    icon: camera.isRecording ? "stop.circle.fill" : "record.circle",
                                    title: camera.isRecording ? "СТОП*" : "REC",
                                    activeColor: camera.isRecording ? .red.opacity(0.9) : nil
                                ) {
                                    guard Date() >= suppressTapUntil else { return }
                                    Haptics.heavy()
                                    if camera.isRecording {
                                        hudToastText = "Удерживайте СТОП* для остановки записи"
                                        Task { @MainActor in
                                            try? await Task.sleep(for: .seconds(2))
                                            hudToastText = nil
                                        }
                                    } else {
                                        camera.startRecording(matchId: camera.currentMatchId)
                                    }
                                }
                                .simultaneousGesture(
                                    LongPressGesture(minimumDuration: 0.6).onEnded { _ in
                                        if camera.isRecording {
                                            suppressTapUntil = Date().addingTimeInterval(0.7)
                                            Haptics.heavy()
                                            camera.stopRecording()
                                            hudToastText = nil
                                        }
                                    }
                                )
                                ProHudButton(
                                    icon: camera.isAeAfLocked ? "lock.fill" : "lock.open",
                                    title: "AE/AF",
                                    activeColor: camera.isAeAfLocked ? .yellow.opacity(0.88) : nil,
                                    foreground: camera.isAeAfLocked ? .black : .white
                                ) {
                                    camera.toggleExposureFocusLock()
                                }
                                ProHudButton(icon: "moon.fill", title: "OLED") {
                                    camera.setOledLockMode(true)
                                }
                                ProHudButton(
                                    icon: "slider.horizontal.3",
                                    title: "Пульт",
                                    activeColor: showMiniConsole || appMode == "console" ? .green.opacity(0.82) : nil
                                ) {
                                    Haptics.tap()
                                    if appMode == "console" {
                                        appMode = "hybrid"
                                        camera.resumeSession()
                                        showMiniConsole = true
                                    } else {
                                        withAnimation(.spring(duration: 0.25)) { showMiniConsole.toggle() }
                                    }
                                }
                                ProHudButton(
                                    icon: "grid",
                                    title: "Сетка",
                                    activeColor: showGridGuides ? .green.opacity(0.75) : nil
                                ) {
                                    showGridGuides.toggle()
                                }
                                ProHudButton(icon: "gearshape.fill", title: "Настр.") {
                                    showConnectSheet = true
                                }
                                ProHudButton(
                                    icon: ws.isConnected ? "wifi" : "wifi.slash",
                                    title: ws.isConnected ? "WS OK" : "WS",
                                    activeColor: ws.isConnected ? .green.opacity(0.75) : .yellow.opacity(0.82),
                                    foreground: ws.isConnected ? .white : .black
                                ) {
                                    if ws.isConnected { ws.disconnect() }
                                    else if ws.token.isEmpty { showConnectSheet = true }
                                    else { ws.connect() }
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.bottom, 6)
                        }
                    } else {
                        Spacer()
                    }
                }

                // Independent full-height landscape side rails (zero vertical overflow, clears left notch automatically)
                if !hudHidden && verticalSizeClass == .compact {
                    let railBtnH: CGFloat = 38
                    HStack(alignment: .center, spacing: 0) {
                        // Left rail: top (above notch) = LIVE + OLED, bottom (below notch) = AE/AF + AI
                        VStack(spacing: 0) {
                            VStack(spacing: 4) {
                                if !simpleOperatorMode {
                                    ProHudButton(
                                        icon: "dot.radiowaves.left.and.right",
                                        title: camera.isStreaming ? "СТОП*" : "LIVE",
                                        activeColor: camera.isStreaming ? .red.opacity(0.9) : nil,
                                        minHeight: railBtnH
                                    ) {
                                        guard Date() >= suppressTapUntil else { return }
                                        Haptics.heavy()
                                        if camera.isStreaming {
                                            hudToastText = "Удерживайте СТОП* для остановки эфира"
                                            Task { @MainActor in
                                                try? await Task.sleep(for: .seconds(2))
                                                hudToastText = nil
                                            }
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
                                    .simultaneousGesture(
                                        LongPressGesture(minimumDuration: 0.6).onEnded { _ in
                                            if camera.isStreaming {
                                                suppressTapUntil = Date().addingTimeInterval(0.7)
                                                Haptics.heavy()
                                                camera.stopStreaming()
                                                hudToastText = nil
                                            }
                                        }
                                    )
                                    ProHudButton(icon: "moon.fill", title: "OLED", minHeight: railBtnH) {
                                        camera.setOledLockMode(true)
                                    }
                                }
                            }
                            Spacer(minLength: 12)
                            VStack(spacing: 4) {
                                ProHudButton(
                                    icon: camera.isAeAfLocked ? "lock.fill" : "lock.open",
                                    title: "AE/AF",
                                    activeColor: camera.isAeAfLocked ? .yellow.opacity(0.88) : nil,
                                    foreground: camera.isAeAfLocked ? .black : .white,
                                    minHeight: railBtnH
                                ) {
                                    camera.toggleExposureFocusLock()
                                }
                                if !simpleOperatorMode {
                                    ProHudButton(
                                        icon: "viewfinder",
                                        title: "AI",
                                        activeColor: showAiFraming ? .green.opacity(0.9) : nil,
                                        foreground: showAiFraming ? .black : .white,
                                        minHeight: railBtnH
                                    ) {
                                        Haptics.tap()
                                        let next = !showAiFraming
                                        withAnimation(.easeOut(duration: 0.2)) { showAiFraming = next }
                                        if next {
                                            aiController.reset()
                                            camera.setAiTrackingEnabled(true) { res in
                                                if res.detectedCount > 0 {
                                                    let st = aiController.update(targetX: res.centerX, targetY: res.centerY, dt: 0.066)
                                                    Task { @MainActor in aiFrameState = st }
                                                }
                                            }
                                        } else {
                                            camera.setAiTrackingEnabled(false) { _ in }
                                        }
                                    }
                                }
                            }
                        }
                        .frame(width: 62)
                        .frame(maxHeight: .infinity)
                        .padding(.leading, 6)

                        Spacer(minLength: 12)

                        // Right rail: top = Grid/Settings/WS, bottom (right thumb) = Console/REC/GOAL+12s
                        VStack(spacing: 0) {
                            VStack(spacing: 3) {
                                ProHudButton(
                                    icon: "grid",
                                    title: "Сетка",
                                    activeColor: showGridGuides ? .green.opacity(0.75) : nil,
                                    minHeight: railBtnH
                                ) {
                                    showGridGuides.toggle()
                                }
                                ProHudButton(icon: "gearshape.fill", title: "Настр.", minHeight: railBtnH) {
                                    showConnectSheet = true
                                }
                                ProHudButton(
                                    icon: ws.isConnected ? "wifi" : "wifi.slash",
                                    title: ws.isConnected ? "WS OK" : "WS",
                                    activeColor: ws.isConnected ? .green.opacity(0.75) : .yellow.opacity(0.82),
                                    foreground: ws.isConnected ? .white : .black,
                                    minHeight: railBtnH
                                ) {
                                    if ws.isConnected { ws.disconnect() }
                                    else if ws.token.isEmpty { showConnectSheet = true }
                                    else { ws.connect() }
                                }
                            }
                            Spacer(minLength: 12)
                            VStack(spacing: 4) {
                                if !simpleOperatorMode {
                                    ProHudButton(
                                        icon: "slider.horizontal.3",
                                        title: "Пульт",
                                        activeColor: showMiniConsole || appMode == "console" ? .green.opacity(0.82) : nil,
                                        minHeight: railBtnH
                                    ) {
                                        Haptics.tap()
                                        if appMode == "console" {
                                            appMode = "hybrid"
                                            camera.resumeSession()
                                            showMiniConsole = true
                                            showCamTools = false
                                            showManualWheel = false
                                        } else {
                                            withAnimation(.spring(duration: 0.25)) {
                                                let next = !showMiniConsole
                                                showMiniConsole = next
                                                if next {
                                                    showCamTools = false
                                                    showManualWheel = false
                                                }
                                            }
                                        }
                                    }
                                }
                                ProHudButton(
                                    icon: camera.isRecording ? "stop.circle.fill" : "record.circle",
                                    title: camera.isRecording ? "СТОП*" : "REC",
                                    activeColor: camera.isRecording ? .red.opacity(0.9) : nil,
                                    minHeight: railBtnH
                                ) {
                                    guard Date() >= suppressTapUntil else { return }
                                    Haptics.heavy()
                                    if camera.isRecording {
                                        hudToastText = "Удерживайте СТОП* для остановки записи"
                                        Task { @MainActor in
                                            try? await Task.sleep(for: .seconds(2))
                                            hudToastText = nil
                                        }
                                    } else {
                                        camera.startRecording(matchId: camera.currentMatchId)
                                    }
                                }
                                .simultaneousGesture(
                                    LongPressGesture(minimumDuration: 0.6).onEnded { _ in
                                        if camera.isRecording {
                                            suppressTapUntil = Date().addingTimeInterval(0.7)
                                            Haptics.heavy()
                                            camera.stopRecording()
                                            hudToastText = nil
                                        }
                                    }
                                )
                                Button {
                                    Haptics.heavy()
                                    goalFlash = true
                                    Task { @MainActor in
                                        try? await Task.sleep(for: .milliseconds(450))
                                        goalFlash = false
                                    }
                                    if activePlugin.addsScore {
                                        let next = ws.homeScore + 1
                                        ws.homeScore = next
                                        ws.sendQuickCommand(type: "score.update", payload: ["home_score": next])
                                    }
                                    ws.sendQuickCommand(type: "replay.trigger", payload: ["slot": ws.slot, "window_sec": activePlugin.windowSec, "aspect": "16:9", "tag": activePlugin.tag])
                                    hudToastText = "\(activePlugin.name): \(activePlugin.heroLabel)"
                                    Task { @MainActor in
                                        try? await Task.sleep(for: .seconds(2))
                                        hudToastText = nil
                                    }
                                } label: {
                                    VStack(spacing: 2) {
                                        Image(systemName: "bolt.circle.fill")
                                            .font(.system(size: 15, weight: .bold))
                                        Text(activePlugin.heroLabel)
                                            .font(.system(size: 10, weight: .black))
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.6)
                                    }
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, minHeight: 50)
                                    .background(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .fill(Color.purple.opacity(0.92))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .stroke(.white.opacity(0.35), lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(width: 68)
                        .frame(maxHeight: .infinity)
                        .padding(.trailing, 6)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, 6)
                    .ignoresSafeArea(edges: .horizontal)
                }
            }
        }
        .onAppear {
            camera.requestAndStart(fps: 60)
            camera.refreshMicrophones()
            localHub.mixer.setTargetFps(mixerFps)
            let baseUrl = "\(ws.useTls ? "https" : "http")://\(ws.serverHost):\(ws.port)"
            localHub.startThumbnailPolling(baseURL: baseUrl)
            let hub = localHub
            let wsClient = ws
            camera.setPreviewThumbnailHandler { [weak hub, weak wsClient] jpeg in
                guard let hub, let wsClient else { return }
                let scheme = wsClient.useTls ? "https" : "http"
                let urlStr = "\(scheme)://\(wsClient.serverHost):\(wsClient.port)"
                hub.uploadPreviewFrame(to: urlStr, slot: wsClient.slot, jpegData: jpeg)
                let bins = computeLumaHistogram(jpegData: jpeg, binCount: 20)
                if !bins.isEmpty {
                    Task { @MainActor in
                        lumaBins = bins
                    }
                }
            }
            Task { @MainActor in
                while !Task.isCancelled {
                    bitrateHistory.append(camera.currentBitrateMbps)
                    if bitrateHistory.count > 20 { bitrateHistory.removeFirst() }
                    rttHistory.append(max(0, ws.measuredRttMs))
                    if rttHistory.count > 20 { rttHistory.removeFirst() }
                    if shotClockRunning && activePluginId == "basketball" {
                        if shotClockSec > 0 { shotClockSec -= 1 }
                        else { shotClockRunning = false; Haptics.heavy() }
                    }
                    if ["chess", "checkers", "go"].contains(activePluginId) {
                        let scheme = ws.useTls ? "https" : "http"
                        if let u = URL(string: "\(scheme)://\(ws.serverHost):\(ws.port)/api/plugins/board/state?game=\(activePluginId)") {
                            URLSession.shared.dataTask(with: u) { data, _, _ in
                                guard let data,
                                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                                      let list = json["boards"] as? [[String: Any]] else { return }
                                let parsed = list.prefix(8).map { item in
                                    (
                                        id: (item["board_id"] as? String) ?? "?",
                                        evalCp: (item["eval_cp"] as? Double) ?? 0.0,
                                        autoPgm: (item["auto_pgm_recommended"] as? Bool) ?? false,
                                        clockSec: Int((item["clock_sec"] as? Double) ?? 0.0)
                                    )
                                }
                                Task { @MainActor in boardSummaries = parsed }
                            }.resume()
                        }
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            if !ws.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !ws.isConnected {
                ws.connect()
            }
        }
        .overlay {
            if showArcControls && !hudHidden {
                HStack {
                    // Left FiLMiC-style vertical EV arc strip
                    VStack(spacing: 4) {
                        Text(String(format: "EV %+.1f", manualEv))
                            .font(.system(size: 8.5, weight: .black, design: .monospaced))
                            .foregroundStyle(.yellow)
                        Slider(value: $manualEv, in: -2.0...2.0, step: 0.1)
                            .rotationEffect(.degrees(-90))
                            .frame(width: 110, height: 24)
                            .onChange(of: manualEv) { _, v in
                                camera.applyRemoteControl(param: "ev", value: v)
                            }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 4)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.leading, verticalSizeClass == .compact ? 74 : 10)

                    Spacer()

                    // Right FiLMiC-style vertical Focus arc strip
                    VStack(spacing: 4) {
                        Text("F \(Int(manualFocus))%")
                            .font(.system(size: 8.5, weight: .black, design: .monospaced))
                            .foregroundStyle(.cyan)
                        Slider(value: $manualFocus, in: 0...100, step: 1)
                            .rotationEffect(.degrees(-90))
                            .frame(width: 110, height: 24)
                            .onChange(of: manualFocus) { _, v in
                                camera.setAutoFocusEnabled(false)
                                camera.applyRemoteControl(param: "focus", value: v)
                            }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 4)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.trailing, verticalSizeClass == .compact ? 80 : 10)
                }
            }
        }
        .overlay {
            if goalFlash {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.purple.opacity(0.95), lineWidth: 8)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .task(id: hudToastText) {
            guard hudToastText != nil else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            if !Task.isCancelled { hudToastText = nil }
        }
        .onChange(of: camera.thermalAutoThrottled) { _, throttled in
            if throttled {
                Haptics.heavy()
                hudToastText = "Перегрев: авто-сброс 60p → 30p (fMP4 пишется)"
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(4))
                    hudToastText = nil
                }
            }
        }
        .onDisappear {
            localHub.stopThumbnailPolling()
            camera.setPreviewThumbnailHandler(nil)
            camera.setAiTrackingEnabled(false) { _ in }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mixCamActionGoalReplay)) { _ in
            Haptics.heavy()
            let next = ws.homeScore + 1
            ws.homeScore = next
            ws.sendQuickCommand(type: "score.update", payload: ["home_score": next])
            ws.sendQuickCommand(type: "replay.trigger", payload: ["slot": ws.slot, "window_sec": 12, "aspect": "16:9", "tag": "GOAL"])
            hudToastText = "Action Button: ГОЛ + повтор 12с"
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                hudToastText = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mixCamActionToggleRec)) { _ in
            Haptics.heavy()
            if camera.isRecording { camera.stopRecording() }
            else { camera.startRecording(matchId: camera.currentMatchId) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mixCamActionToggleAiPtz)) { _ in
            Haptics.tap()
            showAiFraming.toggle()
        }
        .sheet(isPresented: $showRecordingsSheet) {
            RecordingsView()
        }
        .sheet(isPresented: $showInstantReplaySheet) {
            InstantReplaySheet(initialWindowSec: Double(activePlugin.windowSec))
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
                    Section("Режим работы телефона") {
                        Picker("Режим", selection: $appMode) {
                            Text("Камера").tag("camera")
                            Text("Кам + Пульт").tag("hybrid")
                            Text("Только пульт").tag("console")
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: appMode) { _, mode in
                            if mode == "console" {
                                camera.pauseSession()
                                showMiniConsole = true
                            } else {
                                camera.resumeSession()
                                if mode == "camera" { showMiniConsole = false }
                                if mode == "hybrid" { showMiniConsole = true }
                            }
                        }
                        Button {
                            showConnectSheet = false
                            showRecordingsSheet = true
                        } label: {
                            Label("📁 Открыть записи (MP4 / Фото)", systemImage: "film.stack")
                        }
                        Button {
                            showConnectSheet = false
                            showStudioSheet = true
                        } label: {
                            Label("🖥 Открыть ПК-версию (для iPad)", systemImage: "rectangle.on.rectangle")
                        }
                    }
                    Section("Прямой эфир PGM с хоста (YouTube / VK)") {
                        Picker("Площадка", selection: $outgestPreset) {
                            Text("YouTube").tag("youtube")
                            Text("VK").tag("vk")
                            Text("Свой URL").tag("custom")
                        }
                        .pickerStyle(.segmented)
                        if outgestPreset == "custom" {
                            TextField("rtmp:// / srt:// / udp:// URL", text: $outgestCustomUrl)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        SecureField("Ключ трансляции (Stream Key)", text: $outgestKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button {
                            Haptics.heavy()
                            if localHub.pgmOutgestActive {
                                localHub.stopPgmOutgest()
                            } else {
                                if !localHub.isRunning {
                                    localHub.mixer.setTargetFps(mixerFps)
                                    localHub.start(port: 8080)
                                }
                                let key = outgestKey.trimmingCharacters(in: .whitespacesAndNewlines)
                                let targetUrl: String
                                let label: String
                                switch outgestPreset {
                                case "vk":
                                    targetUrl = key.isEmpty ? "rtmp://ovsu.okcdn.ru/input" : "rtmp://ovsu.okcdn.ru/input/\(key)"
                                    label = "VK"
                                case "custom":
                                    targetUrl = outgestCustomUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                                    label = "RTMP/SRT"
                                default:
                                    targetUrl = key.isEmpty ? "rtmp://a.rtmp.youtube.com/live2" : "rtmp://a.rtmp.youtube.com/live2/\(key)"
                                    label = "YouTube"
                                }
                                localHub.startPgmOutgest(urlString: targetUrl, label: label)
                            }
                        } label: {
                            Label(
                                localHub.pgmOutgestActive ? "Остановить PGM-эфир (\(localHub.pgmOutgestTarget))" : "Запустить PGM-эфир без ПК",
                                systemImage: localHub.pgmOutgestActive ? "stop.circle.fill" : "dot.radiowaves.left.and.right"
                            )
                            .foregroundStyle(localHub.pgmOutgestActive ? .red : .green)
                        }
                        if localHub.pgmOutgestActive {
                            Text(String(format: "Передано PGM: %.2f МБ · слот К%d", Double(localHub.pgmOutgestBytes) / 1_048_576.0, localHub.pgmSlot))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Section("Активный плагин (9 видов спорта и игр)") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 6)], spacing: 6) {
                            ForEach(MixCamPluginProfile.all) { p in
                                let selected = (p.id == activePluginId)
                                Button {
                                    Haptics.tap()
                                    activePluginId = p.id
                                    hudToastText = "Плагин: \(p.name) (\(p.heroLabel))"
                                } label: {
                                    Text(p.name)
                                        .font(.system(size: 11, weight: .bold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                        .frame(maxWidth: .infinity, minHeight: 32)
                                        .background(selected ? Color.purple : Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
                                        .foregroundStyle(selected ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Text("Кнопка быстрого повтора и тег события меняются автоматически под выбранную дисциплину: сейчас \(activePlugin.heroLabel).")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Button {
                            Haptics.heavy()
                            ws.homeScore = 0
                            ws.awayScore = 0
                            ws.homeFouls = 0
                            shotClockSec = 24
                            shotClockRunning = false
                            ws.sendQuickCommand(type: "score.update", payload: ["home_score": 0, "away_score": 0, "home_fouls": 0, "clock_running": false, "shot_clock_sec": 24])
                            if !camera.isRecording {
                                camera.startRecording(matchId: camera.currentMatchId)
                            }
                            camera.isOrientationLocked = true
                            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                                let mask: UIInterfaceOrientationMask = scene.interfaceOrientation.isLandscape ? .landscape : .portrait
                                scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
                            }
                            hudToastText = "Чистый старт: \(activePlugin.name) · 0:0 · REC · 🔒"
                            showConnectSheet = false
                        } label: {
                            Label("Чистый старт матча (0:0 + REC + 🔒)", systemImage: "flag.checkered")
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 36)
                                .background(Color.green.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        Toggle("Упрощённый экран (REC, AE/AF, 1×/2×, \(activePlugin.heroLabel))", isOn: $simpleOperatorMode)
                            .font(.subheadline)
                    }
                    Section("Оптимизация под iPhone 16e (A18)") {
                        Button {
                            Haptics.tap()
                            useHevc = true
                            mixerFps = 60
                            localHub.mixer.setTargetFps(60)
                            camera.targetFPS = 60
                            camera.requestAndStart(fps: 60)
                            camera.setAutoFocusEnabled(true)
                            aiController.maxZoom = 2.0
                            hudToastText = "Профиль iPhone 16e: HEVC · 1080p60 · 1×/2×"
                            showConnectSheet = false
                        } label: {
                            Label("Применить профиль iPhone 16e (A18)", systemImage: "bolt.shield.fill")
                                .foregroundStyle(.green)
                        }
                        Text("Ставит HEVC 1080p60 (меньше нагрев и вдвое ниже трафик), AF авто и ограничивает AI PTZ по 48 МП Fusion-кропу (1.0×–2.0×). Для Action Button в Настройках iOS выберите «Быстрые команды → MixCam».")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Section("Автономный режим (Телефон = сервер)") {
                        Toggle("Режим хоста без ПК (порт 8080)", isOn: Binding(
                            get: { localHub.isRunning },
                            set: { on in
                                if on {
                                    localHub.mixer.setTargetFps(mixerFps)
                                    localHub.start(port: 8080)
                                } else {
                                    localHub.stop()
                                }
                            }
                        ))
                        HStack(spacing: 10) {
                            ForEach([60, 30], id: \.self) { fps in
                                let active = (mixerFps == fps)
                                Button {
                                    Haptics.tap()
                                    mixerFps = fps
                                    localHub.mixer.setTargetFps(fps)
                                    camera.targetFPS = Int32(fps)
                                    camera.requestAndStart(fps: Int32(fps))
                                } label: {
                                    VStack(spacing: 3) {
                                        Text("1080p\(fps)")
                                            .font(.system(size: 16, weight: .black))
                                        Text(fps == 60 ? "Плавно · спорт" : "Меньше нагрев · 2+ ч")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .opacity(0.85)
                                    }
                                    .foregroundStyle(active ? .black : .white)
                                    .frame(maxWidth: .infinity, minHeight: 58)
                                    .background(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .fill(active ? (fps == 60 ? Color.green : Color.yellow) : Color.white.opacity(0.08))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .stroke(active ? Color.clear : Color.white.opacity(0.18), lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                        Text(localHub.isRunning ? "Подключайте другие камеры на: \(localHub.localIp):\(localHub.port) · Камер онлайн: \(localHub.connectedPeers)" : "Включите, чтобы этот iPhone стал главным пультом/хабом без ПК и Docker.")
                            .font(.caption2)
                            .foregroundStyle(localHub.isRunning ? .cyan : .secondary)
                    }
                    Section("Control Plane (MixCam Control v0.1)") {
                        TextField("IP ПК / пульта", text: $ws.serverHost)
                            .keyboardType(.URL)
                        TextField("Порт (8080 WS / 8443 WSS)", value: $ws.port, format: .number.grouping(.never))
                            .keyboardType(.numberPad)
                        Stepper("Слот камеры: \(ws.slot)", value: $ws.slot, in: 1...9)
                        Toggle("Использовать TLS (wss://)", isOn: $ws.useTls)
                        SecureField("Токен / JWT из QR-инвайта", text: $ws.token)
                    }
                    Section("SRT Поток (MediaMTX)") {
                        TextField("SRT Порт (8890)", value: $srtPort, format: .number.grouping(.never))
                            .keyboardType(.numberPad)
                        SecureField("SRT Пароль (publish pass)", text: $srtPassphrase)
                        Toggle("Использовать HEVC (H.265)", isOn: $useHevc)
                    }
                    Section("Микрофон") {
                        Picker("Аудиовход", selection: Binding(
                            get: { camera.selectedMicUid },
                            set: { camera.selectMicrophone(uid: $0) }
                        )) {
                            ForEach(camera.availableMicrophones, id: \.uid) { mic in
                                Text(mic.portName).tag(mic.uid)
                            }
                        }
                        Button("↻ Обновить список микрофонов") {
                            camera.refreshMicrophones()
                        }
                    }
                    Section("Автопоиск MixStudio (Bonjour)") {
                        Button(bonjour.isSearching ? "⏹ Остановить поиск" : "🔍 Найти MixStudio в Wi-Fi") {
                            if bonjour.isSearching { bonjour.stop() } else { bonjour.start() }
                        }
                        ForEach(bonjour.services) { svc in
                            Button("\(svc.name) (\(svc.host):\(svc.port))") {
                                ws.serverHost = svc.host
                                ws.port = svc.port
                                ws.useTls = false
                                ws.saveSettings()
                                bonjour.stop()
                            }
                        }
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
                    Section("Обновление MixCam") {
                        let installedVer = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.5.0"
                        let installedBuild = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "1"
                        HStack {
                            Text("Установлена")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("v\(installedVer) (build \(installedBuild))")
                                .font(.caption.monospaced().bold())
                                .foregroundStyle(.white)
                        }
                        Button("↻ Проверить новую версию на GitHub") {
                            checkLatestRelease()
                        }
                        if let ver = latestVersionText {
                            Text(ver)
                                .font(.caption.monospaced())
                                .foregroundStyle(ver.contains("доступно") ? .orange : .green)
                        }
                        if let dl = latestDownloadUrl {
                            Link("⬇ Скачать свежий MixCam-unsigned.ipa", destination: dl)
                                .font(.caption.bold())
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

    private func checkLatestRelease() {
        guard let url = URL(string: "https://github.com/saybeper-png/mixcam-mixstudio/releases/download/latest-ios/altstore-source.json") else { return }
        latestVersionText = "Проверка..."
        URLSession.shared.dataTask(with: url) { data, _, err in
            guard let data, err == nil,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let apps = json["apps"] as? [[String: Any]],
                  let versions = apps.first?["versions"] as? [[String: Any]],
                  let latest = versions.first,
                  let v = latest["version"] as? String else {
                Task { @MainActor in
                    self.latestVersionText = "Не удалось проверить"
                }
                return
            }
            let dlStr = latest["downloadURL"] as? String
            let installedVer = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.5.0"
            let suffix = (v == installedVer) ? " · актуальна ✓" : " · доступно обновление ↑"
            Task { @MainActor in
                self.latestVersionText = "Последняя на GitHub: v\(v)\(suffix)"
                if let dlStr { self.latestDownloadUrl = URL(string: dlStr) }
            }
        }.resume()
    }
}

private func computeLumaHistogram(jpegData: Data, binCount: Int) -> [Double] {
    guard binCount > 0,
          let uiImage = UIImage(data: jpegData),
          let cgImage = uiImage.cgImage else { return [] }
    let w = min(64, max(8, cgImage.width / 4))
    let h = min(36, max(8, cgImage.height / 4))
    var raw = [UInt8](repeating: 0, count: w * h * 4)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: &raw,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: w * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return [] }
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
    var bins = [Double](repeating: 0.0, count: binCount)
    var i = 0
    while i < raw.count {
        let r = Double(raw[i])
        let g = Double(raw[i + 1])
        let b = Double(raw[i + 2])
        let luma = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
        let idx = min(binCount - 1, max(0, Int(luma * Double(binCount))))
        bins[idx] += 1.0
        i += 4
    }
    let peak = bins.max() ?? 1.0
    if peak <= 0 { return bins }
    return bins.map { $0 / peak }
}
