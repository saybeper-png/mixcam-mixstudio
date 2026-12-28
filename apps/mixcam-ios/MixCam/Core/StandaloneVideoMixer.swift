import Combine
import CoreImage
import CoreVideo
import Foundation

public enum MixerTransitionMode: String, Sendable {
    case cut = "CUT"
    case mix = "MIX"
}

public struct MixerSlotStats: Sendable {
    public let slot: Int
    public let bytesReceived: Int64
    public let packetsReceived: Int64
    public let lastPacketMs: Int64
    public let isOnline: Bool
}

public struct MixerStatusSnapshot: Sendable {
    public let running: Bool
    public let pgmSlot: Int
    public let pvwSlot: Int
    public let transition: String
    public let mixProgress: Double
    public let pgmPacketsForwarded: Int64
    public let pgmBytesForwarded: Int64
    public let resolution: String
    public let targetFps: Int
    public let slots: [MixerSlotStats]
}

/// Standalone on-device 1080p60 PGM video mixer & MPEG-TS passthrough switcher.
/// - For raw MPEG-TS/SRT streams pushed via `/api/stream/ts?slot=N`, performs zero-copy
///   PGM packet routing to the outbound `SrtTransportAdapter` / local PGM buffer.
/// - For CoreImage compositing (CUT/MIX crossfade + scoreboard overlay), composites
///   1920x1080 `CVPixelBuffer` frames via GPU-backed `CIContext`.
@available(macOS 10.15, iOS 13.0, *)
public final class StandaloneVideoMixer: ObservableObject {
    public static let outputWidth = 1920
    public static let outputHeight = 1080

    @Published public private(set) var targetFps: Int = 60
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var pgmSlot: Int = 1
    @Published public private(set) var pvwSlot: Int = 2
    @Published public private(set) var transition: MixerTransitionMode = .cut
    @Published public private(set) var mixProgress: Double = 1.0
    @Published public private(set) var pgmBytesForwarded: Int64 = 0
    @Published public private(set) var pgmPacketsForwarded: Int64 = 0
    @Published public private(set) var bitrateMbps: Double = 0.0

    private let lock = NSLock()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var slotBytes: [Int: Int64] = [:]
    private var slotPackets: [Int: Int64] = [:]
    private var slotLastMs: [Int: Int64] = [:]
    private var pgmWindowBytes: Int64 = 0
    private var windowStartMs: Int64 = 0
    private var mixStartMs: Int64 = 0
    private var mixDurationMs: Int64 = 500

    /// Optional outbound callback for raw 188-byte MPEG-TS packets of the active PGM slot.
    public var onPgmTsPacket: ((Data) -> Void)?

    public init() {}

    public func setTargetFps(_ fps: Int) {
        let valid = (fps == 30) ? 30 : 60
        lock.lock()
        let changed = (targetFps != valid)
        lock.unlock()
        if changed || Thread.isMainThread {
            DispatchQueue.main.async {
                self.targetFps = valid
            }
        }
    }

    public func start() {
        lock.lock()
        windowStartMs = Self.nowMs()
        pgmWindowBytes = 0
        lock.unlock()
        DispatchQueue.main.async {
            self.isRunning = true
        }
    }

    public func stop() {
        lock.lock()
        pgmWindowBytes = 0
        lock.unlock()
        DispatchQueue.main.async {
            self.isRunning = false
            self.bitrateMbps = 0.0
        }
    }

    /// Switch the active PGM slot with instant CUT or 500ms MIX transition.
    public func switchPgm(to nextSlot: Int, mode: MixerTransitionMode = .cut, durationMs: Int64 = 500) {
        guard (1...9).contains(nextSlot) else { return }
        let now = Self.nowMs()
        lock.lock()
        if nextSlot != pgmSlot {
            pvwSlot = pgmSlot
            pgmSlot = nextSlot
            transition = mode
            mixDurationMs = max(100, durationMs)
            mixStartMs = now
            mixProgress = (mode == .mix) ? 0.0 : 1.0
        }
        lock.unlock()
        DispatchQueue.main.async {
            self.objectWillChange.send()
        }
    }

