package com.mixcam.android.transport

import com.mixcam.android.core.EncodedVideoChunk
import java.io.ByteArrayOutputStream

/**
 * Lightweight 188-byte MPEG-TS packetizer for H.264 / HEVC Annex-B NAL chunks.
 * Produces standard TS packets (PAT PID 0x0000, PMT PID 0x1000, Video PES PID 0x0100)
 * compatible with MediaMTX SRT ingest (`:8890`).
 */
class MpegTsMuxer(private val isHevc: Boolean = false) {
    private var patContinuity = 0
    private var pmtContinuity = 0
    private var videoContinuity = 0
    private var frameCounter = 0L

    fun muxVideoChunk(chunk: EncodedVideoChunk): List<ByteArray> {
        val packets = mutableListOf<ByteArray>()
        if (chunk.isKeyFrame || frameCounter == 0L) {
            packets.add(buildPatPacket())
            packets.add(buildPmtPacket())
        }
        frameCounter += 1

        val pts90k = (chunk.ptsUs * 90L) / 1000L
        val pes = buildVideoPes(chunk.data, pts90k)
        var offset = 0
        var first = true

        while (offset < pes.size) {
            val pkt = ByteArray(TS_PACKET_SIZE) { 0xFF.toByte() }
            pkt[0] = 0x47
            pkt[1] = if (first) 0x41 else 0x01 // PID 0x0100, payload_unit_start_indicator on first
            pkt[2] = 0x00

            val remaining = pes.size - offset
            val needAdaptation = (first && chunk.isKeyFrame) || remaining < 184

            if (!needAdaptation) {
                pkt[3] = (0x10 or (videoContinuity and 0x0F)).toByte()
                videoContinuity = (videoContinuity + 1) and 0x0F
                System.arraycopy(pes, offset, pkt, 4, 184)
                offset += 184
            } else {
                val maxPayload = if (first && chunk.isKeyFrame) 176 else 182
                val payloadLen = minOf(remaining, maxPayload)
                val adaptationLen = 183 - payloadLen // includes flags byte + stuffing
                pkt[3] = (0x30 or (videoContinuity and 0x0F)).toByte()
                videoContinuity = (videoContinuity + 1) and 0x0F
                pkt[4] = adaptationLen.toByte()
                pkt[5] = if (first && chunk.isKeyFrame) 0x50 else 0x00 // random_access + PCR flag on keyframe
                var pos = 6
                if (first && chunk.isKeyFrame && adaptationLen >= 7) {
                    writePcr(pkt, 6, pts90k)
                    pos = 12
                }
                while (pos < 5 + adaptationLen) {
                    pkt[pos++] = 0xFF.toByte()
                }
                System.arraycopy(pes, offset, pkt, 5 + adaptationLen, payloadLen)
                offset += payloadLen
            }
            first = false
            packets.add(pkt)
        }
        return packets
    }

    private fun buildVideoPes(esData: ByteArray, pts90k: Long): ByteArray {
        val out = ByteArrayOutputStream(esData.size + 14)
        // PES start code + stream_id 0xE0
        out.write(0x00); out.write(0x00); out.write(0x01); out.write(0xE0)
        // PES packet length (0 = unbounded for video)
        out.write(0x00); out.write(0x00)
        out.write(0x80) // '10' marker
        out.write(0x80) // PTS_DTS_flags = '10' (PTS only)
        out.write(0x05) // PES_header_data_length = 5
        // 5-byte PTS
        out.write((((0x02L shl 4) or ((pts90k ushr 29) and 0x0EL) or 0x01L) and 0xFFL).toInt())
        out.write(((pts90k ushr 22) and 0xFFL).toInt())
        out.write((((pts90k ushr 14) and 0xFEL) or 0x01L and 0xFFL).toInt())
        out.write(((pts90k ushr 7) and 0xFFL).toInt())
        out.write((((pts90k shl 1) and 0xFEL) or 0x01L and 0xFFL).toInt())
        out.write(esData)
        return out.toByteArray()
    }

