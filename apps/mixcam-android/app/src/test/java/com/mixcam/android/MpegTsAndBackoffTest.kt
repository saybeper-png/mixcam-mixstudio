package com.mixcam.android

import com.mixcam.android.core.BackoffPolicy
import com.mixcam.android.core.EncodedVideoChunk
import com.mixcam.android.transport.MpegTsMuxer
import com.mixcam.android.transport.SrtTransportAdapter
import com.mixcam.android.transport.TsPacketSink
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MpegTsAndBackoffTest {
    @Test
    fun mpegTsMuxerProduces188ByteSyncAlignedPackets() {
        val muxer = MpegTsMuxer(isHevc = false)
        val fakeNal = ByteArray(420) { 0x55 }
        fakeNal[0] = 0x00; fakeNal[1] = 0x00; fakeNal[2] = 0x00; fakeNal[3] = 0x01; fakeNal[4] = 0x65
        val packets = muxer.muxVideoChunk(EncodedVideoChunk(fakeNal, ptsUs = 1_000_000L, isKeyFrame = true))
        // PAT + PMT + >=3 video TS packets
        assertTrue(packets.size >= 5)
        for (pkt in packets) {
            assertEquals(MpegTsMuxer.TS_PACKET_SIZE, pkt.size)
            assertEquals(0x47.toByte(), pkt[0])
        }
    }

    @Test
    fun srtAdapterTracksPacketsAndBackoff() {
        val received = mutableListOf<ByteArray>()
        val sink = object : TsPacketSink {
            override fun open(srtUrl: String) {}
            override fun writePacket(tsPacket: ByteArray) { received.add(tsPacket) }
            override fun close() {}
        }
        val adapter = SrtTransportAdapter(isHevc = true, sink = sink)
        adapter.connect("srt://127.0.0.1:8890?streamid=publish:cam1")
        adapter.sendVideoChunk(EncodedVideoChunk(ByteArray(300), ptsUs = 33_333L, isKeyFrame = true))
        assertTrue(received.size >= 4)
        assertEquals(received.size * 188L, adapter.sentBytes)

        val backoff = BackoffPolicy(1500L, 30_000L, 2.0)
        assertEquals(1500L, backoff.delayMs(0))
        assertEquals(30_000L, backoff.delayMs(10))
    }
}
