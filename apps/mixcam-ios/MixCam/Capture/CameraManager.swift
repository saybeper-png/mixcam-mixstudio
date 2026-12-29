@preconcurrency import AVFoundation
import Combine
import CoreImage
import Darwin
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

private final class CapturePipelineState: @unchecked Sendable {
    private let lock = NSLock()
    private var _isStreaming = false
    private var _isRecording = false
    private var _targetFps: Double = 60.0
    private var _windowStartNs: UInt64 = 0
    private var _windowFrames: Int = 0
    private var _fpsAvg: Double = 60.0
    private var _fpsDrop: Double = 0.0
    private var _lastThumbNs: UInt64 = 0
    private var _lastScopeNs: UInt64 = 0
    private var _lastAiNs: UInt64 = 0
    private var _scopeEnabled: Bool = false
    private var _aiEnabled: Bool = false
    private let _ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let _scopeFilter = ScopeOverlayFilter()
    private let _visionTracker = VisionBallTracker()
    private var _onThumb: ((Data) -> Void)?
    private var _onScopeImage: ((UIImage?) -> Void)?
    private var _onAiTarget: (@Sendable (VisionTargetResult) -> Void)?

    func setAiConfig(enabled: Bool, cb: (@Sendable (VisionTargetResult) -> Void)?) {
        lock.withLock {
            _aiEnabled = enabled
            _onAiTarget = cb
        }
    }

    func processAiIfDue(nowNs: UInt64, sampleBuffer: CMSampleBuffer) {
        let cb: (@Sendable (VisionTargetResult) -> Void)? = lock.withLock {
            guard _aiEnabled, let targetCb = _onAiTarget else { return nil }
            if _lastAiNs != 0 && (nowNs &- _lastAiNs) < 66_000_000 { // ~15 fps on Neural Engine
                return nil
            }
            _lastAiNs = nowNs
            return targetCb
        }
        guard let cb, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        _visionTracker.processFrame(pixelBuffer: pb, completion: cb)
    }

    func setThumbnailCallback(_ cb: ((Data) -> Void)?) {
        lock.withLock { _onThumb = cb }
    }

    func setScopeConfig(enabled: Bool, cb: ((UIImage?) -> Void)?) {
        lock.withLock {
            _scopeEnabled = enabled
            _onScopeImage = cb
        }
    }

    func shouldEmitScope(nowNs: UInt64) -> ((UIImage?) -> Void)? {
        lock.withLock {
            guard _scopeEnabled, let cb = _onScopeImage else { return nil }
            if _lastScopeNs != 0 && (nowNs &- _lastScopeNs) < 125_000_000 { // ~8 fps
                return nil
            }
            _lastScopeNs = nowNs
            return cb
        }
    }

    func renderScope(from sampleBuffer: CMSampleBuffer) -> UIImage? {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        return _scopeFilter.renderScopeOverlay(from: CIImage(cvPixelBuffer: pb), enableZebra: true, enablePeaking: true)
    }

    func shouldEmitThumbnail(nowNs: UInt64) -> ((Data) -> Void)? {
        lock.withLock {
            guard let cb = _onThumb else { return nil }
            if _lastThumbNs != 0 && (nowNs &- _lastThumbNs) < 100_000_000 { // ~10 fps smooth proxy
                return nil
            }
            _lastThumbNs = nowNs
            return cb
        }
    }

