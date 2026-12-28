package com.mixcam.android.capture

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.sqrt

/**
 * Lightweight microphone RMS + Peak Hold monitor using built-in Android `AudioRecord`.
 * Zero external dependencies. Call `start()` only after `RECORD_AUDIO` permission is granted.
 */
class AudioLevelMonitor(
    private val sampleRate: Int = 16000,
    private val onLevel: (levelPct: Float, peakPct: Float) -> Unit
) {
    private val running = AtomicBoolean(false)
    private var thread: Thread? = null
    private var peakHold: Float = 0f

    @SuppressLint("MissingPermission")
    fun start() {
        if (running.getAndSet(true)) return
        thread = Thread({
            val minBuf = AudioRecord.getMinBufferSize(
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            ).coerceAtLeast(1024)
            var record: AudioRecord? = null
            runCatching {
                record = AudioRecord(
                    MediaRecorder.AudioSource.MIC,
                    sampleRate,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    minBuf * 2
                )
                if (record?.state != AudioRecord.STATE_INITIALIZED) {
                    return@runCatching
                }
                val buf = ShortArray(minBuf)
                record?.startRecording()
                while (running.get()) {
                    val read = record?.read(buf, 0, buf.size) ?: 0
                    if (read > 0) {
                        var sumSq = 0.0
                        for (i in 0 until read) {
                            val norm = buf[i] / 32768.0
                            sumSq += norm * norm
                        }
                        val rms = sqrt(sumSq / read.toDouble())
                        val level = (rms * 320.0).toFloat().coerceIn(0f, 100f)
                        peakHold = if (level >= peakHold) level else (peakHold - 2.2f).coerceAtLeast(level)
                        onLevel(level, peakHold)
                    }
                }
            }
            runCatching {
                record?.stop()
                record?.release()
            }
            running.set(false)
        }, "MixCam-AudioVU").apply { start() }
    }

    fun stop() {
        running.set(false)
        thread = null
    }
}
