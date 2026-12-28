import Foundation
import CoreMedia
import VideoToolbox

/// Hardware VideoToolbox CBR encoder (H.264 / HEVC) implementing `IEncoder`.
/// Converts AVCC/HVCC length-prefixed NAL units into Annex-B (`0x00 0x00 0x00 0x01`)
/// and prepends parameter sets (SPS/PPS or VPS/SPS/PPS) on every keyframe.
public final class VideoToolboxEncoder: @unchecked Sendable, IEncoder {
    private static let annexBStartCode = Data([0x00, 0x00, 0x00, 0x01])

    private let lock = NSLock()
    private var session: VTCompressionSession?
    private var activeProfile: VideoCodecProfile = .h2641080p60
    public var onEncodedChunk: ((EncodedVideoChunk) -> Void)?

    public init() {}

    deinit {
        stop()
    }

    public func configure(profile: VideoCodecProfile, width: Int = 1920, height: Int = 1080, fps: Int = 60) throws {
        stop()
        lock.lock()
        defer { lock.unlock() }

        activeProfile = profile
        let codecType: CMVideoCodecType = (profile == .hevc1080p60) ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        let bitRate: Int = {
            switch profile {
            case .hevc1080p60: return 10_000_000
            case .h2641080p60: return 6_000_000
            case .h2641080p30: return 4_000_000
            }
        }()

        var newSession: VTCompressionSession?
        let refCon = Unmanaged.passUnretained(self).toOpaque()
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: codecType,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: { ref, _, status, _, sampleBuffer in
                guard status == noErr, let ref, let sb = sampleBuffer else { return }
                let enc = Unmanaged<VideoToolboxEncoder>.fromOpaque(ref).takeUnretainedValue()
                enc.handleEncoded(sb)
            },
            refcon: refCon,
            compressionSessionOut: &newSession
        )
        guard status == noErr, let vt = newSession else {
            throw NSError(domain: "MixCamVideoToolbox", code: Int(status))
        }
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_AverageBitRate, value: bitRate as CFNumber)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: fps as CFNumber)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 1.0 as CFNumber)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        if codecType == kCMVideoCodecType_H264 {
            VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        } else {
            VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
        }
        VTCompressionSessionPrepareToEncodeFrames(vt)
        self.session = vt
    }

    public func encode(sampleBuffer: CMSampleBuffer) {
        lock.lock()
        let vt = session
        lock.unlock()
        guard let vt, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let dur = CMSampleBufferGetDuration(sampleBuffer)
        VTCompressionSessionEncodeFrame(
            vt,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: dur,
            frameProperties: nil,
            sourceFrameRefcon: nil,
            infoFlagsOut: nil
        )
    }

    private func handleEncoded(_ sb: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sb) else { return }
        var totalLength = 0
        var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
            block,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPtr
        ) == noErr, let ptr = dataPtr else { return }

        let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]]
        let notSync = (attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        let isKeyFrame = !notSync

        var annexB = Data(capacity: totalLength + 128)
        if isKeyFrame, let fmt = CMSampleBufferGetFormatDescription(sb) {
            appendParameterSets(from: fmt, into: &annexB)
        }

        // Convert 4-byte length-prefixed AVCC/HVCC NALUs into Annex-B start codes
        var offset = 0
        let raw = UnsafeRawPointer(ptr)
        while offset + 4 <= totalLength {
            var naluLenBE: UInt32 = 0
            memcpy(&naluLenBE, raw.advanced(by: offset), 4)
            let naluLen = Int(UInt32(bigEndian: naluLenBE))
            offset += 4
            guard naluLen > 0, offset + naluLen <= totalLength else { break }
            annexB.append(Self.annexBStartCode)
            annexB.append(raw.advanced(by: offset).assumingMemoryBound(to: UInt8.self), count: naluLen)
            offset += naluLen
        }

        guard !annexB.isEmpty else { return }
        let ptsMs = Int64(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)) * 1000.0)
        onEncodedChunk?(EncodedVideoChunk(data: annexB, ptsMs: ptsMs, isKeyFrame: isKeyFrame))
    }

    private func appendParameterSets(from fmt: CMFormatDescription, into out: inout Data) {
        if activeProfile == .hevc1080p60 {
            var count = 0
            guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                fmt, parameterSetIndex: 0, parameterSetPointerOut: nil,
                parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
            ) == noErr else { return }
            for idx in 0..<count {
                var psPtr: UnsafePointer<UInt8>?
                var psSize = 0
                if CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    fmt, parameterSetIndex: idx, parameterSetPointerOut: &psPtr,
                    parameterSetSizeOut: &psSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                ) == noErr, let psPtr, psSize > 0 {
                    out.append(Self.annexBStartCode)
                    out.append(psPtr, count: psSize)
                }
            }
        } else {
            var count = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                fmt, parameterSetIndex: 0, parameterSetPointerOut: nil,
                parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
            ) == noErr else { return }
            for idx in 0..<count {
                var psPtr: UnsafePointer<UInt8>?
                var psSize = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    fmt, parameterSetIndex: idx, parameterSetPointerOut: &psPtr,
                    parameterSetSizeOut: &psSize, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                ) == noErr, let psPtr, psSize > 0 {
                    out.append(Self.annexBStartCode)
                    out.append(psPtr, count: psSize)
                }
            }
        }
    }

    public func updateBitrate(bps: Int) {
        lock.lock()
        let vt = session
        lock.unlock()
        guard let vt else { return }
        let clamped = max(1_500_000, min(16_000_000, bps))
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_AverageBitRate, value: clamped as CFNumber)
    }

    public func stop() {
        lock.lock()
        let vt = session
        session = nil
        lock.unlock()
        if let vt {
            VTCompressionSessionCompleteFrames(vt, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(vt)
        }
    }
}
