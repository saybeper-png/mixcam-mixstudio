import XCTest
@testable import MixCamCore

final class MixCamCoreTests: XCTestCase {
    func testBackoffPolicyCapsAtMax() {
        let policy = BackoffPolicy(initialDelaySec: 1.5, maxDelaySec: 30.0, multiplier: 2.0)
        XCTAssertEqual(policy.delay(forAttempt: 0), 1.5)
        XCTAssertEqual(policy.delay(forAttempt: 1), 3.0)
        XCTAssertEqual(policy.delay(forAttempt: 10), 30.0)
    }

    func testMpegTsMuxerProducesAligned188BytePacketsWithPatAndPmt() {
        let muxer = MpegTsMuxer(isHevc: false)
        let nalu = Data([0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x21, 0xA0])
        let chunk = EncodedVideoChunk(data: nalu, ptsMs: 1000, isKeyFrame: true)

        let ts = muxer.muxVideoChunk(chunk)
        XCTAssertEqual(ts.count % MpegTsMuxer.packetSize, 0)
        XCTAssertGreaterThanOrEqual(ts.count, MpegTsMuxer.packetSize * 3)

        let bytes = [UInt8](ts)
        for offset in stride(from: 0, to: bytes.count, by: MpegTsMuxer.packetSize) {
            XCTAssertEqual(bytes[offset], 0x47)
        }

        // Packet 0 = PAT (PID 0x0000), Packet 1 = PMT (PID 0x1000), Packet 2 = Video (PID 0x0100)
        let pid0 = UInt16(bytes[1] & 0x1F) << 8 | UInt16(bytes[2])
        let pid1 = UInt16(bytes[188 + 1] & 0x1F) << 8 | UInt16(bytes[188 + 2])
        let pid2 = UInt16(bytes[376 + 1] & 0x1F) << 8 | UInt16(bytes[376 + 2])
        XCTAssertEqual(pid0, MpegTsMuxer.patPid)
        XCTAssertEqual(pid1, MpegTsMuxer.pmtPid)
        XCTAssertEqual(pid2, MpegTsMuxer.videoPid)
        // H.264 stream type 0x1B in PMT
        XCTAssertEqual(bytes[188 + 17], 0x1B)
    }

    func testMpegTsMuxerHevcStreamTypeAndMultiPacketContinuity() {
        let muxer = MpegTsMuxer(isHevc: true)
        var largeNalu = Data([0x00, 0x00, 0x00, 0x01, 0x26, 0x01])
        largeNalu.append(Data(repeating: 0xAB, count: 500))
        let ts = muxer.muxVideoChunk(EncodedVideoChunk(data: largeNalu, ptsMs: 2500, isKeyFrame: true))

        XCTAssertEqual(ts.count % MpegTsMuxer.packetSize, 0)
        let bytes = [UInt8](ts)
        // HEVC stream type 0x24 in PMT
        XCTAssertEqual(bytes[188 + 17], 0x24)

        // Verify video continuity counter increments cleanly across packets
        let cc0 = bytes[376 + 3] & 0x0F
        let cc1 = bytes[564 + 3] & 0x0F
        XCTAssertEqual((cc0 + 1) & 0x0F, cc1)
    }

    func testSrtUrlBuilderFormatsMediaMtxStreamId() {
        let url = SrtUrlBuilder.makePublishURL(
            host: "192.168.50.10",
            port: 8890,
            slot: 2,
            passphrase: "secret"
        )
        XCTAssertNotNil(url)
        let str = url?.absoluteString ?? ""
        XCTAssertTrue(str.hasPrefix("srt://192.168.50.10:8890?"))
        XCTAssertTrue(str.contains("streamid=publish:cam2:publisher:secret"))
        XCTAssertTrue(str.contains("latency=150000"))
    }

    func testAbrControllerStepsDownAndRecoversWithHysteresis() {
        var abr = AbrController(initialBitrateBps: 6_000_000)
        XCTAssertEqual(abr.currentBitrateBps, 6_000_000)

        // High RTT triggers immediate step-down to 4 Mbps
        let down1 = abr.update(rttMs: 150.0, fpsDrop: 0.0)
        XCTAssertEqual(down1, 4_000_000)
        XCTAssertEqual(abr.currentBitrateBps, 4_000_000)

        // First 4 stable ticks do not flap bitrate up
        for _ in 0..<4 {
            XCTAssertNil(abr.update(rttMs: 18.0, fpsDrop: 0.0))
        }
        // 5th consecutive stable tick recovers bitrate to 6 Mbps
        XCTAssertEqual(abr.update(rttMs: 18.0, fpsDrop: 0.0), 6_000_000)
    }
}
