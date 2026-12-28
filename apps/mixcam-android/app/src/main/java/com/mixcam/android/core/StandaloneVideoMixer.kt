package com.mixcam.android.core

import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Standalone on-device 1080p60 PGM video mixer & MPEG-TS passthrough switcher.
 * Routes raw 188-byte MPEG-TS packets from the active PGM camera slot directly
 * to the configured outbound callback with zero decode/re-encode overhead.
 */
class StandaloneVideoMixer(
    private val targetWidth: Int = 1920,
    private val targetHeight: Int = 1080,
    initialTargetFps: Int = 60
) {
    @Volatile var targetFps: Int = if (initialTargetFps == 30) 30 else 60
        private set

    fun setTargetFps(fps: Int) {
        targetFps = if (fps == 30) 30 else 60
    }
    private val running = AtomicBoolean(false)
    private val slotBytes = ConcurrentHashMap<Int, Long>()
    private val slotPackets = ConcurrentHashMap<Int, Long>()
    private val slotLastMs = ConcurrentHashMap<Int, Long>()
    private val pgmBytesForwarded = AtomicLong(0L)
    private val pgmPacketsForwarded = AtomicLong(0L)

    @Volatile var pgmSlot: Int = 1
        private set
    @Volatile var pvwSlot: Int = 2
        private set
    @Volatile var transitionMode: String = "CUT"
        private set
    @Volatile var mixStartMs: Long = 0L
        private set
    @Volatile var mixDurationMs: Long = 500L
        private set
    @Volatile var bitrateMbps: Double = 0.0
        private set

    private var windowStartMs: Long = 0L
    private var windowBytes: Long = 0L

    var onPgmTsData: ((ByteArray) -> Unit)? = null

    fun isRunning(): Boolean = running.get()

    fun start() {
        windowStartMs = System.currentTimeMillis()
        windowBytes = 0L
        running.set(true)
    }

    fun stop() {
        running.set(false)
        bitrateMbps = 0.0
    }

    fun switchPgm(nextSlot: Int, mode: String = "CUT", durationMs: Long = 500L) {
        if (nextSlot !in 1..9) return
        if (nextSlot != pgmSlot) {
            pvwSlot = pgmSlot
            pgmSlot = nextSlot
            transitionMode = if (mode.equals("MIX", ignoreCase = true)) "MIX" else "CUT"
            mixDurationMs = durationMs.coerceAtLeast(100L)
            mixStartMs = System.currentTimeMillis()
        }
    }

    fun ingestTsData(slot: Int, data: ByteArray) {
        if (slot !in 1..9 || data.isEmpty()) return
        val now = System.currentTimeMillis()
        val pkts = (data.size / 188).coerceAtLeast(1).toLong()
        slotBytes[slot] = (slotBytes[slot] ?: 0L) + data.size.toLong()
        slotPackets[slot] = (slotPackets[slot] ?: 0L) + pkts
        slotLastMs[slot] = now

        if (running.get() && slot == pgmSlot) {
            pgmBytesForwarded.addAndGet(data.size.toLong())
            pgmPacketsForwarded.addAndGet(pkts)
            synchronized(this) {
                if (windowStartMs == 0L) windowStartMs = now
                windowBytes += data.size.toLong()
                val elapsed = now - windowStartMs
                if (elapsed >= 1000L) {
                    val mbps = (windowBytes.toDouble() * 8.0) / (elapsed.toDouble() * 1000.0)
                    bitrateMbps = Math.round(mbps * 10.0) / 10.0
                    windowBytes = 0L
                    windowStartMs = now
                }
            }
            onPgmTsData?.invoke(data)
        }
    }

    fun statusJson(): JSONObject {
        val now = System.currentTimeMillis()
        val slotsArr = JSONArray()
        for (s in 1..4) {
            val last = slotLastMs[s] ?: 0L
            slotsArr.put(
                JSONObject()
                    .put("slot", s)
                    .put("bytes", slotBytes[s] ?: 0L)
                    .put("packets", slotPackets[s] ?: 0L)
                    .put("online", last > 0L && (now - last) < 4000L)
            )
        }
        val progress = if (transitionMode == "MIX" && mixStartMs > 0L) {
            ((now - mixStartMs).toDouble() / mixDurationMs.toDouble()).coerceIn(0.0, 1.0)
        } else 1.0
        return JSONObject()
            .put("running", running.get())
            .put("pgm_slot", pgmSlot)
            .put("pvw_slot", pvwSlot)
            .put("transition", transitionMode)
            .put("mix_progress", progress)
            .put("pgm_bytes", pgmBytesForwarded.get())
            .put("pgm_packets", pgmPacketsForwarded.get())
            .put("bitrate_mbps", bitrateMbps)
            .put("resolution", "${targetWidth}x${targetHeight}")
            .put("target_fps", targetFps)
            .put("slots", slotsArr)
    }
}
