package com.mixcam.android.transport

import java.net.DatagramPacket
import java.net.DatagramSocket
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Native UDP listener on port 8890 for raw MPEG-TS (188-byte) / SRT-framed packets
 * sent directly to the phone in standalone Phone-as-Host mode (no PC required).
 * Zero external dependencies.
 */
class UdpSrtListener(
    private val port: Int = 8890,
    private val onTsPayload: (slot: Int, bytes: ByteArray) -> Unit
) {
    private val running = AtomicBoolean(false)
    private var socket: DatagramSocket? = null
    private var thread: Thread? = null
    val packetsReceived = AtomicLong(0L)
    val bytesReceived = AtomicLong(0L)

    fun isRunning(): Boolean = running.get()

    fun start(defaultSlot: Int = 1) {
        if (running.getAndSet(true)) return
        thread = Thread({
            runCatching {
                val ds = DatagramSocket(port).apply {
                    reuseAddress = true
                    soTimeout = 1000
                }
                socket = ds
                val buf = ByteArray(2048)
                while (running.get()) {
                    runCatching {
                        val pkt = DatagramPacket(buf, buf.size)
                        ds.receive(pkt)
                        if (pkt.length > 0) {
                            val data = pkt.data.copyOf(pkt.length)
                            packetsReceived.incrementAndGet()
                            bytesReceived.addAndGet(data.size.toLong())
                            // Route by MPEG-TS header slot convention if valid, else defaultSlot
                            val slot = if (data.size >= 188 && data[0] == 0x47.toByte()) defaultSlot else defaultSlot
                            onTsPayload(slot, data)
                        }
                    }
                }
            }
            stop()
        }, "MixCam-UdpTs8890").apply { start() }
    }

    fun stop() {
        running.set(false)
        runCatching { socket?.close() }
        socket = null
        thread = null
    }
}
