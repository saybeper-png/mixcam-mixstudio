package com.mixcam.android

import android.Manifest
import android.app.Notification
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.MediaCodec
import android.os.BatteryManager
import android.os.Binder
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.view.Surface
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.mixcam.android.capture.Camera2CfrController
import com.mixcam.android.capture.MediaCodecCfrEncoder
import com.mixcam.android.core.AbrController
import com.mixcam.android.core.FinalizedSegmentInfo
import com.mixcam.android.core.VideoCodecProfile
import com.mixcam.android.recording.FragmentedMp4Recorder
import com.mixcam.android.transport.SrtTransportAdapter
import com.mixcam.android.transport.UdpTsPacketSink
import java.nio.ByteBuffer

data class AndroidTelemetry(
    val fpsAvg: Double,
    val fpsDrop: Double,
    val tempC: Double,
    val batPct: Double,
    val tempSource: String,
    val thermalState: String
)

class CameraCaptureService : Service() {
    private val binder = LocalBinder()
    private var wakeLock: PowerManager.WakeLock? = null
    private lateinit var cameraController: Camera2CfrController
    private val encoder = MediaCodecCfrEncoder()
    private val abr = AbrController(initialBitrateBps = 6_000_000)
    private lateinit var recorder: FragmentedMp4Recorder
    private var srtTransport: SrtTransportAdapter? = null

    private var drainThread: Thread? = null
    @Volatile private var pipelineActive = false
    @Volatile var isRecording: Boolean = false
        private set
    @Volatile var isStreaming: Boolean = false
        private set
    @Volatile var latestRttMs: Double = 20.0
    @Volatile var lastFinalizedSegments: List<FinalizedSegmentInfo> = emptyList()
        private set
    private var activeProfile: VideoCodecProfile = VideoCodecProfile.H264_1080P60

    inner class LocalBinder : Binder() {
        fun getService(): CameraCaptureService = this@CameraCaptureService
    }

    override fun onBind(intent: Intent?): IBinder = binder

    override fun onCreate() {
        super.onCreate()
        cameraController = Camera2CfrController(this)
        recorder = FragmentedMp4Recorder(filesDir)
        startForeground(NOTIFICATION_ID, buildNotification("Ожидание команды MixStudio..."))
        val pm = getSystemService(PowerManager::class.java)
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "MixCam::CaptureWakeLock").apply {
            acquire(2 * 60 * 60 * 1000L) // макс. 2 часа (90+ мин матч)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        updateStatus("Камера готова к запуску (${activeProfile.fps} fps CFR)")
        return START_STICKY
    }

    fun startCapturePipeline(
        profile: VideoCodecProfile = VideoCodecProfile.H264_1080P60,
        previewSurface: Surface? = null,
        srtUrl: String? = null
    ) {
        stopCapturePipeline()
        activeProfile = profile
        val isHevc = profile == VideoCodecProfile.HEVC_1080P60
        val transport = SrtTransportAdapter(isHevc = isHevc, sink = UdpTsPacketSink()).also {
            if (!srtUrl.isNullOrBlank()) it.connect(srtUrl)
        }
        srtTransport = transport
        isStreaming = !srtUrl.isNullOrBlank()

        encoder.onFormatChanged = { fmt -> recorder.setVideoFormat(fmt) }
        encoder.onEncodedChunk = { chunk, info ->
            if (isRecording) {
                recorder.writeVideoSample(ByteBuffer.wrap(chunk.data), info)
            }
            if (isStreaming) {
                transport.sendVideoChunk(chunk)
            }
        }
        encoder.configure(profile, 1920, 1080)

        val surfaces = buildList {
            encoder.inputSurface?.let { add(it) }
            if (previewSurface != null && previewSurface.isValid) add(previewSurface)
        }
        cameraController.start(
            surfaces = surfaces,
            requestedFps = profile.fps,
            onError = { err -> updateStatus("Ошибка Camera2: $err") }
        )

        pipelineActive = true
        drainThread = Thread({
            while (pipelineActive) {
                runCatching { encoder.drainOutput(10_000L) }
            }
        }, "MixCam-CodecDrain").apply { start() }

        updateStatus("Пайплайн активен: ${profile.name}")
    }

    fun stopCapturePipeline() {
        pipelineActive = false
        runCatching { drainThread?.join(500L) }
        drainThread = null
        cameraController.stop()
        encoder.stop()
        srtTransport?.disconnect()
        srtTransport = null
        isStreaming = false
    }

