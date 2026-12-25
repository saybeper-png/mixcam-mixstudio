import Foundation

/// Pure-Swift 188-byte MPEG-TS muxer for Annex-B H.264 / HEVC video streams.
/// Produces PAT (PID 0x0000), PMT (PID 0x1000), and video PES packets (PID 0x0100)
/// compatible with MediaMTX SRT ingest and LGPL FFmpeg replay workers.
public final class MpegTsMuxer: @unchecked Sendable {
    public static let packetSize = 188
    public static let patPid: UInt16 = 0x0000
    public static let pmtPid: UInt16 = 0x1000
    public static let videoPid: UInt16 = 0x0100

    private let lock = NSLock()
    private let isHevc: Bool
    private var patContinuity: UInt8 = 0
    private var pmtContinuity: UInt8 = 0
    private var videoContinuity: UInt8 = 0
    private var packetCounter: UInt64 = 0

    public init(isHevc: Bool = false) {
        self.isHevc = isHevc
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        patContinuity = 0
        pmtContinuity = 0
        videoContinuity = 0
        packetCounter = 0
    }

    /// Muxes an Annex-B encoded video chunk into concatenated 188-byte MPEG-TS packets.
    public func muxVideoChunk(_ chunk: EncodedVideoChunk) -> Data {
        lock.lock()
        defer { lock.unlock() }

        var output = Data()
        if chunk.isKeyFrame || packetCounter % 40 == 0 {
            output.append(buildPatPacket())
            output.append(buildPmtPacket())
        }

        let pts90k = UInt64(max(0, chunk.ptsMs)) * 90
        let pes = buildVideoPes(payload: chunk.data, pts90k: pts90k)
        var offset = 0
        var isFirst = true

        while offset < pes.count {
            var packet = [UInt8](repeating: 0xFF, count: Self.packetSize)
            packet[0] = 0x47
            let pusi: UInt8 = isFirst ? 0x40 : 0x00
            packet[1] = pusi | UInt8((Self.videoPid >> 8) & 0x1F)
            packet[2] = UInt8(Self.videoPid & 0xFF)

            let includePcr = isFirst && chunk.isKeyFrame
            let remaining = pes.count - offset

            if includePcr {
                // Adaptation field (8 bytes: length=7, flags=0x50 (random_access + PCR), 6-byte PCR)
                let adaptLen = 7
                let headerAndAdapt = 4 + 1 + adaptLen // 12 bytes
                let maxPayload = Self.packetSize - headerAndAdapt
                if remaining < maxPayload {
                    let stuffing = maxPayload - remaining
                    let totalAdaptLen = adaptLen + stuffing
                    packet[3] = 0x30 | (videoContinuity & 0x0F)
                    packet[4] = UInt8(totalAdaptLen)
                    packet[5] = 0x50
                    writePcr(&packet, at: 6, pcrBase: pts90k)
                    for i in 0..<stuffing {
                        packet[12 + i] = 0xFF
                    }
                    let start = 12 + stuffing
                    pes.copyBytes(to: &packet[start], from: offset..<(offset + remaining))
                    offset += remaining
                } else {
                    packet[3] = 0x30 | (videoContinuity & 0x0F)
                    packet[4] = UInt8(adaptLen)
                    packet[5] = 0x50
                    writePcr(&packet, at: 6, pcrBase: pts90k)
                    pes.copyBytes(to: &packet[12], from: offset..<(offset + maxPayload))
                    offset += maxPayload
                }
            } else if remaining < Self.packetSize - 4 {
                let payloadRoom = Self.packetSize - 4
                let stuffing = payloadRoom - remaining
                packet[3] = 0x30 | (videoContinuity & 0x0F)
                packet[4] = UInt8(stuffing - 1)
                if stuffing >= 2 {
                    packet[5] = 0x00
                    for i in 0..<(stuffing - 2) {
                        packet[6 + i] = 0xFF
                    }
                }
                let start = 4 + stuffing
                pes.copyBytes(to: &packet[start], from: offset..<(offset + remaining))
                offset += remaining
            } else {
                let maxPayload = Self.packetSize - 4
                packet[3] = 0x10 | (videoContinuity & 0x0F)
                pes.copyBytes(to: &packet[4], from: offset..<(offset + maxPayload))
                offset += maxPayload
            }

            videoContinuity = (videoContinuity + 1) & 0x0F
            packetCounter += 1
            isFirst = false
            output.append(contentsOf: packet)
        }

        return output
    }

