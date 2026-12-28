package com.mixcam.android.transport

import android.net.Uri
import com.mixcam.android.core.BackoffPolicy
import com.mixcam.android.core.EncodedVideoChunk
import com.mixcam.android.core.ITransport
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress

/**
 * Pluggable socket sink for 188-byte MPEG-TS packets (swap in libSRT/RootEncoder native JNI sink).
 */
interface TsPacketSink {
    fun open(srtUrl: String)
    fun writePacket(tsPacket: ByteArray)
    fun close()
}

/**
 * Built-in non-blocking UDP TS packet sink for `srt://` / `udp://` targets (batches 7x188 = 1316B).
 */
class UdpTsPacketSink : TsPacketSink {
    private var socket: DatagramSocket? = null
    private var address: InetAddress? = null
    private var port: Int = 8890
    private val batchBuf = java.io.ByteArrayOutputStream(1316)

    override fun open(srtUrl: String) {
        close()
        runCatching {
            val uri = Uri.parse(srtUrl)
            val host = uri.host ?: return
            port = if (uri.port > 0) uri.port else 8890
            address = InetAddress.getByName(host)
            socket = DatagramSocket()
        }
    }

    override fun writePacket(tsPacket: ByteArray) {
        val sock = socket ?: return
        val addr = address ?: return
        batchBuf.write(tsPacket)
        if (batchBuf.size() >= 1316) {
            val data = batchBuf.toByteArray()
            batchBuf.reset()
            runCatching {
                sock.send(DatagramPacket(data, data.size, addr, port))
            }
        }
    }

    override fun close() {
        batchBuf.reset()
        runCatching { socket?.close() }
        socket = null
        address = null
    }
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