    private fun buildPatPacket(): ByteArray {
        val pkt = ByteArray(TS_PACKET_SIZE) { 0xFF.toByte() }
        pkt[0] = 0x47; pkt[1] = 0x40; pkt[2] = 0x00
        pkt[3] = (0x10 or (patContinuity and 0x0F)).toByte()
        patContinuity = (patContinuity + 1) and 0x0F
        pkt[4] = 0x00 // pointer_field
        val sec = byteArrayOf(
            0x00,                   // table_id PAT
            0xB0.toByte(), 0x0D,    // section_length = 13
            0x00, 0x01,             // transport_stream_id
            0xC1.toByte(), 0x00, 0x00,
            0x00, 0x01,             // program_number = 1
            0xF0.toByte(), 0x00     // PMT PID = 0x1000
        )
        System.arraycopy(sec, 0, pkt, 5, sec.size)
        val crc = crc32Mpeg(sec)
        writeCrc(pkt, 5 + sec.size, crc)
        return pkt
    }

    private fun buildPmtPacket(): ByteArray {
        val pkt = ByteArray(TS_PACKET_SIZE) { 0xFF.toByte() }
        pkt[0] = 0x47; pkt[1] = 0x50; pkt[2] = 0x00
        pkt[3] = (0x10 or (pmtContinuity and 0x0F)).toByte()
        pmtContinuity = (pmtContinuity + 1) and 0x0F
        pkt[4] = 0x00 // pointer_field
        val streamType: Byte = if (isHevc) 0x24 else 0x1B // H.265 vs H.264
        val sec = byteArrayOf(
            0x02,                   // table_id PMT
            0xB0.toByte(), 0x12,    // section_length = 18
            0x00, 0x01,             // program_number = 1
            0xC1.toByte(), 0x00, 0x00,
            0xE1.toByte(), 0x00,    // PCR PID = 0x0100
            0xF0.toByte(), 0x00,    // program_info_length = 0
            streamType,
            0xE1.toByte(), 0x00,    // elementary PID = 0x0100
            0xF0.toByte(), 0x00     // ES_info_length = 0
        )
        System.arraycopy(sec, 0, pkt, 5, sec.size)
        val crc = crc32Mpeg(sec)
        writeCrc(pkt, 5 + sec.size, crc)
        return pkt
    }

    private fun writePcr(pkt: ByteArray, offset: Int, pcrBase: Long) {
        pkt[offset] = ((pcrBase ushr 25) and 0xFF).toInt().toByte()
        pkt[offset + 1] = ((pcrBase ushr 17) and 0xFF).toInt().toByte()
        pkt[offset + 2] = ((pcrBase ushr 9) and 0xFF).toInt().toByte()
        pkt[offset + 3] = ((pcrBase ushr 1) and 0xFF).toInt().toByte()
        pkt[offset + 4] = (((pcrBase and 0x01) shl 7) or 0x7E).toInt().toByte()
        pkt[offset + 5] = 0x00
    }

    private fun writeCrc(pkt: ByteArray, offset: Int, crc: Int) {
        pkt[offset] = ((crc ushr 24) and 0xFF).toByte()
        pkt[offset + 1] = ((crc ushr 16) and 0xFF).toByte()
        pkt[offset + 2] = ((crc ushr 8) and 0xFF).toByte()
        pkt[offset + 3] = (crc and 0xFF).toByte()
    }

    private fun crc32Mpeg(data: ByteArray): Int {
        var crc = -1
        for (b in data) {
            crc = crc xor ((b.toInt() and 0xFF) shl 24)
            repeat(8) {
                crc = if ((crc and Integer.MIN_VALUE) != 0) (crc shl 1) xor 0x04C11DB7 else (crc shl 1)
            }
        }
        return crc
    }

    companion object {
        const val TS_PACKET_SIZE = 188
    }
}