    func makeThumbnailJpeg(from sampleBuffer: CMSampleBuffer) -> Data? {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        let ci = CIImage(cvPixelBuffer: pb)
        let extent = ci.extent
        guard extent.width > 0 && extent.height > 0 else { return nil }
        let scale = min(1.0, 320.0 / max(extent.width, extent.height))
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = _ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.38)
    }

    var isStreaming: Bool {
        get { lock.withLock { _isStreaming } }
        set { lock.withLock { _isStreaming = newValue } }
    }

    var isRecording: Bool {
        get { lock.withLock { _isRecording } }
        set { lock.withLock { _isRecording = newValue } }
    }

    func setTargetFps(_ fps: Double) {
        lock.withLock {
            _targetFps = fps
            _fpsAvg = fps
            _fpsDrop = 0.0
            _windowStartNs = 0
            _windowFrames = 0
        }
    }

    func recordVideoFrame(nowNs: UInt64) {
        lock.withLock {
            if _windowStartNs == 0 {
                _windowStartNs = nowNs
                _windowFrames = 1
                return
            }
            _windowFrames += 1
            let elapsedNs = nowNs &- _windowStartNs
            if elapsedNs >= 1_000_000_000 {
                let actual = Double(_windowFrames) / (Double(elapsedNs) / 1_000_000_000.0)
                _fpsAvg = (actual * 10.0).rounded() / 10.0
                _fpsDrop = max(0.0, ((_targetFps - actual) * 10.0).rounded() / 10.0)
                _windowStartNs = nowNs
                _windowFrames = 0
            }
        }
    }

    func snapshotFps() -> (avg: Double, drop: Double) {
        lock.withLock { (_fpsAvg, _fpsDrop) }
    }
}

@MainActor
final class CameraManager: NSObject, ObservableObject {
    @Published var isSessionRunning = false
    @Published var isRecording = false
    @Published var isStreaming = false
    @Published var targetFPS: Int32 = 60
    @Published var tallyState: TallyState = .off {
        didSet {
            if tallyState != oldValue && isStreaming {
                let targetBps = (tallyState == .pgm) ? 5_500_000 : 600_000
                videoEncoder.updateBitrate(bps: targetBps)
                currentBitrateMbps = Double(targetBps) / 1_000_000.0
                srtStatusMessage = (tallyState == .pgm)
                    ? "SRT PGM HIGH: 5.5 Mbps"
                    : "SRT PROXY: 0.6 Mbps"
            }
        }
    }
    @Published var isOledLockMode = false
    @Published var isAeAfLocked = false
    @Published var isAutoFocusEnabled = true
    @Published var zoomFactor: CGFloat = 1.0
    @Published var isFrontCamera = false
    @Published var audioLevelPct: Double = 0.0
    @Published var audioPeakPct: Double = 0.0
    @Published var recordingElapsedSec: Int = 0
    @Published var isOrientationLocked = false
    @Published var availableMicrophones: [AVAudioSessionPortDescription] = []
    @Published var selectedMicUid: String = ""
    @Published var batteryPercent: Double = 100.0
    @Published var thermalLabel: String = "Норма"
    @Published var thermalWireState: String = "nominal"
    @Published var thermalAutoThrottled: Bool = false
    @Published var estimatedTempC: Double = 34.0
    @Published var cpuUsagePercent: Double = 0.0
    @Published var scopeOverlayImage: UIImage?
    private var cpuTimer: Timer?
    @Published var aiDetectedCount: Int = 0
    @Published var aiTrackingSource: String = "idle"

    func setAiTrackingEnabled(_ enabled: Bool, onTarget: @escaping @Sendable (VisionTargetResult) -> Void) {
        pipelineState.setAiConfig(enabled: enabled) { [weak self] res in
            Task { @MainActor [weak self] in
                self?.aiDetectedCount = res.detectedCount
                self?.aiTrackingSource = res.source
            }
            onTarget(res)
        }
        if !enabled {
            aiDetectedCount = 0
            aiTrackingSource = "idle"
        }
    }

    func setScopeOverlayEnabled(_ enabled: Bool) {
        pipelineState.setScopeConfig(enabled: enabled) { [weak self] img in
            Task { @MainActor [weak self] in
                self?.scopeOverlayImage = img
            }
        }
        if !enabled {
            scopeOverlayImage = nil
        }
    }

    func setPreviewThumbnailHandler(_ handler: ((Data) -> Void)?) {
        pipelineState.setThumbnailCallback(handler)
    }
    @Published var currentMatchId: String?
    @Published var lastRecordingSummary: String?
    @Published var lastRecordingSavedMB: Double?
    @Published var srtBytesSent: Int64 = 0
    @Published var currentBitrateMbps: Double = 6.0
    @Published var srtStatusMessage: String = "SRT: Ожидание"
    @Published var activeCueText: String?
    @Published var permissionError: String?

