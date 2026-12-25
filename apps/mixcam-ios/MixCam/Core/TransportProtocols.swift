import Foundation
#if canImport(CoreMedia)
import CoreMedia
#endif

/// Architectural seams from TZ v1.5 Section 24 (enables MOQ / AV2 / libSRT plugins without breaking core).
public enum VideoCodecProfile: String, Sendable {
    case hevc1080p60 = "hevc_1080p60_10mbps"
    case h2641080p60 = "h264_1080p60_6mbps"
    case h2641080p30 = "h264_1080p30_4mbps"
}

public struct EncodedVideoChunk: Sendable {
    public let data: Data
    public let ptsMs: Int64
    public let isKeyFrame: Bool

    public init(data: Data, ptsMs: Int64, isKeyFrame: Bool) {
        self.data = data
        self.ptsMs = ptsMs
        self.isKeyFrame = isKeyFrame
    }
}

public struct FinalizedRecordingInfo: Sendable {
    public let fileURL: URL
    public let sha256Hex: String
    public let bytesWritten: Int64
    public let matchId: String

    public init(fileURL: URL, sha256Hex: String, bytesWritten: Int64, matchId: String) {
        self.fileURL = fileURL
        self.sha256Hex = sha256Hex
        self.bytesWritten = bytesWritten
        self.matchId = matchId
    }
}

public protocol ITransport: Sendable {
    func connect(url: URL) async throws
    func sendVideoChunk(_ chunk: EncodedVideoChunk) async throws
    func disconnect() async
}

public protocol IEncoder: Sendable {
    func configure(profile: VideoCodecProfile, width: Int, height: Int, fps: Int) throws
    func stop()
}

public protocol IRecorder: Sendable {
    func start(matchId: String, tcStart: String, width: Int, height: Int) throws
    func stop() async throws -> FinalizedRecordingInfo?
}

public struct BackoffPolicy: Sendable {
    public let initialDelaySec: Double
    public let maxDelaySec: Double
    public let multiplier: Double

    public init(initialDelaySec: Double = 1.5, maxDelaySec: Double = 30.0, multiplier: Double = 2.0) {
        self.initialDelaySec = initialDelaySec
        self.maxDelaySec = maxDelaySec
        self.multiplier = multiplier
    }

    public func delay(forAttempt attempt: Int) -> Double {
        guard attempt > 0 else { return initialDelaySec }
        let raw = initialDelaySec * pow(multiplier, Double(attempt))
        return min(maxDelaySec, raw)
    }
}
