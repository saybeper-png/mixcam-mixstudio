package com.mixcam.android.core

import kotlin.math.min
import kotlin.math.pow

/**
 * Architectural seams from TZ v1.5 Section 24 (enables MOQ / AV2 / libSRT adapters without breaking core).
 */
enum class VideoCodecProfile(val mimeType: String, val bitrateBps: Int, val fps: Int) {
    HEVC_1080P60("video/hevc", 10_000_000, 60),
    H264_1080P60("video/avc", 6_000_000, 60),
    H264_1080P30("video/avc", 4_000_000, 30)
}

data class EncodedVideoChunk(
    val data: ByteArray,
    val ptsUs: Long,
    val isKeyFrame: Boolean
)

data class FinalizedSegmentInfo(
    val path: String,
    val sha256Hex: String,
    val bytesWritten: Long,
    val segmentIndex: Int
)

interface ITransport {
    fun connect(url: String)
    fun sendVideoChunk(chunk: EncodedVideoChunk)
    fun disconnect()
}

interface IEncoder {
    fun configure(profile: VideoCodecProfile, width: Int, height: Int)
    fun stop()
}

interface IRecorder {
    fun start(matchId: String, tcStart: String)
    fun stopAndFinalize(): List<FinalizedSegmentInfo>
}

class BackoffPolicy(
    private val initialDelayMs: Long = 1500L,
    private val maxDelayMs: Long = 30_000L,
    private val multiplier: Double = 2.0
) {
    fun delayMs(attempt: Int): Long {
        if (attempt <= 0) return initialDelayMs
        return min(maxDelayMs, (initialDelayMs * multiplier.pow(attempt)).toLong())
    }
}
