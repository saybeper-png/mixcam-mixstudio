import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import CryptoKit

/// Crash-safe fragmented MP4 recorder backed by AVAssetWriter (`movieFragmentInterval = 1s`).
/// Survives sudden power loss with at most <=1-2s trailing fragment loss (Stage 0 / TZ v1.5 SLO).
public final class FragmentedMp4Recorder: @unchecked Sendable, IRecorder {
    private let queue = DispatchQueue(label: "com.mixcam.recorder.fmp4")
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var currentURL: URL?
    private var currentMatchId: String = "match"
    private var sessionStarted = false
    private(set) var isRecording = false

    public init() {}

    public func start(matchId: String, tcStart: String, width: Int = 1920, height: Int = 1080) throws {
        try queue.sync {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let recDir = docs.appendingPathComponent("recordings/\(matchId)", isDirectory: true)
            try FileManager.default.createDirectory(at: recDir, withIntermediateDirectories: true)
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let url = recDir.appendingPathComponent("iso_\(stamp).mp4")

            let assetWriter = try AVAssetWriter(outputURL: url, fileType: .mp4)
            assetWriter.movieFragmentInterval = CMTime(seconds: 1.0, preferredTimescale: 600)
            assetWriter.shouldOptimizeForNetworkUse = false

            let vSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 10_000_000,
                    AVVideoMaxKeyFrameIntervalDurationKey: 1.0,
                    AVVideoAllowFrameReorderingKey: false
                ]
            ]
            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
            vInput.expectsMediaDataInRealTime = true
            if assetWriter.canAdd(vInput) { assetWriter.add(vInput) }

            let aSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000
            ]
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: aSettings)
            aInput.expectsMediaDataInRealTime = true
            if assetWriter.canAdd(aInput) { assetWriter.add(aInput) }

            guard assetWriter.startWriting() else {
                throw assetWriter.error ?? NSError(domain: "MixCamRecorder", code: -1)
            }

            self.writer = assetWriter
            self.videoInput = vInput
            self.audioInput = aInput
            self.currentURL = url
            self.currentMatchId = matchId
            self.sessionStarted = false
            self.isRecording = true
        }
    }

    public func appendVideoSample(_ sampleBuffer: CMSampleBuffer) {
        queue.async { [weak self] in
            guard let self, self.isRecording, let writer = self.writer, let input = self.videoInput else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if !self.sessionStarted {
                writer.startSession(atSourceTime: pts)
                self.sessionStarted = true
            }
            if input.isReadyForMoreMediaData {
                input.append(sampleBuffer)
            }
        }
    }

    public func appendAudioSample(_ sampleBuffer: CMSampleBuffer) {
        queue.async { [weak self] in
            guard let self, self.isRecording, self.sessionStarted, let input = self.audioInput else { return }
            if input.isReadyForMoreMediaData {
                input.append(sampleBuffer)
            }
        }
    }

    public func stop() async throws -> FinalizedRecordingInfo? {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [weak self] in
                guard let self, let writer = self.writer, let url = self.currentURL else {
                    cont.resume(returning: nil)
                    return
                }
                self.isRecording = false
                self.videoInput?.markAsFinished()
                self.audioInput?.markAsFinished()
                let matchId = self.currentMatchId

                writer.finishWriting {
                    let attrs = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
                    let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                    let sha = Self.sha256(of: url)
                    self.writer = nil
                    self.videoInput = nil
                    self.audioInput = nil
                    self.currentURL = nil
                    self.sessionStarted = false
                    cont.resume(returning: FinalizedRecordingInfo(
                        fileURL: url,
                        sha256Hex: sha,
                        bytesWritten: size,
                        matchId: matchId
                    ))
                }
            }
        }
    }

    private static func sha256(of url: URL) -> String {
        guard let stream = InputStream(url: url) else { return "" }
        stream.open()
        defer { stream.close() }
        var hasher = SHA256()
        let bufSize = 64 * 1024
        var buf = [UInt8](repeating: 0, count: bufSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buf, maxLength: bufSize)
            if read > 0 { hasher.update(data: Data(buf[0..<read])) } else { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
