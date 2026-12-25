import AVFoundation
import Combine
import Foundation
import UIKit

enum TallyState: String {
    case off = "OFF"
    case pvw = "PVW"
    case pgm = "PGM"
}

struct CameraTelemetry {
    let fpsAvg: Double
    let fpsDrop: Double
    let tempC: Double
    let batPct: Double
    let tempSource: String
    let thermalState: String
}

@MainActor
final class CameraManager: NSObject, ObservableObject {
    @Published var isSessionRunning = false
    @Published var isRecording = false
    @Published var targetFPS: Int32 = 60
    @Published var tallyState: TallyState = .off
    @Published var isOledLockMode = false
    @Published var isAeAfLocked = false
    @Published var batteryPercent: Double = 100.0
    @Published var thermalLabel: String = "Норма"
    @Published var thermalWireState: String = "nominal"
    @Published var estimatedTempC: Double = 34.0
    @Published var currentMatchId: String?
    @Published var permissionError: String?

    let session = AVCaptureSession()
    private var videoDevice: AVCaptureDevice?
    private let sessionQueue = DispatchQueue(label: "com.mixcam.capture.session")
    private let outputQueue = DispatchQueue(label: "com.mixcam.capture.output")
    private var observers: [NSObjectProtocol] = []
    private var previousBrightness: CGFloat?

    override init() {
        super.init()
        UIDevice.current.isBatteryMonitoringEnabled = true
        updateBattery()
        updateThermal()
        registerSystemObservers()
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func setOledLockMode(_ enabled: Bool) {
        if enabled == isOledLockMode { return }
        if enabled {
            previousBrightness = UIScreen.main.brightness
            UIScreen.main.brightness = 0.02
        } else if let prev = previousBrightness {
            UIScreen.main.brightness = prev
            previousBrightness = nil
        }
        isOledLockMode = enabled
    }

    func requestAndStart(fps: Int32 = 60) {
        Task {
            let camGranted = await AVCaptureDevice.requestAccess(for: .video)
            let micGranted = await AVCaptureDevice.requestAccess(for: .audio)
            guard camGranted else {
                self.permissionError = "Нет доступа к камере"
                return
            }
            if !micGranted {
                self.permissionError = "Нет доступа к микрофону (видео без звука)"
            }
            self.configureAndStart(fps: fps)
        }
    }

    func configureAndStart(fps: Int32 = 60) {
        targetFPS = fps
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.session.beginConfiguration()
            self.session.sessionPreset = .hd1920x1080

            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                return
            }

            if self.session.inputs.isEmpty {
                self.session.addInput(input)
            }
            self.videoDevice = device
            self.applyCFRLock(device: device, fps: fps)

            let videoOutput = AVCaptureVideoDataOutput()
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            ]
            // Drop late frames while encoder hook is not yet attached to avoid buffer bloat
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: self.outputQueue)
            if self.session.canAddOutput(videoOutput) {
                self.session.addOutput(videoOutput)
            }

            self.session.commitConfiguration()
            self.session.startRunning()
            let running = self.session.isRunning

            Task { @MainActor in
                self.isSessionRunning = running
            }
        }
    }

    private nonisolated func applyCFRLock(device: AVCaptureDevice, fps: Int32) {
        let desired = Float64(fps)
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            // Verify active format supports the requested CFR range before locking
            let supportsFps = device.activeFormat.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= desired && desired <= $0.maxFrameRate
            }
            if !supportsFps {
                if let matching = device.formats.first(where: { fmt in
                    let dims = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
                    return dims.width >= 1920 && dims.height >= 1080 &&
                        fmt.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= desired && desired <= $0.maxFrameRate }
                }) {
                    device.activeFormat = matching
                } else {
                    print("[MixCam] Формат не поддерживает \(fps) fps CFR, оставляем текущий диапазон")
                    return
                }
            }

            let duration = CMTime(value: 1, timescale: fps)
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
        } catch {
            print("[MixCam] Не удалось зафиксировать CFR \(fps) fps: \(error)")
        }
    }

    func toggleExposureFocusLock() {
        guard let device = videoDevice else { return }
        // Capture @MainActor state before dispatching to sessionQueue (Swift 6 safe)
        let shouldLock = !isAeAfLocked
        sessionQueue.async { [weak self] in
            guard let self else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if shouldLock {
                    if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
                    if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                    if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
                } else {
                    if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                    if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                    if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
                }
                Task { @MainActor in
                    self.isAeAfLocked = shouldLock
                }
            } catch {
                print("[MixCam] Ошибка блокировки AE/AF/AWB: \(error)")
            }
        }
    }

    func startRecording(matchId: String?) {
        currentMatchId = matchId ?? "local_match"
        isRecording = true
        // TODO (Stage 1): стартовать crash-safe AVAssetWriter (fragmented MP4 / MOV) с единым tc_start.
    }

    func stopRecording() {
        isRecording = false
        // TODO (Stage 1): финализировать fMP4 и посчитать контрольную сумму.
    }

    func currentTelemetry() -> CameraTelemetry {
        updateBattery()
        updateThermal()
        return CameraTelemetry(
            fpsAvg: Double(targetFPS),
            fpsDrop: 0.0,
            tempC: estimatedTempC,
            batPct: batteryPercent,
            tempSource: "thermal_state",
            thermalState: thermalWireState
        )
    }

    private func registerSystemObservers() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIDevice.batteryLevelDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateBattery() }
        })
        observers.append(nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateThermal() }
        })
    }

    private func updateBattery() {
        let level = UIDevice.current.batteryLevel
        batteryPercent = level >= 0 ? Double(round(level * 100)) : 100.0
    }

    private func updateThermal() {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:
            thermalLabel = "Норма"
            thermalWireState = "nominal"
            estimatedTempC = 34.0
        case .fair:
            thermalLabel = "Тёплый"
            thermalWireState = "fair"
            estimatedTempC = 38.0
        case .serious:
            thermalLabel = "Нагрев"
            thermalWireState = "serious"
            estimatedTempC = 42.0
        case .critical:
            thermalLabel = "Критично"
            thermalWireState = "critical"
            estimatedTempC = 46.0
        @unknown default:
            thermalLabel = "Неизв."
            thermalWireState = "unknown"
            estimatedTempC = 35.0
        }
    }
}

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        // TODO (Stage 1 VideoToolbox + libSRT hook):
        // 1. Подать CVPixelBuffer из sampleBuffer в VTCompressionSession (H.264 / HEVC, 10 Мбит/с CBR).
        // 2. Упаковать NAL-юниты в MPEG-TS и отправить по SRT Caller на srt://<host>:8890?streamid=publish:cam<slot>:publisher:<pass>.
        // 3. Параллельно записать копию сэмплов в локальный fMP4 для страховки от обрыва Wi-Fi.
    }
}
