package com.mixcam.android.capture

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Bundle
import android.view.Surface
import com.mixcam.android.core.EncodedVideoChunk
import com.mixcam.android.core.IEncoder
import com.mixcam.android.core.VideoCodecProfile

/**
 * Hardware MediaCodec Surface encoder (H.264 / HEVC CBR) conforming to `IEncoder`.
 * Feed Camera2 preview/capture output directly into `inputSurface` for zero-copy CFR encoding.
 */
class MediaCodecCfrEncoder : IEncoder {
    private var codec: MediaCodec? = null
    var inputSurface: Surface? = null
        private set
    var onEncodedChunk: ((EncodedVideoChunk, MediaCodec.BufferInfo) -> Unit)? = null
    var onFormatChanged: ((MediaFormat) -> Unit)? = null

    override fun configure(profile: VideoCodecProfile, width: Int, height: Int) {
        stop()
        val format = MediaFormat.createVideoFormat(profile.mimeType, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, profile.bitrateBps)
            setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR)
            setInteger(MediaFormat.KEY_FRAME_RATE, profile.fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1) // 1s GOP for SRT recovery & replay cuts
            setInteger(MediaFormat.KEY_LATENCY, 0)
        }
        val enc = MediaCodec.createEncoderByType(profile.mimeType)
        enc.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        inputSurface = enc.createInputSurface()
        enc.start()
        codec = enc
    }

    fun drainOutput(timeoutUs: Long = 0L) {
        val enc = codec ?: return
        val info = MediaCodec.BufferInfo()
        while (true) {
            val outIndex = enc.dequeueOutputBuffer(info, timeoutUs)
            when {
                outIndex == MediaCodec.INFO_TRY_AGAIN_LATER -> break
                outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> onFormatChanged?.invoke(enc.outputFormat)
                outIndex >= 0 -> {
                    val buf = enc.getOutputBuffer(outIndex)
                    if (buf != null && info.size > 0 && (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
                        buf.position(info.offset)
                        buf.limit(info.offset + info.size)
                        val bytes = ByteArray(info.size)
                        buf.get(bytes)
                        val isKey = (info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
                        onEncodedChunk?.invoke(EncodedVideoChunk(bytes, info.presentationTimeUs, isKey), info)
                    }
                    enc.releaseOutputBuffer(outIndex, false)
                }
            }
        }
    }

    fun updateBitrate(bps: Int) {
        val enc = codec ?: return
        val clamped = bps.coerceIn(1_500_000, 16_000_000)
        runCatching {
            val params = Bundle().apply {
                putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, clamped)
            }
            enc.setParameters(params)
        }
    }

    override fun stop() {
        runCatching { codec?.stop() }
        runCatching { codec?.release() }
        codec = null
        inputSurface?.release()
        inputSurface = null
    }
}
