import AVFoundation
import SwiftUI

struct CameraPreviewLayer: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.videoPreviewLayer.session = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var videoPreviewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}

struct ContentView: View {
    @EnvironmentObject var camera: CameraManager
    @EnvironmentObject var ws: ControlWebSocketClient
    @State private var showConnectSheet = false
    @State private var burnInOffset = CGSize.zero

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
                CameraPreviewLayer(session: camera.session)
                    .ignoresSafeArea()

                VStack {
                    HStack(spacing: 10) {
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
                        Spacer()
                        Text(ws.isConnected ? "WS OK (\(Int(ws.measuredRttMs))ms)" : ws.lastStatus)
                            .foregroundStyle(ws.isConnected ? .green : .orange)
                    }
                    .font(.caption.monospaced())
                    .padding(10)
                    .background(.black.opacity(0.62))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .padding()

                    if let err = camera.permissionError {
                        Text(err)
                            .font(.caption.bold())
                            .padding(8)
                            .background(.red.opacity(0.85))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    Spacer()

                    HStack(spacing: 10) {
                        Button("AE/AF Lock: \(camera.isAeAfLocked ? "ВКЛ" : "ВЫКЛ")") {
                            camera.toggleExposureFocusLock()
                        }
                        Button("OLED Lock") {
                            camera.setOledLockMode(true)
                        }
                        Button("Настройки WS") {
                            showConnectSheet = true
                        }
                        Button(ws.isConnected ? "Откл. WS" : "Подкл. WS") {
                            if ws.isConnected { ws.disconnect() }
                            else if ws.token.isEmpty { showConnectSheet = true }
                            else { ws.connect() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.black.opacity(0.75))
                    .font(.caption.bold())
                    .padding(.bottom, 18)
                }
            }
        }
        .onAppear {
            camera.requestAndStart(fps: 60)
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
                    Section {
                        Button("Подключиться") {
                            showConnectSheet = false
                            ws.connect()
                        }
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
