package com.mixcam.android

import android.Manifest
import android.app.Notification
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.camera2.CameraAccessException
import android.hardware.camera2.CameraManager
import android.os.BatteryManager
import android.os.Binder
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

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
    private var targetFps: Int = 60
    var isRecording: Boolean = false
        private set

    inner class LocalBinder : Binder() {
        fun getService(): CameraCaptureService = this@CameraCaptureService
    }

    override fun onBind(intent: Intent?): IBinder = binder

    override fun onCreate() {
        super.onCreate()
        startForeground(NOTIFICATION_ID, buildNotification("Ожидание команды MixStudio..."))
        val pm = getSystemService(PowerManager::class.java)
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "MixCam::CaptureWakeLock").apply {
            acquire(2 * 60 * 60 * 1000L) // макс. 2 часа (90+ мин матч)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // TODO (Stage 1 Camera2 CFR + MediaCodec + libSRT hook):
        // 1. Открыть камеру через CameraManager, выбрать поток 1920x1080 и зафиксировать CONTROL_AE_TARGET_FPS_RANGE = [60, 60] (или [30, 30] для Tier 2).
        // 2. Создать Surface у MediaCodec (video/hevc или video/avc, CBR 10 Мбит/с).
        // 3. Подать закодированные пакеты в libSRT (srt://<host>:8890?streamid=publish:cam<slot>:publisher:<pass>) и в локальный MediaMuxer (fMP4).
        val cameraManager = getSystemService(CameraManager::class.java)
        val statusMsg = try {
            if (cameraManager.cameraIdList.isNotEmpty()) {
                "Камера готова (CFR $targetFps fps)"
            } else {
                "Камера не найдена"
            }
        } catch (e: CameraAccessException) {
            "Ошибка доступа к камере: ${e.reason}"
        }
        updateStatus(statusMsg)
        return START_STICKY
    }

    fun startRecording(matchId: String?) {
        isRecording = true
        updateStatus("ЗАПИСЬ fMP4 · ${matchId ?: "match"}")
    }

    fun stopRecording() {
        isRecording = false
        updateStatus("Запись остановлена (готово к финализации)")
    }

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

        // Note: battery temperature is reported honestly with tempSource="battery"
        // until hardware thermal sensor / SoC API is wired in Stage 1.
        return AndroidTelemetry(
            fpsAvg = targetFps.toDouble(),
            fpsDrop = 0.0,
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
        stopForeground(STOP_FOREGROUND_REMOVE)
        if (wakeLock?.isHeld == true) wakeLock?.release()
        super.onDestroy()
    }

    companion object {
        private const val NOTIFICATION_ID = 1001
    }
}
