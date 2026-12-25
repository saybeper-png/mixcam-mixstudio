package com.mixcam.android.recording

import android.media.MediaCodec
import android.media.MediaFormat
import android.media.MediaMuxer
import com.mixcam.android.core.FinalizedSegmentInfo
import com.mixcam.android.core.IRecorder
import java.io.File
import java.nio.ByteBuffer
import java.security.MessageDigest

/**
 * Crash-safe rolling MP4 recorder (rotates cleanly every 2s on keyframes so a sudden
 * power loss sacrifices at most the trailing <=2s fragment — Stage 0 / TZ v1.5 SLO).
 */
class FragmentedMp4Recorder(
    private val outputRootDir: File,
    private val segmentDurationUs: Long = 2_000_000L
) : IRecorder {
    private var muxer: MediaMuxer? = null
    private var videoTrackIndex = -1
    private var videoFormat: MediaFormat? = null
    private var currentFile: File? = null
    private var matchDir: File? = null
    private var segmentIndex = 0
    private var segmentStartUs = -1L
    private var isRecording = false
    private val finalizedSegments = mutableListOf<FinalizedSegmentInfo>()

    override fun start(matchId: String, tcStart: String) {
        finalizedSegments.clear()
        segmentIndex = 0
        segmentStartUs = -1L
        matchDir = File(outputRootDir, "recordings/$matchId").apply { mkdirs() }
        isRecording = true
    }

    fun setVideoFormat(format: MediaFormat) {
        videoFormat = format
        if (isRecording && muxer == null) {
            openNextSegment()
        }
    }

    fun writeVideoSample(buffer: ByteBuffer, info: MediaCodec.BufferInfo) {
        if (!isRecording || videoFormat == null) return
        val isKey = (info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
        if (segmentStartUs < 0L) {
            segmentStartUs = info.presentationTimeUs
        } else if (isKey && (info.presentationTimeUs - segmentStartUs) >= segmentDurationUs) {
            rotateSegment()
            segmentStartUs = info.presentationTimeUs
        }
        val activeMuxer = muxer ?: run {
            openNextSegment()
            muxer
        } ?: return
        if (videoTrackIndex >= 0) {
            activeMuxer.writeSampleData(videoTrackIndex, buffer, info)
        }
    }

    private fun openNextSegment() {
        val dir = matchDir ?: return
        val fmt = videoFormat ?: return
        segmentIndex += 1
        val file = File(dir, "seg_${segmentIndex.toString().padStart(5, '0')}.mp4")
        val m = MediaMuxer(file.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        videoTrackIndex = m.addTrack(fmt)
        m.start()
        muxer = m
        currentFile = file
    }

    private fun rotateSegment() {
        closeCurrentSegment()
        openNextSegment()
    }

    private fun closeCurrentSegment() {
        val m = muxer ?: return
        val f = currentFile
        runCatching { m.stop() }
        runCatching { m.release() }
        muxer = null
        currentFile = null
        videoTrackIndex = -1
        if (f != null && f.isFile && f.length() > 0L) {
            finalizedSegments.add(
                FinalizedSegmentInfo(
                    path = f.absolutePath,
                    sha256Hex = sha256(f),
                    bytesWritten = f.length(),
                    segmentIndex = segmentIndex
                )
            )
        }
    }

    override fun stopAndFinalize(): List<FinalizedSegmentInfo> {
        isRecording = false
        closeCurrentSegment()
        return finalizedSegments.toList()
    }

    private fun sha256(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { inp ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val read = inp.read(buf)
                if (read <= 0) break
                md.update(buf, 0, read)
            }
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }
}