    private var abr = AbrController(initialBitrateBps: 6_000_000)
    private var latestRttMs: Double = 20.0

    nonisolated let session = AVCaptureSession()
    private nonisolated(unsafe) var videoDevice: AVCaptureDevice?
    private nonisolated(unsafe) var videoDataOutput: AVCaptureVideoDataOutput?
    private nonisolated(unsafe) var audioDataOutput: AVCaptureAudioDataOutput?
    private let sessionQueue = DispatchQueue(label: "com.mixcam.capture.session")
    private let outputQueue = DispatchQueue(label: "com.mixcam.capture.output")
    private let audioQueue = DispatchQueue(label: "com.mixcam.capture.audio")
    private nonisolated let videoEncoder = VideoToolboxEncoder()
    private nonisolated let recorder = FragmentedMp4Recorder()
    private nonisolated let srtTransport = SrtTransportAdapter()
    private nonisolated let pipelineState = CapturePipelineState()
    private var statsTimer: Timer?
    private var recTimer: Timer?
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []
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
        pipelineState.setTargetFps(Double(fps))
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
            if let audioDev = AVCaptureDevice.default(for: .audio),
               let audioIn = try? AVCaptureDeviceInput(device: audioDev),
               self.session.canAddInput(audioIn) {
                self.session.addInput(audioIn)
            }
            self.videoDevice = device
            self.applyCFRLock(device: device, fps: fps)