    private func buildVideoPes(payload: Data, pts90k: UInt64) -> Data {
        var pes = Data(capacity: 14 + payload.count)
        // Packet start code prefix (0x000001) + stream_id (0xE0 = video)
        pes.append(contentsOf: [0x00, 0x00, 0x01, 0xE0])
        // PES_packet_length = 0 (unbounded video stream)
        pes.append(contentsOf: [0x00, 0x00])
        // '10' + scrambling(00) + priority(0) + alignment(1) + copyright(0) + original(0)
        pes.append(0x84)
        // PTS_DTS_flags = '10' (PTS only)
        pes.append(0x80)
        // PES_header_data_length = 5 bytes
        pes.append(0x05)
        // 5-byte PTS
        pes.append(UInt8(0x21 | (((pts90k >> 30) & 0x07) << 1)))
        pes.append(UInt8((pts90k >> 22) & 0xFF))
        pes.append(UInt8(0x01 | (((pts90k >> 15) & 0x7F) << 1)))
        pes.append(UInt8((pts90k >> 7) & 0xFF))
        pes.append(UInt8(0x01 | ((pts90k & 0x7F) << 1)))
        pes.append(payload)
        return pes
    }

    private func buildPatPacket() -> Data {
        var packet = [UInt8](repeating: 0xFF, count: Self.packetSize)
        packet[0] = 0x47
        packet[1] = 0x40 // PUSI=1, PID=0x0000
        packet[2] = 0x00
        packet[3] = 0x10 | (patContinuity & 0x0F)
        patContinuity = (patContinuity + 1) & 0x0F
        packet[4] = 0x00 // pointer_field

        let section: [UInt8] = [
            0x00,       // table_id (PAT)
            0xB0, 0x0D, // section_syntax_indicator=1, length=13
            0x00, 0x01, // transport_stream_id=1
            0xC1,       // version=0, current_next=1
            0x00,       // section_number
            0x00,       // last_section_number
            0x00, 0x01, // program_number=1
            0xE0 | UInt8((Self.pmtPid >> 8) & 0x1F),
            UInt8(Self.pmtPid & 0xFF)
        ]
        for (i, b) in section.enumerated() {
            packet[5 + i] = b
        }
        let crc = Self.crc32Mpeg2(section)
        let crcOffset = 5 + section.count
        packet[crcOffset] = UInt8((crc >> 24) & 0xFF)
        packet[crcOffset + 1] = UInt8((crc >> 16) & 0xFF)
        packet[crcOffset + 2] = UInt8((crc >> 8) & 0xFF)
        packet[crcOffset + 3] = UInt8(crc & 0xFF)
        return Data(packet)
    }

    private func buildPmtPacket() -> Data {
        var packet = [UInt8](repeating: 0xFF, count: Self.packetSize)
        packet[0] = 0x47
        packet[1] = 0x40 | UInt8((Self.pmtPid >> 8) & 0x1F)
        packet[2] = UInt8(Self.pmtPid & 0xFF)
        packet[3] = 0x10 | (pmtContinuity & 0x0F)
        pmtContinuity = (pmtContinuity + 1) & 0x0F
        packet[4] = 0x00 // pointer_field

        let streamType: UInt8 = isHevc ? 0x24 : 0x1B
        let section: [UInt8] = [
            0x02,       // table_id (PMT)
            0xB0, 0x12, // section_syntax_indicator=1, length=18
            0x00, 0x01, // program_number=1
            0xC1,       // version=0, current_next=1
            0x00,       // section_number
            0x00,       // last_section_number
            0xE0 | UInt8((Self.videoPid >> 8) & 0x1F),
            UInt8(Self.videoPid & 0xFF), // PCR_PID = videoPid
            0xF0, 0x00, // program_info_length = 0
            streamType, // 0x1B = H.264, 0x24 = HEVC
            0xE0 | UInt8((Self.videoPid >> 8) & 0x1F),
            UInt8(Self.videoPid & 0xFF),
            0xF0, 0x00  // ES_info_length = 0
        ]
        for (i, b) in section.enumerated() {
            packet[5 + i] = b
        }
        let crc = Self.crc32Mpeg2(section)
        let crcOffset = 5 + section.count
        packet[crcOffset] = UInt8((crc >> 24) & 0xFF)
        packet[crcOffset + 1] = UInt8((crc >> 16) & 0xFF)
        packet[crcOffset + 2] = UInt8((crc >> 8) & 0xFF)
        packet[crcOffset + 3] = UInt8(crc & 0xFF)
        return Data(packet)
    }

    private func writePcr(_ packet: inout [UInt8], at offset: Int, pcrBase: UInt64) {
        packet[offset] = UInt8((pcrBase >> 25) & 0xFF)
        packet[offset + 1] = UInt8((pcrBase >> 17) & 0xFF)
        packet[offset + 2] = UInt8((pcrBase >> 9) & 0xFF)
        packet[offset + 3] = UInt8((pcrBase >> 1) & 0xFF)
        packet[offset + 4] = UInt8(((pcrBase & 0x01) << 7) | 0x7E)
        packet[offset + 5] = 0x00
    }

    public static func crc32Mpeg2(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in bytes {
            crc ^= UInt32(b) << 24
            for _ in 0..<8 {
                if (crc & 0x8000_0000) != 0 {
                    crc = (crc << 1) ^ 0x04C1_1DB7
                } else {
                    crc <<= 1
                }
            }
        }
        return crc
    }
}