    fun toggleAeAfLock(): Boolean = cameraController.toggleAeAfLock()

    fun toggleAutoFocus(): Boolean = cameraController.toggleAutoFocus()

    fun focusAtPoint(normX: Float, normY: Float) = cameraController.focusAtPoint(normX, normY)

    fun setManualExposure(iso: Int, shutterDenom: Int) = cameraController.setManualExposure(iso, shutterDenom)

    fun setManualWbKelvin(kelvin: Int) = cameraController.setManualWbKelvin(kelvin)

    fun resetAutoExposureAndWb() = cameraController.resetAutoExposureAndWb()

    fun toggleCameraFacing(): Boolean = cameraController.toggleCameraFacing()

    fun applyRemoteControl(param: String, value: Double) = cameraController.applyRemoteControl(param, value)

    /**
     * Tally-driven proxy/high bitrate switching:
     * - PGM -> 5.5 Mbps (full broadcast quality)
     * - PVW / OFF -> 0.6 Mbps (low Wi-Fi load proxy while local fMP4 stays full 1080p60)
     */
    fun applyTallyBitrate(tallyState: String) {
        if (!isStreaming) return
        val targetBps = if (tallyState == "PGM") 5_500_000 else 600_000
        encoder.updateBitrate(targetBps)
        updateStatus(
            if (tallyState == "PGM") "SRT PGM HIGH: 5.5 Mbps" else "SRT PROXY: 0.6 Mbps"
        )
    }

    fun startRecording(matchId: String?) {
        val mId = matchId ?: "local_match"
        recorder.start(mId, "00:00:00:00")
        isRecording = true
        updateStatus("ЗАПИСЬ fMP4 · $mId")
    }

    fun stopRecording() {
        isRecording = false
        lastFinalizedSegments = recorder.stopAndFinalize()
        updateStatus("Запись завершена (${lastFinalizedSegments.size} сегм.)")
    }

    fun getSentBytes(): Long = srtTransport?.sentBytes ?: 0L
    fun getMuxedPackets(): Long = srtTransport?.packetsMuxed ?: 0L

    fun readTelemetry(): AndroidTelemetry {
        val intent = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
        val tempTenths = intent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 350) ?: 350
        val pct = if (level >= 0 && scale > 0) (level * 100.0 / scale) else 100.0
        val batTempC = tempTenths / 10.0

        val pm = getSystemService(PowerManager::class.java)
        val thermalState = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            when (pm.currentThermalStatus) {
                PowerManager.THERMAL_STATUS_NONE, PowerManager.THERMAL_STATUS_LIGHT -> "nominal"
                PowerManager.THERMAL_STATUS_MODERATE -> "fair"
                PowerManager.THERMAL_STATUS_SEVERE -> "serious"
                PowerManager.THERMAL_STATUS_CRITICAL,
                PowerManager.THERMAL_STATUS_EMERGENCY,
                PowerManager.THERMAL_STATUS_SHUTDOWN -> "critical"
                else -> "unknown"
            }
        } else {
            "unknown"
        }

        val fpsStats = cameraController.readFpsStats()
        if (isStreaming) {
            abr.update(rttMs = latestRttMs, fpsDrop = fpsStats.fpsDropPct)?.let { newBps ->
                encoder.updateBitrate(newBps)
                updateStatus("SRT ABR: ${"%.1f".format(newBps / 1_000_000.0)} Mbps")
            }
        }
        return AndroidTelemetry(
            fpsAvg = fpsStats.fpsAvg,
            fpsDrop = fpsStats.fpsDropPct,
            tempC = batTempC,
            batPct = pct,
            tempSource = "battery",
            thermalState = thermalState
        )
    }

    private fun updateStatus(text: String) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) return
        }
        val nm = getSystemService(NotificationManager::class.java)
        nm.notify(NOTIFICATION_ID, buildNotification(text))
    }

    private fun buildNotification(content: String): Notification =
        NotificationCompat.Builder(this, MixCamApplication.CHANNEL_CAPTURE)
            .setContentTitle("MixCam · Активная камера")
            .setContentText(content)
            .setSmallIcon(android.R.drawable.ic_menu_camera)
            .setOngoing(true)
            .build()

    override fun onDestroy() {
        stopCapturePipeline()
        if (isRecording) stopRecording()
        stopForeground(STOP_FOREGROUND_REMOVE)
        if (wakeLock?.isHeld == true) wakeLock?.release()
        super.onDestroy()
    }

    companion object {
        private const val NOTIFICATION_ID = 1001
    }
}