    /// Ingest raw MPEG-TS bytes (multiple of 188 bytes) from a camera slot.
    /// Only the active PGM slot's TS packets are forwarded (zero decode/re-encode overhead!).
    public func ingestTsData(slot: Int, data: Data) {
        guard (1...9).contains(slot), !data.isEmpty else { return }
        let now = Self.nowMs()
        let pktCount = Int64(max(1, data.count / MpegTsMuxer.packetSize))
        var shouldForward = false
        var computedMbps: Double?

        lock.lock()
        slotBytes[slot, default: 0] += Int64(data.count)
        slotPackets[slot, default: 0] += pktCount
        slotLastMs[slot] = now

        if isRunning && slot == pgmSlot {
            shouldForward = true
            pgmBytesForwarded += Int64(data.count)
            pgmPacketsForwarded += pktCount
            pgmWindowBytes += Int64(data.count)
            if windowStartMs == 0 { windowStartMs = now }
            let elapsed = now - windowStartMs
            if elapsed >= 1000 {
                computedMbps = (Double(pgmWindowBytes) * 8.0) / (Double(elapsed) * 1000.0)
                pgmWindowBytes = 0
                windowStartMs = now
            }
        }
        lock.unlock()

        if shouldForward {
            onPgmTsPacket?(data)
        }
        if let mbps = computedMbps {
            DispatchQueue.main.async {
                self.bitrateMbps = (mbps * 10.0).rounded() / 10.0
            }
        }
    }

    /// GPU-backed 1080p60 CoreImage crossfade compositor for two `CIImage` sources.
    public func compositeFrame(
        pgmImage: CIImage,
        pvwImage: CIImage?,
        targetBuffer: CVPixelBuffer
    ) {
        let now = Self.nowMs()
        lock.lock()
        let mode = transition
        let start = mixStartMs
        let dur = mixDurationMs
        var progress = 1.0
        if mode == .mix && start > 0 {
            progress = min(1.0, max(0.0, Double(now - start) / Double(dur)))
            mixProgress = progress
        }
        lock.unlock()

        let canvasBounds = CGRect(x: 0, y: 0, width: Self.outputWidth, height: Self.outputHeight)
        let scaledPgm = Self.scaleToFill(pgmImage, in: canvasBounds)

        let outputImage: CIImage
        if mode == .mix, progress < 1.0, let pvwImage {
            let scaledPvw = Self.scaleToFill(pvwImage, in: canvasBounds)
            let alphaFilter = CIFilter(name: "CIDissolveTransition")
            alphaFilter?.setValue(scaledPvw, forKey: kCIInputImageKey)
            alphaFilter?.setValue(scaledPgm, forKey: kCIInputTargetImageKey)
            alphaFilter?.setValue(progress, forKey: kCIInputTimeKey)
            outputImage = alphaFilter?.outputImage ?? scaledPgm
        } else {
            outputImage = scaledPgm
        }

        ciContext.render(outputImage, to: targetBuffer, bounds: canvasBounds, colorSpace: CGColorSpaceCreateDeviceRGB())
    }

    public func statusSnapshot() -> MixerStatusSnapshot {
        let now = Self.nowMs()
        lock.lock()
        defer { lock.unlock() }
        let slots = (1...4).map { s -> MixerSlotStats in
            let last = slotLastMs[s] ?? 0
            return MixerSlotStats(
                slot: s,
                bytesReceived: slotBytes[s] ?? 0,
                packetsReceived: slotPackets[s] ?? 0,
                lastPacketMs: last,
                isOnline: last > 0 && (now - last) < 4000
            )
        }
        return MixerStatusSnapshot(
            running: isRunning,
            pgmSlot: pgmSlot,
            pvwSlot: pvwSlot,
            transition: transition.rawValue,
            mixProgress: mixProgress,
            pgmPacketsForwarded: pgmPacketsForwarded,
            pgmBytesForwarded: pgmBytesForwarded,
            resolution: "\(Self.outputWidth)x\(Self.outputHeight)",
            targetFps: targetFps,
            slots: slots
        )
    }

    private static func scaleToFill(_ image: CIImage, in bounds: CGRect) -> CIImage {
        let src = image.extent
        guard src.width > 0 && src.height > 0 else { return image }
        let sx = bounds.width / src.width
        let sy = bounds.height / src.height
        let scale = max(sx, sy)
        let transformed = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let dx = (bounds.width - transformed.extent.width) / 2.0 - transformed.extent.origin.x
        let dy = (bounds.height - transformed.extent.height) / 2.0 - transformed.extent.origin.y
        return transformed.transformed(by: CGAffineTransform(translationX: dx, y: dy)).cropped(to: bounds)
    }

    private static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000.0)
    }
}
