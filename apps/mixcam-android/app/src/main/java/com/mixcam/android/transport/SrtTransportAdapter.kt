package com.mixcam.android.transport

import com.mixcam.android.core.BackoffPolicy
import com.mixcam.android.core.EncodedVideoChunk
import com.mixcam.android.core.ITransport

/**
 * Pluggable socket sink for 188-byte MPEG-TS packets (swap in libSRT/RootEncoder native JNI sink).
 */
interface TsPacketSink {
    fun open(srtUrl: String)
    fun writePacket(tsPacket: ByteArray)
    fun close()
}

/**
 * SRT ingest transport adapter conforming to `ITransport`.
 * Packetizes MediaCodec H.264/HEVC chunks into 188-byte MPEG-TS frames via `MpegTsMuxer`
 * and delivers them to the configured `TsPacketSink`.
 */
class SrtTransportAdapter(
    private val isHevc: Boolean = false,
    private val sink: TsPacketSink? = null
) : ITransport {
    private var endpointUrl: String? = null
    private var connected = false
    private val backoff = BackoffPolicy()
    private val muxer = MpegTsMuxer(isHevc = isHevc)
    private var attempt = 0

    var droppedChunks: Long = 0L
        private set
    var sentBytes: Long = 0L
        private set
    var packetsMuxed: Long = 0L
        private set

    override fun connect(url: String) {
        endpointUrl = url
        sink?.open(url)
        connected = true
        attempt = 0
    }

    override fun sendVideoChunk(chunk: EncodedVideoChunk) {
        if (!connected) {
            droppedChunks += 1
            return
        }
        val packets = muxer.muxVideoChunk(chunk)
        for (pkt in packets) {
            sink?.writePacket(pkt)
            packetsMuxed += 1
            sentBytes += pkt.size.toLong()
        }
    }

    fun nextReconnectDelayMs(): Long {
        val d = backoff.delayMs(attempt)
        attempt += 1
        return d
    }

    override fun disconnect() {
        connected = false
        endpointUrl = null
        attempt = 0
        runCatching { sink?.close() }
    }
}