            let videoOutput = AVCaptureVideoDataOutput()
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            ]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: self.outputQueue)
            if self.session.canAddOutput(videoOutput) {
                self.session.addOutput(videoOutput)
                self.videoDataOutput = videoOutput
            }

            let audioOutput = AVCaptureAudioDataOutput()
            audioOutput.setSampleBufferDelegate(self, queue: self.audioQueue)
            if self.session.canAddOutput(audioOutput) {
                self.session.addOutput(audioOutput)
                self.audioDataOutput = audioOutput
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

    func refreshMicrophones() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .videoRecording, options: [.allowBluetooth, .defaultToSpeaker])
        availableMicrophones = session.availableInputs ?? []
        if selectedMicUid.isEmpty, let first = availableMicrophones.first {
            selectedMicUid = first.uid
        }
    }

    func selectMicrophone(uid: String) {
        let session = AVAudioSession.sharedInstance()
        guard let target = (session.availableInputs ?? []).first(where: { $0.uid == uid }) else { return }
        try? session.setPreferredInput(target)
        selectedMicUid = target.uid
    }

    func setZoom(_ factor: CGFloat) {
        guard let device = videoDevice else { return }
        let maxZ = min(5.0, device.activeFormat.videoMaxZoomFactor)
        let clamped = max(1.0, min(maxZ, factor))
        zoomFactor = clamped
        sessionQueue.async {
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.videoZoomFactor = clamped
            } catch {
                print("[MixCam] Ошибка zoom: \(error)")
            }
        }
    }

    func focusAt(normalizedPoint: CGPoint) {
        guard let device = videoDevice else { return }
        sessionQueue.async {
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = normalizedPoint
                    device.focusMode = .autoFocus
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = normalizedPoint
                    device.exposureMode = .autoExpose
                }
            } catch {
                print("[MixCam] Ошибка tap-to-focus: \(error)")
            }
        }
    }

    func switchCameraPosition() {
        let wantFront = !isFrontCamera
        isFrontCamera = wantFront
        let position: AVCaptureDevice.Position = wantFront ? .front : .back
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard let newDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
                  let newInput = try? AVCaptureDeviceInput(device: newDevice) else { return }
            self.session.beginConfiguration()
            if let oldVideoInput = self.session.inputs.compactMap({ $0 as? AVCaptureDeviceInput }).first(where: { $0.device.hasMediaType(.video) }) {
                self.session.removeInput(oldVideoInput)
            }
            if self.session.canAddInput(newInput) {
                self.session.addInput(newInput)
                self.videoDevice = newDevice
                self.applyCFRLock(device: newDevice, fps: self.targetFPS)
            }
            self.session.commitConfiguration()
            Task { @MainActor in
                self.zoomFactor = 1.0
            }
        }
    }

    func setManualExposure(iso: Float, shutterDenom: Int32) {
        guard let device = videoDevice else { return }
        sessionQueue.async {
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                let clampedIso = max(device.activeFormat.minISO, min(device.activeFormat.maxISO, iso))
                let rawDur = CMTime(value: 1, timescale: max(30, shutterDenom))
                let minDur = device.activeFormat.minExposureDuration
                let maxDur = device.activeFormat.maxExposureDuration
                let clampedDur = CMTimeClampToRange(rawDur, range: CMTimeRange(start: minDur, end: maxDur))
                if device.isExposureModeSupported(.custom) {
                    device.setExposureModeCustom(duration: clampedDur, iso: clampedIso)
                }
            } catch {
                print("[MixCam] Ошибка manual ISO/Shutter: \(error)")
            }
        }
    }

    func setAutoFocusEnabled(_ enabled: Bool) {
        isAutoFocusEnabled = enabled
        guard let device = videoDevice else { return }
        sessionQueue.async {
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if enabled {
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                } else {
                    if device.isFocusModeSupported(.locked) {
                        device.focusMode = .locked
                    }
                }
            } catch {
                // ignore config error
            }
        }
    }

    func applyRemoteControl(param: String, value: Double) {
        guard let device = videoDevice else { return }
        sessionQueue.async {
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                switch param {
                case "zoom":
                    let maxZoom = min(5.0, Double(device.activeFormat.videoMaxZoomFactor))
                    device.videoZoomFactor = CGFloat(max(1.0, min(maxZoom, value)))
                case "ev":
                    let clamped = Float(max(Double(device.minExposureTargetBias), min(Double(device.maxExposureTargetBias), value)))
                    device.setExposureTargetBias(clamped)
                case "focus":
                    if device.isFocusModeSupported(.locked) {
                        let lensPos = Float(max(0.0, min(1.0, value / 100.0)))
                        device.setFocusModeLocked(lensPosition: lensPos)
                        Task { @MainActor [weak self] in self?.isAutoFocusEnabled = false }
                    }
                case "wb":
                    if device.isWhiteBalanceModeSupported(.locked) {
                        let temp = Float(max(2500.0, min(8000.0, value)))
                        let tempTint = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: temp, tint: 0)
                        let gains = device.deviceWhiteBalanceGains(for: tempTint)
                        let maxG = device.maxWhiteBalanceGain
                        let safeGains = AVCaptureDevice.WhiteBalanceGains(
                            redGain: max(1.0, min(maxG, gains.redGain)),
                            greenGain: max(1.0, min(maxG, gains.greenGain)),
                            blueGain: max(1.0, min(maxG, gains.blueGain))
                        )
                        device.setWhiteBalanceModeLocked(with: safeGains)
                    }
                default:
                    break
                }
            } catch {
                print("[MixCam] Ошибка camera.control \(param): \(error)")
            }
        }
    }

    func showCue(text: String, durationMs: Int) {
        activeCueText = text
        let sec = Double(max(500, min(15000, durationMs))) / 1000.0
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(sec))
            if self.activeCueText == text {
                self.activeCueText = nil
            }
        }
    }

    func startStreaming(
        host: String,
        port: Int = 8890,
        slot: Int,
        passphrase: String,
        profile: VideoCodecProfile = .h2641080p60
    ) {
        guard !isStreaming else { return }
        guard let srtUrl = SrtUrlBuilder.makePublishURL(
            host: host,
            port: port,
            slot: slot,
            passphrase: passphrase
        ) else {
            srtStatusMessage = "SRT: неверный URL/слот"
            return
        }

        let fps = Int(targetFPS)
        let isHevc = (profile == .hevc1080p60)
        do {
            try videoEncoder.configure(profile: profile, width: 1920, height: 1080, fps: fps)
        } catch {
            srtStatusMessage = "VideoToolbox ошибка: \(error.localizedDescription)"
            return
        }

        let transport = self.srtTransport
        videoEncoder.onEncodedChunk = { chunk in
            Task {
                try? await transport.sendVideoChunk(chunk)
            }
        }

        Task {
            await transport.configureCodec(isHevc: isHevc)
            do {
                try await transport.connect(url: srtUrl)
                await MainActor.run {
                    self.pipelineState.isStreaming = true
                    self.isStreaming = true
                    self.srtStatusMessage = "SRT: LIVE cam\(slot)"
                    self.startStatsTimer()
                }
            } catch {
                await MainActor.run {
                    self.videoEncoder.stop()
                    self.pipelineState.isStreaming = false
                    self.isStreaming = false
                    self.srtStatusMessage = "SRT ошибка: \(error.localizedDescription)"
                }
            }
        }
    }

    func stopStreaming() {
        pipelineState.isStreaming = false
        isStreaming = false
        statsTimer?.invalidate()
        statsTimer = nil
        videoEncoder.onEncodedChunk = nil
        videoEncoder.stop()
        let transport = self.srtTransport
        Task {
            await transport.disconnect()
            await MainActor.run {
                self.srtStatusMessage = "SRT: Остановлен"
            }
        }
    }

    func updateNetworkRtt(_ rttMs: Double) {
        latestRttMs = max(0.0, rttMs)
    }

    private func startStatsTimer() {
        statsTimer?.invalidate()
        let transport = self.srtTransport
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task {
                let snap = await transport.statsSnapshot()
                await MainActor.run {
                    guard let self else { return }
                    self.srtBytesSent = snap.sentBytes
                    if self.isStreaming {
                        let fpsSnap = self.pipelineState.snapshotFps()
                        if let nextBps = self.abr.update(rttMs: self.latestRttMs, fpsDrop: fpsSnap.drop) {
                            self.videoEncoder.updateBitrate(bps: nextBps)
                            let mbps = Double(nextBps) / 1_000_000.0
                            self.currentBitrateMbps = mbps
                            self.srtStatusMessage = String(format: "SRT ABR: %.1f Mbps", mbps)
                        }
                    }
                }
            }
        }
    }

    func startRecording(matchId: String?) {
        let resolvedMatchId = (matchId?.isEmpty == false ? matchId : nil) ?? "local_match"
        currentMatchId = resolvedMatchId
        let tcStart = ISO8601DateFormatter().string(from: Date())
        do {
            try recorder.start(matchId: resolvedMatchId, tcStart: tcStart, width: 1920, height: 1080)
            pipelineState.isRecording = true
            isRecording = true
            recordingElapsedSec = 0
            recTimer?.invalidate()
            recTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.recordingElapsedSec += 1
                }
            }
        } catch {
            pipelineState.isRecording = false
            isRecording = false
            permissionError = "Ошибка fMP4 записи: \(error.localizedDescription)"
        }
    }

    func pauseSession() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
            Task { @MainActor in self.isSessionRunning = false }
        }
    }

    func resumeSession() {
        sessionQueue.async { [weak self] in
            guard let self, !self.session.isRunning else { return }
            self.session.startRunning()
            let running = self.session.isRunning
            Task { @MainActor in self.isSessionRunning = running }
        }
    }

    func stopRecording() {
        pipelineState.isRecording = false
        isRecording = false
        recTimer?.invalidate()
        recTimer = nil
        recordingElapsedSec = 0
        let rec = self.recorder
        Task {
            if let info = try? await rec.stop() {
                await MainActor.run {
                    let mb = Double(info.bytesWritten) / (1024.0 * 1024.0)
                    self.lastRecordingSavedMB = max(0.1, mb)
                    self.lastRecordingSummary = String(format: "✓ Сохранено: %.1f МБ", max(0.1, mb))
                }
            }
        }
    }

    func currentTelemetry() -> CameraTelemetry {
        updateBattery()
        updateThermal()
        let fpsSnap = pipelineState.snapshotFps()
        return CameraTelemetry(
            fpsAvg: fpsSnap.avg,
            fpsDrop: fpsSnap.drop,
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
        startCpuMonitor()
    }

    private func startCpuMonitor() {
        cpuTimer?.invalidate()
        cpuTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            let pct = Self.sampleProcessCpuPercent()
            Task { @MainActor [weak self] in
                self?.cpuUsagePercent = pct
            }
        }
    }

    private static func sampleProcessCpuPercent() -> Double {
        var threadList: thread_act_array_t?
        var threadCount: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &threadList, &threadCount) == KERN_SUCCESS,
              let list = threadList else {
            return 0.0
        }
        defer {
            let size = vm_size_t(Int(threadCount) * MemoryLayout<thread_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: list), size)
        }
        var totalCpu: Double = 0.0
        for i in 0..<Int(threadCount) {
            var info = thread_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
            let kr = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                    thread_info(list[i], thread_flavor_t(THREAD_BASIC_INFO), intPtr, &count)
                }
            }
            if kr == KERN_SUCCESS && (info.flags & TH_FLAGS_IDLE) == 0 {
                totalCpu += Double(info.cpu_usage) / Double(TH_USAGE_SCALE) * 100.0
            }
        }
        return min(100.0, max(0.0, (totalCpu * 10.0).rounded() / 10.0))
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
            thermalAutoThrottled = false
        case .fair:
            thermalLabel = "Тёплый"
            thermalWireState = "fair"
            estimatedTempC = 38.0
        case .serious:
            thermalLabel = "Нагрев"
            thermalWireState = "serious"
            estimatedTempC = 42.0
            if targetFPS > 30 && !thermalAutoThrottled {
                thermalAutoThrottled = true
                targetFPS = 30
                requestAndStart(fps: 30)
            }
        case .critical:
            thermalLabel = "Критично"
            thermalWireState = "critical"
            estimatedTempC = 46.0
            if targetFPS > 30 && !thermalAutoThrottled {
                thermalAutoThrottled = true
                targetFPS = 30
                requestAndStart(fps: 30)
            }
        @unknown default:
            thermalLabel = "Неизв."
            thermalWireState = "unknown"
            estimatedTempC = 35.0
        }
    }
}

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }
        let mediaType = CMFormatDescriptionGetMediaType(formatDesc)

        if mediaType == kCMMediaType_Video {
            let nowNs = DispatchTime.now().uptimeNanoseconds
            pipelineState.recordVideoFrame(nowNs: nowNs)
            if pipelineState.isStreaming {
                videoEncoder.encode(sampleBuffer: sampleBuffer)
            }
            if pipelineState.isRecording {
                recorder.appendVideoSample(sampleBuffer)
            }
            if let cb = pipelineState.shouldEmitThumbnail(nowNs: nowNs),
               let jpeg = pipelineState.makeThumbnailJpeg(from: sampleBuffer) {
                cb(jpeg)
            }
            if let scopeCb = pipelineState.shouldEmitScope(nowNs: nowNs) {
                scopeCb(pipelineState.renderScope(from: sampleBuffer))
            }
            pipelineState.processAiIfDue(nowNs: nowNs, sampleBuffer: sampleBuffer)
        } else if mediaType == kCMMediaType_Audio {
            if let block = CMSampleBufferGetDataBuffer(sampleBuffer) {
                var totalLen = 0
                var dataPtr: UnsafeMutablePointer<Int8>?
                if CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLen, dataPointerOut: &dataPtr) == noErr,
                   let ptr = dataPtr, totalLen >= 2 {
                    let count = min(512, totalLen / 2)
                    let samples = ptr.withMemoryRebound(to: Int16.self, capacity: count) { $0 }
                    var sumSq: Double = 0
                    for i in 0..<count {
                        let s = Double(samples[i]) / 32768.0
                        sumSq += s * s
                    }
                    let rms = sqrt(sumSq / Double(max(1, count)))
                    let pct = min(100.0, max(0.0, rms * 280.0))
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.audioLevelPct = pct
                        if pct >= self.audioPeakPct {
                            self.audioPeakPct = pct
                        } else {
                            self.audioPeakPct = max(pct, self.audioPeakPct - 2.5)
                        }
                    }
                }
            }
            if pipelineState.isRecording {
                recorder.appendAudioSample(sampleBuffer)
            }
        }
    }
}
