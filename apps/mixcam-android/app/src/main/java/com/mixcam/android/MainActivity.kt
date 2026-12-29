package com.mixcam.android

import android.Manifest
import android.content.ComponentName
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.IBinder
import android.provider.MediaStore
import android.view.MotionEvent
import android.view.PixelCopy
import android.view.ScaleGestureDetector
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import com.mixcam.android.capture.AudioLevelMonitor
import com.mixcam.android.core.AutoFrameState
import com.mixcam.android.core.AutoFramingController
import com.mixcam.android.core.VideoCodecProfile
import com.mixcam.android.transport.ControlWsClient
import com.mixcam.android.transport.LiveKitIntercomClient
import com.mixcam.android.transport.LocalHubServer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class MainActivity : ComponentActivity() {
    private var captureService: CameraCaptureService? = null
    private var serviceBound = false
    private lateinit var wsClient: ControlWsClient
    private val localHub = LocalHubServer(8080)
    private var previewSurface: Surface? = null
    private var hostRunning by mutableStateOf(false)
    private var hostIp by mutableStateOf("0.0.0.0")
    private var pgmSlot by mutableStateOf(1)
    private var pvwSlot by mutableStateOf(2)
    private var mixerFps by mutableStateOf(60)
    private var audioLevelPct by mutableStateOf(0f)
    private var audioPeakPct by mutableStateOf(0f)
    private var audioMonitor: AudioLevelMonitor? = null
    private var chatMessages by mutableStateOf<List<String>>(emptyList())
    private val previewBitmaps = mutableStateMapOf<Int, ImageBitmap>()
    private val previewTimestamps = mutableStateMapOf<Int, Long>()

    private var tallyState by mutableStateOf("OFF")
    private var isOledLock by mutableStateOf(false)
    private var showScopeGrid by mutableStateOf(false)
    private var isOrientationLocked by mutableStateOf(false)
    private var homeScore by mutableStateOf(0)
    private var awayScore by mutableStateOf(0)
    private var homeFouls by mutableStateOf(0)
    private var clockRunning by mutableStateOf(false)
    private var period by mutableStateOf(1)
    private var appMode by mutableStateOf("hybrid") // "camera" | "hybrid" | "console"
    private var horizonDeg by mutableStateOf(0f)
    private var sensorManager: SensorManager? = null
    private val horizonListener = object : SensorEventListener {
        override fun onSensorChanged(event: SensorEvent) {
            if (!showScopeGrid) return
            val x = event.values.getOrNull(0) ?: return
            val y = event.values.getOrNull(1) ?: return
            val deg = (kotlin.math.atan2(x.toDouble(), y.toDouble()) * 180.0 / Math.PI).toFloat()
            val norm = if (kotlin.math.abs(deg) > 90f) (if (deg > 0f) deg - 180f else deg + 180f) else deg
            horizonDeg = norm
        }
        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
    }
    private var wsConnected by mutableStateOf(false)
    private var pipelineRunning by mutableStateOf(false)
    private var aeAfLocked by mutableStateOf(false)
    private var autoFocusEnabled by mutableStateOf(true)
    private var statusText by mutableStateOf("Отключено")
    private var activeCueText by mutableStateOf<String?>(null)
    private val cueHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private var clearCueRunnable: Runnable? = null
    private var hostInput by mutableStateOf("192.168.0.205")
    private var portInput by mutableStateOf("8080")
    private var slotInput by mutableStateOf("3")
    private var tokenInput by mutableStateOf("")
    private var useTls by mutableStateOf(false)
    private var useHevcTier1 by mutableStateOf(false)
    private var permissionsGranted by mutableStateOf(false)

    private val permissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { result ->
        val camOk = result[Manifest.permission.CAMERA] == true || hasPermission(Manifest.permission.CAMERA)
        val micOk = result[Manifest.permission.RECORD_AUDIO] == true || hasPermission(Manifest.permission.RECORD_AUDIO)
        permissionsGranted = camOk && micOk
        if (permissionsGranted) {
            startAndBindCaptureService()
        } else {
            statusText = "Нужны разрешения на камеру и микрофон"
        }
    }

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            captureService = (service as CameraCaptureService.LocalBinder).getService()
            serviceBound = true
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            captureService = null
            serviceBound = false
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        val prefs = getSharedPreferences("mixcam_prefs", Context.MODE_PRIVATE)
        hostInput = prefs.getString("host", hostInput) ?: hostInput
        portInput = prefs.getString("port", portInput) ?: portInput
        slotInput = prefs.getString("slot", slotInput) ?: slotInput
        tokenInput = prefs.getString("token", tokenInput) ?: tokenInput
        useTls = prefs.getBoolean("use_tls", useTls)
        useHevcTier1 = prefs.getBoolean("use_hevc", useHevcTier1)
        appMode = prefs.getString("app_mode", appMode) ?: appMode
        mixerFps = if (prefs.getInt("mixer_fps", 60) == 30) 30 else 60
        localHub.mixer.setTargetFps(mixerFps)

        fun savePrefs() {
            prefs.edit()
                .putString("host", hostInput.trim())
                .putString("port", portInput.trim())
                .putString("slot", slotInput.trim())
                .putString("token", tokenInput.trim())
                .putBoolean("use_tls", useTls)
                .putBoolean("use_hevc", useHevcTier1)
                .putString("app_mode", appMode)
                .putInt("mixer_fps", mixerFps)
                .apply()
        }

        wsClient = ControlWsClient().apply {
            telemetryProvider = { captureService?.readTelemetry() }
            onConnectionChanged = { ok, msg ->
                runOnUiThread {
                    wsConnected = ok
                    statusText = msg
                }
            }
            onTallyChanged = { state, lock ->
                runOnUiThread {
                    tallyState = state
                    captureService?.applyTallyBitrate(state)
                    applyOledLock(lock)
                }
            }
            onRecordingCommand = { rec, matchId ->
                runOnUiThread {
                    if (rec) captureService?.startRecording(matchId) else captureService?.stopRecording()
                }
            }
            onFailoverPromoted = { promoted ->
                runOnUiThread {
                    if (promoted == wsClient.slot) tallyState = "PGM"
                }
            }
            onProtocolError = { code, name ->
                runOnUiThread { statusText = "Ошибка $code: $name" }
            }
            onIntercomAudio = { audioBytes ->
                runCatching {
                    val tmp = java.io.File.createTempFile("ptt_", ".webm", cacheDir)
                    tmp.writeBytes(audioBytes)
                    android.media.MediaPlayer().apply {
                        setDataSource(tmp.absolutePath)
                        setOnCompletionListener { mp ->
                            mp.release()
                            tmp.delete()
                        }
                        prepare()
                        start()
                    }
                }
            }
            onScoreUpdated = { hs, as_, hf, _ ->
                runOnUiThread {
                    hs?.let { homeScore = it }
                    as_?.let { awayScore = it }
                    hf?.let { homeFouls = it }
                }
            }
            onClockUpdated = { running, per ->
                runOnUiThread {
                    clockRunning = running
                    per?.let { period = it }
                }
            }
            onChatUpdated = { msgs ->
                runOnUiThread { chatMessages = msgs }
            }
            onCameraControl = { param, value ->
                runOnUiThread {
                    captureService?.applyRemoteControl(param, value)
                    statusText = "CAM CTRL: $param = $value"
                }
            }
            onCameraCue = { text, durationMs ->
                runOnUiThread {
                    activeCueText = text
                    clearCueRunnable?.let { cueHandler.removeCallbacks(it) }
                    val r = Runnable { activeCueText = null }
                    clearCueRunnable = r
                    cueHandler.postDelayed(r, durationMs.coerceIn(500L, 15000L))
                }
            }
        }

        ensurePermissionsAndStartService()
        intent?.data?.let { uri ->
            if (uri.scheme == "mixcam") {
                uri.getQueryParameter("host")?.takeIf { it.isNotBlank() }?.let { hostInput = it }
                uri.getQueryParameter("port")?.takeIf { it.isNotBlank() }?.let { portInput = it }
                uri.getQueryParameter("slot")?.takeIf { it.isNotBlank() }?.let { slotInput = it }
                uri.getQueryParameter("token")?.takeIf { it.isNotBlank() }?.let { tokenInput = it }
                savePrefs()
            }
        }

        if (tokenInput.isNotBlank()) {
            wsClient.host = hostInput.trim()
            wsClient.port = portInput.toIntOrNull() ?: 8080
            wsClient.slot = (slotInput.toIntOrNull() ?: 3).coerceIn(1, 9)
            wsClient.token = tokenInput.trim()
            wsClient.useTls = useTls
            wsClient.connect()
        }

        localHub.onRemoteCommand = { type, payload ->
            runOnUiThread {
                pgmSlot = localHub.pgmSlot
                pvwSlot = localHub.pvwSlot
                if (type == "score.update") {
                    homeScore = localHub.homeScore
                    awayScore = localHub.awayScore
                    homeFouls = localHub.homeFouls
                    clockRunning = localHub.clockRunning
                    period = localHub.period
                }
            }
        }
        localHub.onPreviewUpdated = { s, jpeg ->
            val bmp = runCatching { BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size)?.asImageBitmap() }.getOrNull()
            if (bmp != null) {
                runOnUiThread {
                    previewBitmaps[s] = bmp
                    previewTimestamps[s] = System.currentTimeMillis()
                }
            }
        }

        sensorManager = getSystemService(Context.SENSOR_SERVICE) as? SensorManager
        audioMonitor = AudioLevelMonitor { lvl, peak ->
            runOnUiThread {
                audioLevelPct = lvl
                audioPeakPct = peak
            }
        }
        if (hasPermission(Manifest.permission.RECORD_AUDIO)) {
            audioMonitor?.start()
        }
        setContent {
            MaterialTheme {
                MixCamScreen(
                    tallyState = tallyState,
                    isOledLock = isOledLock,
                    showScopeGrid = showScopeGrid,
                    horizonDeg = horizonDeg,
                    onToggleScopeGrid = { showScopeGrid = !showScopeGrid },
                    isOrientationLocked = isOrientationLocked,
                    onToggleOrientationLock = {
                        isOrientationLocked = !isOrientationLocked
                        requestedOrientation = if (isOrientationLocked) {
                            android.content.pm.ActivityInfo.SCREEN_ORIENTATION_LOCKED
                        } else {
                            android.content.pm.ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
                        }
                    },
                    onLocalZoom = { z ->
                        captureService?.applyRemoteControl("zoom", z.toDouble())
                    },
                    onToggleCameraFacing = {
                        val front = captureService?.toggleCameraFacing() ?: false
                        statusText = if (front) "Фронтальная камера" else "Основная камера"
                    },
                    autoFocusEnabled = autoFocusEnabled,
                    onToggleAutoFocus = {
                        autoFocusEnabled = captureService?.toggleAutoFocus() ?: !autoFocusEnabled
                        aeAfLocked = if (autoFocusEnabled) false else aeAfLocked
                        statusText = if (autoFocusEnabled) "Фокус: AF авто" else "Фокус: MF ручной"
                    },
                    onTapToFocus = { nx, ny ->
                        captureService?.focusAtPoint(nx, ny)
                        autoFocusEnabled = true
                        aeAfLocked = false
                    },
                    onManualExposure = { iso, shutter ->
                        captureService?.setManualExposure(iso, shutter)
                    },
                    onManualWb = { kelvin ->
                        captureService?.setManualWbKelvin(kelvin)
                    },
                    onResetAutoExposure = {
                        captureService?.resetAutoExposureAndWb()
                    },
                    onCapturePreviewThumb = { callback ->
                        val surf = previewSurface
                        if (surf != null && surf.isValid) {
                            val bmp = Bitmap.createBitmap(240, 135, Bitmap.Config.ARGB_8888)
                            runCatching {
                                PixelCopy.request(surf, bmp, { copyRes ->
                                    if (copyRes == PixelCopy.SUCCESS) {
                                        val baos = java.io.ByteArrayOutputStream()
                                        bmp.compress(Bitmap.CompressFormat.JPEG, 38, baos)
                                        callback(baos.toByteArray())
                                    }
                                    bmp.recycle()
                                }, cueHandler)
                            }.onFailure { bmp.recycle() }
                        }
                    },
                    onStoreHostFrame = { s, jpeg ->
                        localHub.storeFrame(s, jpeg)
                    },
                    chatMessages = chatMessages,
                    homeScore = homeScore,
                    awayScore = awayScore,
                    homeFouls = homeFouls,
                    clockRunning = clockRunning,
                    period = period,
                    appMode = appMode,
                    hostRunning = hostRunning,
                    hostIp = hostIp,
                    pgmSlot = pgmSlot,
                    pvwSlot = pvwSlot,
                    mixerFps = mixerFps,
                    audioLevelPct = audioLevelPct,
                    audioPeakPct = audioPeakPct,
                    onToggleMixerFps = {
                        val next = if (mixerFps == 60) 30 else 60
                        mixerFps = next
                        localHub.mixer.setTargetFps(next)
                        savePrefs()
                    },
                    previewBitmaps = previewBitmaps,
                    previewTimestamps = previewTimestamps,
                    onToggleHost = {
                        if (hostRunning) {
                            localHub.stop()
                            hostRunning = false
                            statusText = "Хост выкл."
                        } else {
                            localHub.start()
                            hostRunning = true
                            hostIp = localHub.localIp
                            statusText = "ХОСТ: $hostIp:8080"
                        }
                    },
                    onUpdatePreview = { s, bmp ->
                        previewBitmaps[s] = bmp
                        previewTimestamps[s] = System.currentTimeMillis()
                    },
                    onAppModeChange = { nextMode ->
                        appMode = nextMode
                        savePrefs()
                    },
                    onQuickCommand = { type, payload ->
                        localHub.applyLocalCommand(type, payload)
                        if (type == "scene.switch") {
                            pgmSlot = localHub.pgmSlot
                            pvwSlot = localHub.pvwSlot
                        }
                        if (type == "score.update") {
                            if (payload.has("home_score")) homeScore = payload.optInt("home_score")
                            if (payload.has("away_score")) awayScore = payload.optInt("away_score")
                            if (payload.has("home_fouls")) homeFouls = payload.optInt("home_fouls")
                            if (payload.has("clock_running")) clockRunning = payload.optBoolean("clock_running")
                            if (payload.has("period")) period = payload.optInt("period")
                        }
                        wsClient.sendQuickCommand(type, payload)
                    },
                    wsConnected = wsConnected,
                    pipelineRunning = pipelineRunning,
                    aeAfLocked = aeAfLocked,
                    useHevcTier1 = useHevcTier1,
                    statusText = statusText,
                    activeCueText = activeCueText,
                    host = hostInput,
                    port = portInput,
                    slot = slotInput,
                    token = tokenInput,
                    useTls = useTls,
                    onHostChange = { hostInput = it; savePrefs() },
                    onPortChange = { portInput = it; savePrefs() },
                    onSlotChange = { slotInput = it; savePrefs() },
                    onTokenChange = { tokenInput = it; savePrefs() },
                    onTlsChange = { useTls = it; savePrefs() },
                    onHevcChange = { useHevcTier1 = it; savePrefs() },
                    onPreviewSurfaceReady = { surf -> previewSurface = surf },
                    onTogglePipeline = {
                        val svc = captureService
                        if (svc == null) {
                            statusText = "Сервис камеры ещё не готов"
                        } else if (pipelineRunning) {
                            svc.stopCapturePipeline()
                            pipelineRunning = false
                            statusText = "Захват остановлен"
                        } else {
                            val profile = if (useHevcTier1) VideoCodecProfile.HEVC_1080P60 else VideoCodecProfile.H264_1080P60
                            val slotNum = (slotInput.toIntOrNull() ?: 3).coerceIn(1, 9)
                            val srtUrl = "srt://${hostInput.trim()}:8890?streamid=publish:cam$slotNum:publisher:dev-publish-pass"
                            svc.startCapturePipeline(profile, previewSurface, srtUrl)
                            pipelineRunning = true
                            statusText = "Захват ${profile.name} → SRT"
                        }
                    },
                    onToggleAeAf = {
                        aeAfLocked = captureService?.toggleAeAfLock() ?: aeAfLocked
                    },
                    onToggleWs = {
                        if (wsConnected) {
                            wsClient.disconnect()
                        } else {
                            wsClient.host = hostInput.trim()
                            wsClient.port = portInput.toIntOrNull() ?: 8080
                            wsClient.slot = (slotInput.toIntOrNull() ?: 3).coerceIn(1, 9)
                            wsClient.token = tokenInput.trim()
                            wsClient.useTls = useTls
                            savePrefs()
                            wsClient.connect()
                        }
                    },
                    onToggleOled = { applyOledLock(!isOledLock) }
                )
            }
        }
    }

    private fun hasPermission(perm: String): Boolean =
        ContextCompat.checkSelfPermission(this, perm) == PackageManager.PERMISSION_GRANTED

    private fun ensurePermissionsAndStartService() {
        val needed = mutableListOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            needed.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        val missing = needed.filterNot { hasPermission(it) }
        if (missing.isEmpty()) {
            permissionsGranted = true
            startAndBindCaptureService()
        } else {
            permissionLauncher.launch(missing.toTypedArray())
        }
    }

    private fun startAndBindCaptureService() {
        val svcIntent = Intent(this, CameraCaptureService::class.java)
        startForegroundService(svcIntent)
        bindService(svcIntent, connection, Context.BIND_AUTO_CREATE)
    }

    private fun applyOledLock(enabled: Boolean) {
        isOledLock = enabled
        val lp = window.attributes
        lp.screenBrightness = if (enabled) 0.02f else WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
        window.attributes = lp
    }

    override fun onPause() {
        sensorManager?.unregisterListener(horizonListener)
        audioMonitor?.stop()
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        if (hasPermission(Manifest.permission.RECORD_AUDIO)) {
            audioMonitor?.start()
        }
        sensorManager?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)?.let { accel ->
            sensorManager?.registerListener(horizonListener, accel, SensorManager.SENSOR_DELAY_UI)
        }
    }

    override fun onDestroy() {
        audioMonitor?.stop()
        localHub.stop()
        wsClient.disconnect()
        if (serviceBound) {
            unbindService(connection)
            serviceBound = false
        }
        super.onDestroy()
    }
}

@OptIn(ExperimentalFoundationApi::class)
private data class MixCamPluginProfile(
    val id: String,
    val name: String,
    val heroLabel: String,
    val windowSec: Int,
    val tag: String,
    val addsScore: Boolean
)

private val ALL_PLUGIN_PROFILES = listOf(
    MixCamPluginProfile("futsal", "⚽ Футзал", "ГОЛ+12с", 12, "GOAL", true),
    MixCamPluginProfile("football", "⚽ Футбол", "ГОЛ+12с", 12, "GOAL", true),
    MixCamPluginProfile("basketball", "🏀 Баскетбол", "ДАНК+10с", 10, "HIGHLIGHT", true),
    MixCamPluginProfile("volleyball", "🏐 Волейбол", "РОЗ.+10с", 10, "RALLY", true),
    MixCamPluginProfile("table_tennis", "🏓 Наст. тен.", "ОЧКО+8с", 8, "POINT", true),
    MixCamPluginProfile("tennis", "🎾 Б. теннис", "ЭЙС+10с", 10, "ACE", true),
    MixCamPluginProfile("chess", "♟ Шахматы 50", "ЗЕВОК+12с", 12, "BLUNDER", false),
    MixCamPluginProfile("checkers", "⛀ Шашки 50", "УДАР+10с", 10, "CAPTURE", false),
    MixCamPluginProfile("go", "⚫⚪ Го 50", "КО+12с", 12, "KO_FIGHT", false)
)

@Composable
private fun MixCamScreen(
    tallyState: String,
    isOledLock: Boolean,
    showScopeGrid: Boolean,
    horizonDeg: Float,
    onToggleScopeGrid: () -> Unit,
    isOrientationLocked: Boolean,
    onToggleOrientationLock: () -> Unit,
    onLocalZoom: (Float) -> Unit,
    onToggleCameraFacing: () -> Unit,
    autoFocusEnabled: Boolean,
    onToggleAutoFocus: () -> Unit,
    onTapToFocus: (Float, Float) -> Unit,
    onManualExposure: (Int, Int) -> Unit,
    onManualWb: (Int) -> Unit,
    onResetAutoExposure: () -> Unit,
    onCapturePreviewThumb: ((ByteArray) -> Unit) -> Unit,
    onStoreHostFrame: (Int, ByteArray) -> Unit,
    chatMessages: List<String>,
    homeScore: Int,
    awayScore: Int,
    homeFouls: Int,
    clockRunning: Boolean,
    period: Int,
    appMode: String,
    hostRunning: Boolean,
    hostIp: String,
    pgmSlot: Int,
    pvwSlot: Int,
    mixerFps: Int,
    audioLevelPct: Float,
    audioPeakPct: Float,
    onToggleMixerFps: () -> Unit,
    previewBitmaps: Map<Int, ImageBitmap>,
    previewTimestamps: Map<Int, Long>,
    onToggleHost: () -> Unit,
    onUpdatePreview: (Int, ImageBitmap) -> Unit,
    onAppModeChange: (String) -> Unit,
    onQuickCommand: (String, org.json.JSONObject) -> Unit,
    wsConnected: Boolean,
    pipelineRunning: Boolean,
    aeAfLocked: Boolean,
    useHevcTier1: Boolean,
    statusText: String,
    activeCueText: String?,
    host: String,
    port: String,
    slot: String,
    token: String,
    useTls: Boolean,
    onHostChange: (String) -> Unit,
    onPortChange: (String) -> Unit,
    onSlotChange: (String) -> Unit,
    onTokenChange: (String) -> Unit,
    onTlsChange: (Boolean) -> Unit,
    onHevcChange: (Boolean) -> Unit,
    onPreviewSurfaceReady: (Surface?) -> Unit,
    onTogglePipeline: () -> Unit,
    onToggleAeAf: () -> Unit,
    onToggleWs: () -> Unit,
    onToggleOled: () -> Unit
) {
    val context = LocalContext.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val liveKitClient = remember { LiveKitIntercomClient(context) }
    val borderColor = when (tallyState) {
        "PGM" -> Color.Red
        "PVW" -> Color.Green
        else -> Color.DarkGray
    }
    var showStudioConsole by remember { mutableStateOf(false) }
    var showMiniConsole by remember { mutableStateOf(appMode != "camera") }
    var hudHidden by remember { mutableStateOf(false) }
    var showRecordingsDialog by remember { mutableStateOf(false) }
    var showInstantReplayDialog by remember { mutableStateOf(false) }
    var showQrScannerDialog by remember { mutableStateOf(false) }
    var showSettingsFields by remember { mutableStateOf(false) }
    var showChatOverlay by remember { mutableStateOf(false) }
    var showZebraAssist by remember { mutableStateOf(false) }
    var showAiFraming by remember { mutableStateOf(false) }
    val aiController = remember { AutoFramingController() }
    var aiFrameState by remember { mutableStateOf(AutoFrameState(0.5f, 0.5f, 1.0f, 0f, "ШИРОКИЙ")) }
    var deviceTempC by remember { mutableStateOf(35.0) }
    var appCpuPct by remember { mutableStateOf(0) }
    var selectedZoom by remember { mutableStateOf(1f) }
    var intercomToast by remember { mutableStateOf<String?>(null) }
    var miniTransition by remember { mutableStateOf("CUT") }
    var recElapsedSec by remember { mutableStateOf(0) }
    var lastSavedText by remember { mutableStateOf<String?>(null) }
    var focusPoint by remember { mutableStateOf<Pair<Float, Float>?>(null) }
    var thermalWarn by remember { mutableStateOf(false) }
    var showPerfGraph by remember { mutableStateOf(false) }
    var cpuHistory by remember { mutableStateOf(listOf<Int>()) }
    var tempHistory by remember { mutableStateOf(listOf<Double>()) }
    var goalFlash by remember { mutableStateOf(false) }
    var showManualWheel by remember { mutableStateOf(false) }
    var manualIso by remember { mutableStateOf(400) }
    var manualShutter by remember { mutableStateOf(120) }
    var manualWb by remember { mutableStateOf(4800) }
    val prefs = remember { context.getSharedPreferences("mixcam_prefs", Context.MODE_PRIVATE) }
    var activePluginId by remember { mutableStateOf(prefs.getString("active_plugin_id", "futsal") ?: "futsal") }
    var simpleOperatorMode by remember { mutableStateOf(prefs.getBoolean("simple_operator_mode", false)) }
    var showVirtualCams by remember { mutableStateOf(false) }
    var activeVirtualCam by remember { mutableStateOf("wide") }
    var liveKitMicOn by remember { mutableStateOf(true) }
    var networkLabel by remember { mutableStateOf("NET") }
    val activePlugin = ALL_PLUGIN_PROFILES.firstOrNull { it.id == activePluginId } ?: ALL_PLUGIN_PROFILES[0]
    var shotClockSec by remember { mutableStateOf(24) }
    var shotClockRunning by remember { mutableStateOf(false) }
    var serveIsHome by remember { mutableStateOf(true) }
    var boardSummaries by remember { mutableStateOf(listOf<Triple<String, Int, Boolean>>()) }
    val isLandscape = LocalConfiguration.current.orientation == Configuration.ORIENTATION_LANDSCAPE

    LaunchedEffect(shotClockRunning, activePluginId) {
        if (!shotClockRunning || activePluginId != "basketball") return@LaunchedEffect
        while (shotClockRunning && shotClockSec > 0) {
            delay(1000L)
            shotClockSec = (shotClockSec - 1).coerceAtLeast(0)
        }
        if (shotClockSec == 0) shotClockRunning = false
    }

    LaunchedEffect(activePluginId, host, port, useTls) {
        if (activePluginId !in setOf("chess", "checkers", "go")) return@LaunchedEffect
        while (true) {
            withContext(Dispatchers.IO) {
                runCatching {
                    val scheme = if (useTls) "https" else "http"
                    val u = java.net.URL("$scheme://$host:$port/api/plugins/board/state?game=$activePluginId")
                    val conn = (u.openConnection() as java.net.HttpURLConnection).apply {
                        connectTimeout = 1500
                        readTimeout = 1500
                    }
                    val body = conn.inputStream.bufferedReader().readText()
                    val arr = org.json.JSONObject(body).optJSONArray("boards")
                    val list = mutableListOf<Triple<String, Int, Boolean>>()
                    if (arr != null) {
                        for (i in 0 until arr.length().coerceAtMost(8)) {
                            val item = arr.getJSONObject(i)
                            list.add(
                                Triple(
                                    item.optString("board_id", "?"),
                                    item.optDouble("eval_cp", 0.0).toInt(),
                                    item.optBoolean("auto_pgm_recommended", false)
                                )
                            )
                        }
                    }
                    boardSummaries = list
                    conn.disconnect()
                }
            }
            delay(3000L)
        }
    }

    LaunchedEffect(goalFlash) {
        if (goalFlash) {
            kotlinx.coroutines.delay(450)
            goalFlash = false
        }
    }

    LaunchedEffect(lastSavedText) {
        if (!lastSavedText.isNullOrBlank()) {
            delay(1800L)
            lastSavedText = null
        }
    }

    LaunchedEffect(Unit) {
        runCatching {
            val cm = context.getSystemService(android.net.ConnectivityManager::class.java)
            var lastNetSig = ""
            val cb = object : android.net.ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: android.net.Network) {
                    val caps = cm?.getNetworkCapabilities(network)
                    val label = when {
                        caps?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) == true -> "Wi-Fi"
                        caps?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_CELLULAR) == true -> "5G/LTE"
                        else -> "NET"
                    }
                    networkLabel = label
                    if (lastNetSig.isNotEmpty() && lastNetSig != label) {
                        lastSavedText = "Сеть: $label (переподключение…)"
                        if (wsConnected) onToggleWs()
                    }
                    lastNetSig = label
                }
            }
            cm?.registerDefaultNetworkCallback(cb)
        }
    }

    LaunchedEffect(focusPoint) {
        if (focusPoint != null) {
            kotlinx.coroutines.delay(1400)
            focusPoint = null
        }
    }

    LaunchedEffect(appMode) {
        showMiniConsole = appMode != "camera"
    }

    LaunchedEffect(Unit) {
        var prevCpuMs = android.os.Process.getElapsedCpuTime()
        var prevWallMs = android.os.SystemClock.elapsedRealtime()
        val cores = Runtime.getRuntime().availableProcessors().coerceAtLeast(1)
        while (true) {
            delay(2000L)
            val nowCpuMs = android.os.Process.getElapsedCpuTime()
            val nowWallMs = android.os.SystemClock.elapsedRealtime()
            val wallDelta = (nowWallMs - prevWallMs).coerceAtLeast(1L)
            val cpuDelta = (nowCpuMs - prevCpuMs).coerceAtLeast(0L)
            appCpuPct = ((cpuDelta.toDouble() / (wallDelta.toDouble() * cores)) * 100.0).toInt().coerceIn(0, 100)
            prevCpuMs = nowCpuMs
            prevWallMs = nowWallMs
            runCatching {
                val batIntent = context.registerReceiver(null, android.content.IntentFilter(android.content.Intent.ACTION_BATTERY_CHANGED))
                val tempTenths = batIntent?.getIntExtra(android.os.BatteryManager.EXTRA_TEMPERATURE, 350) ?: 350
                deviceTempC = tempTenths / 10.0
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                runCatching {
                    val pm = context.getSystemService(android.os.PowerManager::class.java)
                    thermalWarn = (pm?.currentThermalStatus ?: 0) >= android.os.PowerManager.THERMAL_STATUS_SEVERE
                }
            } else {
                thermalWarn = deviceTempC >= 43.0
            }
            cpuHistory = (cpuHistory + appCpuPct).takeLast(15)
            tempHistory = (tempHistory + deviceTempC).takeLast(15)
        }
    }

    LaunchedEffect(showAiFraming) {
        if (!showAiFraming) return@LaunchedEffect
        aiController.reset()
        while (true) {
            aiFrameState = aiController.stepDemo(0.08)
            delay(80L)
        }
    }

    LaunchedEffect(pipelineRunning) {
        if (!pipelineRunning) {
            recElapsedSec = 0
        } else {
            while (true) {
                delay(1000L)
                recElapsedSec += 1
            }
        }
    }

    LaunchedEffect(showMiniConsole, appMode, host, port, useTls, hostRunning) {
        if (hostRunning || (!showMiniConsole && appMode != "console")) return@LaunchedEffect
        val scheme = if (useTls) "https" else "http"
        val base = "$scheme://${host.trim()}:${port.trim()}"
        while (true) {
            withContext(Dispatchers.IO) {
                for (camSlot in 1..4) {
                    runCatching {
                        val conn = (URL("$base/api/preview/frame/$camSlot").openConnection() as HttpURLConnection).apply {
                            connectTimeout = 1200
                            readTimeout = 1500
                            requestMethod = "GET"
                            useCaches = false
                        }
                        try {
                            if (conn.responseCode == 200) {
                                val bytes = conn.inputStream.readBytes()
                                val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
                                if (bmp != null) {
                                    withContext(Dispatchers.Main) { onUpdatePreview(camSlot, bmp) }
                                }
                            }
                        } finally {
                            conn.disconnect()
                        }
                    }
                }
            }
            delay(150L)
        }
    }

    // Periodically capture lightweight 240x135 JPEG proxy frame (~6-7 fps) from live SurfaceView and send to Host/PC
    LaunchedEffect(pipelineRunning, hostRunning, host, port, useTls, slot) {
        if (!pipelineRunning) return@LaunchedEffect
        val slotNum = (slot.toIntOrNull() ?: 3).coerceIn(1, 9)
        val scheme = if (useTls) "https" else "http"
        val uploadUrl = "$scheme://${host.trim()}:${port.trim()}/api/preview/frame?slot=$slotNum"
        while (true) {
            delay(150L)
            onCapturePreviewThumb { jpeg ->
                if (hostRunning) {
                    onStoreHostFrame(slotNum, jpeg)
                } else {
                    Thread {
                        runCatching {
                            val conn = (URL(uploadUrl).openConnection() as HttpURLConnection).apply {
                                connectTimeout = 1500
                                readTimeout = 1500
                                requestMethod = "POST"
                                doOutput = true
                                setRequestProperty("Content-Type", "image/jpeg")
                            }
                            try {
                                conn.outputStream.use { it.write(jpeg) }
                                conn.responseCode
                            } finally {
                                conn.disconnect()
                            }
                        }
                    }.start()
                }
            }
        }
    }

    fun formatRecTime(sec: Int): String {
        val h = sec / 3600
        val m = (sec % 3600) / 60
        val s = sec % 60
        return if (h > 0) String.format(Locale.US, "%d:%02d:%02d", h, m, s)
        else String.format(Locale.US, "%02d:%02d", m, s)
    }

    var dragAccum by remember { mutableStateOf(0f) }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .border(width = if (isOledLock) 8.dp else 3.dp, color = borderColor)
            .pointerInput(isOledLock, showStudioConsole) {
                if (isOledLock || showStudioConsole) return@pointerInput
                detectVerticalDragGestures(
                    onDragStart = { dragAccum = 0f },
                    onVerticalDrag = { _, dragAmount -> dragAccum += dragAmount },
                    onDragEnd = {
                        if (dragAccum < -80f) {
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            when {
                                hudHidden -> hudHidden = false
                                !showMiniConsole -> {
                                    showMiniConsole = true
                                    if (appMode == "camera") onAppModeChange("hybrid")
                                }
                                else -> showSettingsFields = true
                            }
                        } else if (dragAccum > 80f) {
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            when {
                                showSettingsFields -> showSettingsFields = false
                                showMiniConsole && appMode != "console" -> showMiniConsole = false
                                appMode != "console" -> hudHidden = true
                            }
                        }
                        dragAccum = 0f
                    }
                )
            }
            .then(
                if (isOledLock) {
                    Modifier.combinedClickable(onClick = {}, onLongClick = onToggleOled)
                } else {
                    Modifier
                }
            )
    ) {
        if (!isOledLock && appMode != "console") {
            AndroidView(
                factory = { ctx ->
                    SurfaceView(ctx).apply {
                        val scaleDetector = ScaleGestureDetector(
                            ctx,
                            object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
                                override fun onScale(detector: ScaleGestureDetector): Boolean {
                                    val next = (selectedZoom * detector.scaleFactor).coerceIn(1f, 5f)
                                    selectedZoom = next
                                    onLocalZoom(next)
                                    return true
                                }
                            }
                        )
                        setOnTouchListener { v, ev ->
                            if (ev.pointerCount >= 2) {
                                scaleDetector.onTouchEvent(ev)
                                true
                            } else if (ev.action == MotionEvent.ACTION_UP && v.width > 0 && v.height > 0) {
                                val nx = (ev.x / v.width.toFloat()).coerceIn(0f, 1f)
                                val ny = (ev.y / v.height.toFloat()).coerceIn(0f, 1f)
                                focusPoint = nx to ny
                                onTapToFocus(nx, ny)
                                true
                            } else {
                                true
                            }
                        }
                        holder.addCallback(object : SurfaceHolder.Callback {
                            override fun surfaceCreated(holder: SurfaceHolder) = onPreviewSurfaceReady(holder.surface)
                            override fun surfaceChanged(holder: SurfaceHolder, f: Int, w: Int, h: Int) = onPreviewSurfaceReady(holder.surface)
                            override fun surfaceDestroyed(holder: SurfaceHolder) = onPreviewSurfaceReady(null)
                        })
                    }
                },
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer {
                        val s = when (activeVirtualCam) {
                            "left", "right" -> 1.8f
                            "center" -> 2.0f
                            else -> 1.0f
                        }
                        scaleX = s
                        scaleY = s
                        translationX = when (activeVirtualCam) {
                            "left" -> size.width * 0.22f
                            "right" -> -size.width * 0.22f
                            else -> 0f
                        }
                    }
            )
            focusPoint?.let { (nx, ny) ->
                androidx.compose.foundation.Canvas(modifier = Modifier.fillMaxSize()) {
                    val cx = size.width * nx
                    val cy = size.height * ny
                    val boxSize = 72f
                    drawRect(
                        color = Color(0xFFFACC15),
                        topLeft = androidx.compose.ui.geometry.Offset(cx - boxSize / 2f, cy - boxSize / 2f),
                        size = androidx.compose.ui.geometry.Size(boxSize, boxSize),
                        style = androidx.compose.ui.graphics.drawscope.Stroke(width = 3.5f)
                    )
                    drawCircle(
                        color = Color(0xFFFACC15),
                        radius = 5f,
                        center = androidx.compose.ui.geometry.Offset(cx, cy)
                    )
                }
            }
            if (showAiFraming) {
                androidx.compose.foundation.Canvas(modifier = Modifier.fillMaxSize()) {
                    val fw = size.width / aiFrameState.targetZoom
                    val fh = size.height / aiFrameState.targetZoom
                    val cx = (size.width * aiFrameState.centerX).coerceIn(fw / 2f, size.width - fw / 2f)
                    val cy = (size.height * aiFrameState.centerY).coerceIn(fh / 2f, size.height - fh / 2f)
                    drawRect(
                        color = Color(0xFF22C55E),
                        topLeft = androidx.compose.ui.geometry.Offset(cx - fw / 2f, cy - fh / 2f),
                        size = androidx.compose.ui.geometry.Size(fw, fh),
                        style = androidx.compose.ui.graphics.drawscope.Stroke(width = 4f)
                    )
                    drawCircle(
                        color = Color(0xFFFACC15),
                        radius = 10f,
                        center = androidx.compose.ui.geometry.Offset(
                            size.width * aiFrameState.centerX,
                            size.height * aiFrameState.centerY
                        )
                    )
                }
            }
            if (showScopeGrid) {
                androidx.compose.foundation.Canvas(modifier = Modifier.fillMaxSize()) {
                    val w = size.width
                    val h = size.height
                    val c = Color.Yellow.copy(alpha = 0.45f)
                    drawLine(c, androidx.compose.ui.geometry.Offset(w / 3f, 0f), androidx.compose.ui.geometry.Offset(w / 3f, h), strokeWidth = 2f)
                    drawLine(c, androidx.compose.ui.geometry.Offset(2f * w / 3f, 0f), androidx.compose.ui.geometry.Offset(2f * w / 3f, h), strokeWidth = 2f)
                    drawLine(c, androidx.compose.ui.geometry.Offset(0f, h / 3f), androidx.compose.ui.geometry.Offset(w, h / 3f), strokeWidth = 2f)
                    drawLine(c, androidx.compose.ui.geometry.Offset(0f, 2f * h / 3f), androidx.compose.ui.geometry.Offset(w, 2f * h / 3f), strokeWidth = 2f)

                    // 80% Safe Title margin (Broadcast guide)
                    drawRect(
                        color = Color.Cyan.copy(alpha = 0.3f),
                        topLeft = androidx.compose.ui.geometry.Offset(w * 0.1f, h * 0.1f),
                        size = androidx.compose.ui.geometry.Size(w * 0.8f, h * 0.8f),
                        style = androidx.compose.ui.graphics.drawscope.Stroke(width = 1.5f)
                    )

                    // 90% Safe Action margin
                    val safeColor = Color.White.copy(alpha = 0.35f)
                    drawRect(
                        color = safeColor,
                        topLeft = androidx.compose.ui.geometry.Offset(w * 0.05f, h * 0.05f),
                        size = androidx.compose.ui.geometry.Size(w * 0.9f, h * 0.9f),
                        style = androidx.compose.ui.graphics.drawscope.Stroke(width = 2f)
                    )

                    // Live Horizon Level bar
                    val levelOk = kotlin.math.abs(horizonDeg) <= 1.5f
                    val levelColor = if (levelOk) Color.Green else Color(0xFFFF9800)
                    val cx = w / 2f
                    val cy = h / 2f
                    val rad = Math.toRadians((-horizonDeg).toDouble())
                    val dx = (60f * kotlin.math.cos(rad)).toFloat()
                    val dy = (60f * kotlin.math.sin(rad)).toFloat()
                    drawLine(
                        color = levelColor,
                        start = androidx.compose.ui.geometry.Offset(cx - dx, cy - dy),
                        end = androidx.compose.ui.geometry.Offset(cx + dx, cy + dy),
                        strokeWidth = 5f
                    )
                }
            }
        }

        if (isOledLock) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color.Black)
                    .padding(16.dp),
                contentAlignment = Alignment.Center
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        text = "OLED TALLY · КАМ $slot · $tallyState",
                        color = borderColor,
                        style = MaterialTheme.typography.headlineSmall
                    )
                    Text(
                        text = "Удерживайте экран для выхода из Lock-Mode",
                        color = Color.Gray,
                        style = MaterialTheme.typography.bodySmall
                    )
                }
            }
        } else if (hudHidden && appMode != "console") {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(12.dp)
            ) {
                Button(
                    onClick = { hudHidden = false },
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = Color.Black.copy(alpha = 0.65f)),
                    modifier = Modifier.align(Alignment.TopEnd)
                ) {
                    Text("👁", fontSize = 14.sp)
                }
                if (pipelineRunning) {
                    Text(
                        text = "● REC ${formatRecTime(recElapsedSec)}",
                        color = Color.Red,
                        fontWeight = FontWeight.Bold,
                        fontSize = 12.sp,
                        modifier = Modifier
                            .align(Alignment.TopStart)
                            .background(Color.Black.copy(alpha = 0.65f), RoundedCornerShape(10.dp))
                            .padding(horizontal = 8.dp, vertical = 4.dp)
                    )
                }
            }
        } else {
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .background(if (appMode == "console") Color(0xFF0B0E14) else Color.Black.copy(alpha = 0.35f))
                    .padding(horizontal = 10.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.SpaceBetween
            ) {
                // Top Glass Status Bar
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(Color.Black.copy(alpha = 0.72f), RoundedCornerShape(14.dp))
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(
                            text = tallyState,
                            color = Color.White,
                            fontWeight = FontWeight.Bold,
                            fontSize = 11.sp,
                            modifier = Modifier
                                .background(
                                    when (tallyState) {
                                        "PGM" -> Color.Red
                                        "PVW" -> Color(0xFF16A34A)
                                        else -> Color(0xFF475569)
                                    },
                                    RoundedCornerShape(8.dp)
                                )
                                .padding(horizontal = 7.dp, vertical = 2.dp)
                        )
                        if (pipelineRunning) {
                            Text(
                                text = "● REC ${formatRecTime(recElapsedSec)}",
                                color = Color(0xFFEF4444),
                                fontWeight = FontWeight.Bold,
                                fontSize = 11.sp
                            )
                        } else {
                            Text(
                                text = "КАМ $slot",
                                color = Color.LightGray,
                                fontSize = 11.sp
                            )
                        }
                        Text(
                            text = if (wsConnected) "● $host" else "○ Офлайн",
                            color = if (wsConnected) Color(0xFF4ADE80) else Color(0xFFFBBF24),
                            fontSize = 11.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        Text(
                            text = if (thermalWarn) "🔥${deviceTempC.toInt()}°C" else "${deviceTempC.toInt()}°C",
                            color = when {
                                thermalWarn || deviceTempC >= 44.0 -> Color.Red
                                deviceTempC >= 40.0 -> Color.Yellow
                                else -> Color.White.copy(alpha = 0.9f)
                            },
                            fontSize = 10.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                            modifier = Modifier.clickable { showPerfGraph = !showPerfGraph }
                        )
                        Text(
                            text = "CPU $appCpuPct%",
                            color = when {
                                appCpuPct >= 85 -> Color.Red
                                appCpuPct >= 65 -> Color.Yellow
                                else -> Color.White.copy(alpha = 0.85f)
                            },
                            fontSize = 10.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                            modifier = Modifier.clickable { showPerfGraph = !showPerfGraph }
                        )
                        // Live Microphone VU-bar with Peak Hold marker
                        Box(
                            modifier = Modifier
                                .width(36.dp)
                                .height(6.dp)
                                .background(Color.White.copy(alpha = 0.2f), RoundedCornerShape(3.dp))
                        ) {
                            val frac = (audioLevelPct / 100f).coerceIn(0f, 1f)
                            val vuColor = when {
                                audioLevelPct > 85f -> Color.Red
                                audioLevelPct > 60f -> Color.Yellow
                                else -> Color(0xFF22C55E)
                            }
                            Box(
                                modifier = Modifier
                                    .width((36f * frac).dp)
                                    .height(6.dp)
                                    .background(vuColor, RoundedCornerShape(3.dp))
                            )
                            val peakFrac = (audioPeakPct / 100f).coerceIn(0f, 1f)
                            Box(
                                modifier = Modifier
                                    .padding(start = (34f * peakFrac).dp)
                                    .width(2.dp)
                                    .height(6.dp)
                                    .background(if (audioPeakPct >= 90f) Color.Red else Color.White)
                            )
                        }
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                        if (liveKitClient.isConnected) {
                            Text(
                                text = if (liveKitMicOn) "ON AIR" else "MUTE",
                                fontSize = 8.5.sp,
                                fontWeight = FontWeight.Black,
                                color = Color.Black,
                                modifier = Modifier
                                    .background(
                                        if (liveKitMicOn) Color(0xFF22C55E) else Color(0xFFFB923C),
                                        RoundedCornerShape(6.dp)
                                    )
                                    .clickable {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        val next = !liveKitMicOn
                                        liveKitMicOn = next
                                        scope.launch {
                                            intercomToast = liveKitClient.setMicEnabled(next)
                                        }
                                    }
                                    .padding(horizontal = 5.dp, vertical = 2.dp)
                            )
                        }
                        Text(
                            text = "🎙",
                            fontSize = 14.sp,
                            modifier = Modifier
                                .clickable {
                                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                    scope.launch {
                                        intercomToast = if (liveKitClient.isConnected) {
                                            liveKitClient.disconnect()
                                        } else {
                                            intercomToast = "Подключение к LiveKit…"
                                            liveKitClient.connect(
                                                host = host,
                                                port = port,
                                                useTls = useTls,
                                                authToken = token,
                                                identity = "cam$slot",
                                                roomName = "mixcam"
                                            )
                                        }
                                    }
                                }
                                .padding(horizontal = 3.dp, vertical = 2.dp)
                        )
                        Text(
                            text = "ZEB",
                            fontSize = 9.sp,
                            fontWeight = FontWeight.Black,
                            color = if (showZebraAssist) Color.Black else Color.LightGray,
                            modifier = Modifier
                                .background(
                                    if (showZebraAssist) Color(0xFF22D3EE) else Color.Transparent,
                                    RoundedCornerShape(4.dp)
                                )
                                .clickable { showZebraAssist = !showZebraAssist }
                                .padding(horizontal = 3.dp, vertical = 2.dp)
                        )
                        Text(
                            text = "💬",
                            fontSize = 13.sp,
                            modifier = Modifier
                                .background(
                                    if (showChatOverlay) Color(0xFF15803D) else Color.Transparent,
                                    RoundedCornerShape(4.dp)
                                )
                                .clickable { showChatOverlay = !showChatOverlay }
                                .padding(horizontal = 3.dp, vertical = 2.dp)
                        )
                        Text(
                            text = "↺",
                            fontSize = 15.sp,
                            fontWeight = FontWeight.Black,
                            color = Color(0xFFC084FC),
                            modifier = Modifier
                                .clickable { showInstantReplayDialog = true }
                                .padding(horizontal = 4.dp, vertical = 2.dp)
                        )
                        Text(
                            text = "📁",
                            fontSize = 14.sp,
                            modifier = Modifier
                                .clickable { showRecordingsDialog = true }
                                .padding(horizontal = 4.dp, vertical = 2.dp)
                        )
                        Text(
                            text = "⚙",
                            fontSize = 14.sp,
                            modifier = Modifier
                                .clickable { showSettingsFields = !showSettingsFields }
                                .padding(horizontal = 4.dp, vertical = 2.dp)
                        )
                        if (appMode != "console") {
                            Text(
                                text = "👁",
                                fontSize = 14.sp,
                                modifier = Modifier
                                    .clickable { hudHidden = true }
                                    .padding(horizontal = 4.dp, vertical = 2.dp)
                            )
                        }
                    }
                }

                // Optional middle section: Director Cue + Settings Form + Status Toast
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f)
                        .verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    if (showChatOverlay && chatMessages.isNotEmpty()) {
                        Column(
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .background(Color.Black.copy(alpha = 0.65f), RoundedCornerShape(8.dp))
                                .padding(horizontal = 8.dp, vertical = 4.dp)
                        ) {
                            chatMessages.forEach { msg ->
                                Text(msg, color = Color.White, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }

                    if (!intercomToast.isNullOrBlank()) {
                        Text(
                            text = intercomToast ?: "",
                            color = Color(0xFF4ADE80),
                            fontSize = 11.sp,
                            modifier = Modifier
                                .background(Color.Black.copy(alpha = 0.78f), RoundedCornerShape(8.dp))
                                .clickable { intercomToast = null }
                                .padding(horizontal = 10.dp, vertical = 4.dp)
                        )
                    }

                    if (showAiFraming) {
                        Text(
                            text = String.format(Locale.US, "AI PTZ · %.1f× · %s (v=%.2f)", aiFrameState.targetZoom, aiFrameState.modeLabel, aiFrameState.ballSpeed),
                            color = Color.Black,
                            fontSize = 9.sp,
                            fontWeight = FontWeight.Bold,
                            modifier = Modifier
                                .background(Color(0xE622C55E), RoundedCornerShape(6.dp))
                                .padding(horizontal = 8.dp, vertical = 2.dp)
                        )
                    }

                    if (showZebraAssist) {
                        Text(
                            text = "ZEBRA / FOCUS ASSIST ON · ZOOM ${String.format(Locale.US, "%.0f×", selectedZoom)}",
                            color = Color(0xFFFACC15),
                            fontSize = 9.sp,
                            fontWeight = FontWeight.Bold,
                            modifier = Modifier
                                .background(Color(0x880891B2), RoundedCornerShape(6.dp))
                                .padding(horizontal = 8.dp, vertical = 2.dp)
                        )
                    }

                    if (!activeCueText.isNullOrBlank()) {
                        Text(
                            text = "РЕЖИССЁР: $activeCueText",
                            color = Color(0xFFFACC15),
                            style = MaterialTheme.typography.titleMedium,
                            modifier = Modifier
                                .background(Color.Black.copy(alpha = 0.75f), RoundedCornerShape(10.dp))
                                .padding(horizontal = 12.dp, vertical = 6.dp)
                        )
                    }

                    if (!lastSavedText.isNullOrBlank()) {
                        Text(
                            text = lastSavedText ?: "",
                            color = Color(0xFF4ADE80),
                            fontSize = 12.sp,
                            modifier = Modifier
                                .background(Color.Black.copy(alpha = 0.75f), RoundedCornerShape(8.dp))
                                .padding(horizontal = 10.dp, vertical = 4.dp)
                        )
                    }

                    if (showSettingsFields || appMode == "console" && !wsConnected) {
                        Column(
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .background(Color(0xE6111827), RoundedCornerShape(12.dp))
                                .padding(10.dp)
                        ) {
                            Text(
                                text = statusText,
                                color = Color.LightGray,
                                fontSize = 11.sp
                            )
                            val pkgInfo = remember {
                                runCatching { context.packageManager.getPackageInfo(context.packageName, 0) }.getOrNull()
                            }
                            Text(
                                text = "Установлена: v${pkgInfo?.versionName ?: "1.5.0"} (build ${pkgInfo?.longVersionCode ?: 1L})",
                                color = Color(0xFF94A3B8),
                                fontSize = 10.sp
                            )
                            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                OutlinedTextField(
                                    value = host,
                                    onValueChange = onHostChange,
                                    label = { Text("IP ПК") },
                                    singleLine = true,
                                    modifier = Modifier.weight(1f)
                                )
                                OutlinedTextField(
                                    value = port,
                                    onValueChange = onPortChange,
                                    label = { Text("Порт") },
                                    singleLine = true,
                                    modifier = Modifier.weight(0.48f)
                                )
                                OutlinedTextField(
                                    value = slot,
                                    onValueChange = onSlotChange,
                                    label = { Text("Слот") },
                                    singleLine = true,
                                    modifier = Modifier.weight(0.36f)
                                )
                            }
                            OutlinedTextField(
                                value = token,
                                onValueChange = { raw ->
                                    val trimmed = raw.trim()
                                    if (trimmed.startsWith("mixcam://") || trimmed.startsWith("http://") || trimmed.startsWith("https://")) {
                                        runCatching {
                                            val uri = android.net.Uri.parse(trimmed)
                                            uri.getQueryParameter("host")?.takeIf { it.isNotBlank() }?.let(onHostChange)
                                            uri.getQueryParameter("port")?.takeIf { it.isNotBlank() }?.let(onPortChange)
                                            uri.getQueryParameter("slot")?.takeIf { it.isNotBlank() }?.let(onSlotChange)
                                            val tok = uri.getQueryParameter("token") ?: trimmed
                                            onTokenChange(tok)
                                        }.onFailure { onTokenChange(raw) }
                                    } else if (trimmed.startsWith("{")) {
                                        runCatching {
                                            val obj = org.json.JSONObject(trimmed)
                                            obj.optString("host").takeIf { it.isNotBlank() }?.let(onHostChange)
                                            if (obj.has("port")) onPortChange(obj.getInt("port").toString())
                                            if (obj.has("slot")) onSlotChange(obj.getInt("slot").toString())
                                            obj.optString("token").takeIf { it.isNotBlank() }?.let(onTokenChange)
                                        }.onFailure { onTokenChange(raw) }
                                    } else {
                                        onTokenChange(raw)
                                    }
                                },
                                label = { Text("Токен / QR-ссылка") },
                                singleLine = true,
                                modifier = Modifier.fillMaxWidth()
                            )
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                Text("WSS", color = Color.LightGray, fontSize = 12.sp)
                                Switch(checked = useTls, onCheckedChange = onTlsChange)
                                Text("HEVC", color = Color.LightGray, fontSize = 12.sp)
                                Switch(checked = useHevcTier1, onCheckedChange = onHevcChange)
                                Button(
                                    onClick = { showQrScannerDialog = true },
                                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                                    modifier = Modifier.height(30.dp)
                                ) {
                                    Text("📷 QR", fontSize = 11.sp)
                                }
                                Spacer(modifier = Modifier.weight(1f))
                                TextButton(onClick = { showSettingsFields = false }) {
                                    Text("Скрыть")
                                }
                            }
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        onQuickCommand(
                                            "score.update",
                                            org.json.JSONObject()
                                                .put("home_score", 0)
                                                .put("away_score", 0)
                                                .put("home_fouls", 0)
                                                .put("clock_running", false)
                                                .put("shot_clock_sec", 24)
                                        )
                                        if (!pipelineRunning) onTogglePipeline()
                                        if (!isOrientationLocked) onToggleOrientationLock()
                                        lastSavedText = "Чистый старт: ${activePlugin.name} · 0:0 · REC · 🔒"
                                        showSettingsFields = false
                                    },
                                    contentPadding = PaddingValues(horizontal = 10.dp, vertical = 2.dp),
                                    modifier = Modifier.weight(1f).height(30.dp),
                                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF16A34A))
                                ) {
                                    Text("Чистый старт (0:0 + REC + 🔒)", fontSize = 10.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                                }
                                Text("Упрощ.", color = Color.LightGray, fontSize = 10.sp)
                                Switch(
                                    checked = simpleOperatorMode,
                                    onCheckedChange = {
                                        simpleOperatorMode = it
                                        prefs.edit().putBoolean("simple_operator_mode", it).apply()
                                    }
                                )
                            }
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .horizontalScroll(rememberScrollState())
                            ) {
                                ALL_PLUGIN_PROFILES.forEach { p ->
                                    val selected = p.id == activePluginId
                                    Button(
                                        onClick = {
                                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                            activePluginId = p.id
                                            prefs.edit().putString("active_plugin_id", p.id).apply()
                                            lastSavedText = "Плагин: ${p.name} (${p.heroLabel})"
                                        },
                                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                                        modifier = Modifier.height(26.dp),
                                        colors = ButtonDefaults.buttonColors(
                                            containerColor = if (selected) Color(0xFF9333EA) else Color(0xFF1F2937)
                                        )
                                    ) {
                                        Text(p.name, color = Color.White, fontSize = 9.5.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                                    }
                                }
                            }
                        }
                    }
                }

                // Bottom Area: 3-Mode Bar + Native Mini-Console + Compact Camera Dock
                Column(
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    if (showMiniConsole || appMode == "console") {
                        Column(
                            verticalArrangement = Arrangement.spacedBy(5.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .background(Color(0xD90F172A), RoundedCornerShape(14.dp))
                                .padding(8.dp)
                        ) {
                            // Honest WS Status Pill + Host toggle + 3-mode switch
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween,
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text(
                                    text = if (hostRunning) "ХОСТ · $hostIp:8080" else if (wsConnected) "Онлайн · $host" else "Автономно",
                                    color = if (hostRunning) Color(0xFF22D3EE) else if (wsConnected) Color(0xFF4ADE80) else Color(0xFFFBBF24),
                                    fontSize = 10.sp,
                                    fontWeight = FontWeight.Bold,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f)
                                )
                                Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                                    if (hostRunning) {
                                        Text(
                                            text = "1080p$mixerFps ⇄",
                                            color = Color.Black,
                                            fontSize = 9.sp,
                                            fontWeight = FontWeight.Black,
                                            modifier = Modifier
                                                .background(
                                                    if (mixerFps == 60) Color(0xFF22C55E) else Color(0xFFFACC15),
                                                    RoundedCornerShape(6.dp)
                                                )
                                                .clickable {
                                                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                                    onToggleMixerFps()
                                                }
                                                .padding(horizontal = 5.dp, vertical = 3.dp)
                                        )
                                    }
                                    Button(
                                        onClick = {
                                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                            onToggleHost()
                                        },
                                        contentPadding = PaddingValues(horizontal = 6.dp, vertical = 2.dp),
                                        modifier = Modifier.height(26.dp),
                                        colors = ButtonDefaults.buttonColors(
                                            containerColor = if (hostRunning) Color(0xFFDC2626) else Color(0xFF1F2937)
                                        )
                                    ) {
                                        Text(if (hostRunning) "Хост✓" else "Хост", fontSize = 10.sp, maxLines = 1)
                                    }
                                    listOf(
                                        "camera" to "Кам",
                                        "hybrid" to "К+П",
                                        "console" to "Пульт"
                                    ).forEach { (modeKey, label) ->
                                        val active = appMode == modeKey
                                        Button(
                                            onClick = {
                                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                                onAppModeChange(modeKey)
                                            },
                                            contentPadding = PaddingValues(horizontal = 6.dp, vertical = 2.dp),
                                            modifier = Modifier.height(26.dp),
                                            colors = ButtonDefaults.buttonColors(
                                                containerColor = if (active) Color(0xFF2563EB) else Color(0xFF334155)
                                            )
                                        ) {
                                            Text(label, fontSize = 10.sp, maxLines = 1)
                                        }
                                    }
                                }
                            }

                            // Row 1: Live Preview Thumbnail Cards K1..K4 + CUT/MIX
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(5.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                (1..4).forEach { camSlot ->
                                    val isPgm = camSlot == pgmSlot
                                    val isPvw = camSlot == pvwSlot && !isPgm
                                    val bmp = previewBitmaps[camSlot]
                                    val ts = previewTimestamps[camSlot] ?: 0L
                                    val isOnline = (System.currentTimeMillis() - ts) < 6000L
                                    val frameBorder = when {
                                        isPgm -> Color.Red
                                        isPvw -> Color(0xFF22C55E)
                                        else -> Color.White.copy(alpha = 0.25f)
                                    }
                                    Box(
                                        modifier = Modifier
                                            .weight(1f)
                                            .aspectRatio(16f / 9f)
                                            .background(Color.Black.copy(alpha = 0.8f), RoundedCornerShape(7.dp))
                                            .border(if (isPgm) 2.dp else 1.dp, frameBorder, RoundedCornerShape(7.dp))
                                            .clickable {
                                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                                val dur = if (miniTransition == "MIX") 500 else 0
                                                onQuickCommand(
                                                    "scene.switch",
                                                    org.json.JSONObject()
                                                        .put("scene_id", "cam${camSlot}_main")
                                                        .put("transition", miniTransition)
                                                        .put("dur_ms", dur)
                                                )
                                            }
                                    ) {
                                        if (bmp != null) {
                                            Image(
                                                bitmap = bmp,
                                                contentDescription = "Превью КАМ $camSlot",
                                                contentScale = ContentScale.Crop,
                                                modifier = Modifier.fillMaxSize()
                                            )
                                        }
                                        Row(
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.SpaceBetween,
                                            modifier = Modifier
                                                .fillMaxWidth()
                                                .background(Color.Black.copy(alpha = 0.55f))
                                                .padding(horizontal = 4.dp, vertical = 1.dp)
                                                .align(Alignment.TopStart)
                                        ) {
                                            Text(
                                                text = (if (isOnline) "● " else "○ ") + "К$camSlot",
                                                color = if (isOnline) Color(0xFF4ADE80) else Color.LightGray,
                                                fontSize = 9.sp,
                                                fontWeight = FontWeight.Bold,
                                                maxLines = 1
                                            )
                                            if (isPgm) {
                                                Text(
                                                    text = "PGM",
                                                    color = Color.White,
                                                    fontSize = 7.sp,
                                                    fontWeight = FontWeight.Black,
                                                    modifier = Modifier
                                                        .background(Color.Red, RoundedCornerShape(4.dp))
                                                        .padding(horizontal = 3.dp)
                                                )
                                            } else if (isPvw) {
                                                Text(
                                                    text = "PVW",
                                                    color = Color.Black,
                                                    fontSize = 7.sp,
                                                    fontWeight = FontWeight.Black,
                                                    modifier = Modifier
                                                        .background(Color(0xFF22C55E), RoundedCornerShape(4.dp))
                                                        .padding(horizontal = 3.dp)
                                                )
                                            }
                                        }
                                    }
                                }
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        miniTransition = if (miniTransition == "CUT") "MIX" else "CUT"
                                    },
                                    contentPadding = PaddingValues(horizontal = 4.dp, vertical = 4.dp),
                                    modifier = Modifier.width(48.dp).height(40.dp),
                                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF2563EB))
                                ) {
                                    Text(miniTransition, fontSize = 10.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                                }
                            }

                            // Row 2: Score Home +1/-1 & Away +1/-1
                            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), modifier = Modifier.fillMaxWidth()) {
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        onQuickCommand("score.update", org.json.JSONObject().put("home_score", (homeScore - 1).coerceAtLeast(0)))
                                    },
                                    contentPadding = PaddingValues(horizontal = 2.dp, vertical = 4.dp),
                                    modifier = Modifier.weight(0.65f).height(36.dp),
                                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF14532D))
                                ) {
                                    Text("Д-1", fontSize = 11.sp, maxLines = 1)
                                }
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        onQuickCommand("score.update", org.json.JSONObject().put("home_score", homeScore + 1))
                                    },
                                    contentPadding = PaddingValues(horizontal = 4.dp, vertical = 4.dp),
                                    modifier = Modifier.weight(1.1f).height(36.dp),
                                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF16A34A))
                                ) {
                                    Text("ДОМ+1($homeScore)", fontSize = 10.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                                }
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        val sNum = (slot.toIntOrNull() ?: 3).coerceIn(1, 9)
                                        if (activePlugin.addsScore) {
                                            onQuickCommand("score.update", org.json.JSONObject().put("home_score", homeScore + 1))
                                        }
                                        onQuickCommand(
                                            "replay.trigger",
                                            org.json.JSONObject()
                                                .put("slot", sNum)
                                                .put("window_sec", activePlugin.windowSec)
                                                .put("aspect", "16:9")
                                                .put("tag", activePlugin.tag)
                                        )
                                        lastSavedText = "${activePlugin.name}: ${activePlugin.heroLabel}"
                                        goalFlash = true
                                    },
                                    contentPadding = PaddingValues(horizontal = 3.dp, vertical = 4.dp),
                                    modifier = Modifier.weight(1.0f).height(36.dp),
                                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF7C3AED))
                                ) {
                                    Text(activePlugin.heroLabel, fontSize = 9.5.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                                }
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        onQuickCommand("score.update", org.json.JSONObject().put("away_score", (awayScore - 1).coerceAtLeast(0)))
                                    },
                                    contentPadding = PaddingValues(horizontal = 2.dp, vertical = 4.dp),
                                    modifier = Modifier.weight(0.65f).height(36.dp),
                                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF1F2937))
                                ) {
                                    Text("Г-1", fontSize = 11.sp, maxLines = 1)
                                }
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        onQuickCommand("score.update", org.json.JSONObject().put("away_score", awayScore + 1))
                                    },
                                    contentPadding = PaddingValues(horizontal = 4.dp, vertical = 4.dp),
                                    modifier = Modifier.weight(1.35f).height(36.dp),
                                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF15803D))
                                ) {
                                    Text("ГОС+1 ($awayScore)", fontSize = 11.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                                }
                            }

                            // Row 3: Clock ▶/⏸, Foul +1, Replay 5s / 12s / 20s
                            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), modifier = Modifier.fillMaxWidth()) {
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        onQuickCommand(
                                            "score.update",
                                            org.json.JSONObject()
                                                .put("clock_running", !clockRunning)
                                                .put("period", period)
                                        )
                                    },
                                    contentPadding = PaddingValues(horizontal = 4.dp, vertical = 4.dp),
                                    modifier = Modifier.weight(1.1f).height(36.dp),
                                    colors = ButtonDefaults.buttonColors(
                                        containerColor = if (clockRunning) Color(0xFFEA580C) else Color(0xFF0F766E)
                                    )
                                ) {
                                    Text(if (clockRunning) "⏸ П$period" else "▶ П$period", fontSize = 11.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                                }
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        onQuickCommand("score.update", org.json.JSONObject().put("home_fouls", homeFouls + 1))
                                    },
                                    contentPadding = PaddingValues(horizontal = 4.dp, vertical = 4.dp),
                                    modifier = Modifier.weight(1f).height(36.dp),
                                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFD97706))
                                ) {
                                    Text("ФОЛ:$homeFouls", fontSize = 11.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                                }
                                listOf(5, 12, 20).forEach { sec ->
                                    Button(
                                        onClick = {
                                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                            val sNum = (slot.toIntOrNull() ?: 3).coerceIn(1, 9)
                                            onQuickCommand(
                                                "replay.trigger",
                                                org.json.JSONObject()
                                                    .put("slot", sNum)
                                                    .put("window_sec", sec)
                                                    .put("aspect", "16:9")
                                                    .put("tag", "HIGHLIGHT")
                                            )
                                        },
                                        contentPadding = PaddingValues(horizontal = 3.dp, vertical = 4.dp),
                                        modifier = Modifier.weight(0.95f).height(36.dp),
                                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF7C3AED))
                                    ) {
                                        Text("↺${sec}с", fontSize = 11.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                                    }
                                }
                            }

                            // Dynamic Plugin Row 4: Basketball (+2/+3 & 24s), Serve indicator, or Board-Games live list
                            if (activePluginId == "basketball") {
                                Row(horizontalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.fillMaxWidth()) {
                                    Button(
                                        onClick = { onQuickCommand("score.update", org.json.JSONObject().put("home_score", homeScore + 2)) },
                                        contentPadding = PaddingValues(2.dp),
                                        modifier = Modifier.weight(0.8f).height(30.dp),
                                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFEA580C))
                                    ) { Text("Д+2", fontSize = 10.sp, fontWeight = FontWeight.Bold, maxLines = 1) }
                                    Button(
                                        onClick = { onQuickCommand("score.update", org.json.JSONObject().put("home_score", homeScore + 3)) },
                                        contentPadding = PaddingValues(2.dp),
                                        modifier = Modifier.weight(0.8f).height(30.dp),
                                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFC2410C))
                                    ) { Text("Д+3", fontSize = 10.sp, fontWeight = FontWeight.Bold, maxLines = 1) }
                                    Button(
                                        onClick = {
                                            val nextRun = !shotClockRunning
                                            shotClockRunning = nextRun
                                            onQuickCommand("score.update", org.json.JSONObject().put("shot_clock_sec", shotClockSec).put("shot_clock_running", nextRun))
                                        },
                                        contentPadding = PaddingValues(2.dp),
                                        modifier = Modifier.weight(1.1f).height(30.dp),
                                        colors = ButtonDefaults.buttonColors(containerColor = if (shotClockSec <= 5) Color.Red else Color(0xFFFACC15))
                                    ) {
                                        Text(
                                            if (shotClockRunning) "⏸ ${shotClockSec}с" else "▶ ${shotClockSec}с",
                                            color = if (shotClockSec <= 5) Color.White else Color.Black,
                                            fontSize = 10.sp,
                                            fontWeight = FontWeight.Black,
                                            maxLines = 1
                                        )
                                    }
                                    Button(
                                        onClick = {
                                            shotClockSec = 24
                                            onQuickCommand("score.update", org.json.JSONObject().put("shot_clock_sec", 24).put("shot_clock_running", shotClockRunning))
                                        },
                                        contentPadding = PaddingValues(2.dp),
                                        modifier = Modifier.weight(0.75f).height(30.dp),
                                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF334155))
                                    ) { Text("↺24", fontSize = 9.5.sp, maxLines = 1) }
                                    Button(
                                        onClick = {
                                            shotClockSec = 14
                                            onQuickCommand("score.update", org.json.JSONObject().put("shot_clock_sec", 14).put("shot_clock_running", shotClockRunning))
                                        },
                                        contentPadding = PaddingValues(2.dp),
                                        modifier = Modifier.weight(0.75f).height(30.dp),
                                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF334155))
                                    ) { Text("↺14", fontSize = 9.5.sp, maxLines = 1) }
                                    Button(
                                        onClick = { onQuickCommand("score.update", org.json.JSONObject().put("away_score", awayScore + 2)) },
                                        contentPadding = PaddingValues(2.dp),
                                        modifier = Modifier.weight(0.8f).height(30.dp),
                                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF15803D))
                                    ) { Text("Г+2", fontSize = 10.sp, fontWeight = FontWeight.Bold, maxLines = 1) }
                                    Button(
                                        onClick = { onQuickCommand("score.update", org.json.JSONObject().put("away_score", awayScore + 3)) },
                                        contentPadding = PaddingValues(2.dp),
                                        modifier = Modifier.weight(0.8f).height(30.dp),
                                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF166534))
                                    ) { Text("Г+3", fontSize = 10.sp, fontWeight = FontWeight.Bold, maxLines = 1) }
                                }
                            } else if (activePluginId in setOf("volleyball", "table_tennis", "tennis")) {
                                Button(
                                    onClick = {
                                        val next = !serveIsHome
                                        serveIsHome = next
                                        onQuickCommand("score.update", org.json.JSONObject().put("serve", if (next) "home" else "away"))
                                    },
                                    contentPadding = PaddingValues(horizontal = 10.dp, vertical = 2.dp),
                                    modifier = Modifier.fillMaxWidth().height(28.dp),
                                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xB3000000))
                                ) {
                                    Text(
                                        if (serveIsHome) "● ПОДАЧА: ДОМ" else "ПОДАЧА: ГОСТЬ ●",
                                        color = Color(0xFFFACC15),
                                        fontSize = 10.sp,
                                        fontWeight = FontWeight.Black,
                                        maxLines = 1
                                    )
                                }
                            } else if (activePluginId in setOf("chess", "checkers", "go")) {
                                Row(
                                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .horizontalScroll(rememberScrollState())
                                ) {
                                    if (boardSummaries.isEmpty()) {
                                        Text(
                                            "Нет активных досок (/api/plugins/board/state?game=$activePluginId)",
                                            color = Color.White.copy(alpha = 0.7f),
                                            fontSize = 9.5.sp,
                                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 4.dp)
                                        )
                                    } else {
                                        boardSummaries.forEach { (id, evalCp, autoPgm) ->
                                            Text(
                                                text = "${if (autoPgm) "🔥 " else ""}$id · ${evalCp}cp",
                                                color = Color.White,
                                                fontSize = 9.5.sp,
                                                fontWeight = FontWeight.Bold,
                                                modifier = Modifier
                                                    .background(
                                                        if (autoPgm) Color(0xE69333EA) else Color(0x99000000),
                                                        RoundedCornerShape(8.dp)
                                                    )
                                                    .clickable {
                                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                                        val digits = id.filter { it.isDigit() }
                                                        val camSlot = digits.toIntOrNull() ?: (slot.toIntOrNull() ?: 1)
                                                        onQuickCommand(
                                                            "scene.switch",
                                                            org.json.JSONObject()
                                                                .put("scene_id", "cam${camSlot}_main")
                                                                .put("transition", miniTransition)
                                                                .put("dur_ms", 0)
                                                        )
                                                        lastSavedText = "В эфир: $id"
                                                    }
                                                    .padding(horizontal = 8.dp, vertical = 4.dp)
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Compact Zoom + Flip Pill Row (1x / 2x / 3x + Flip)
                    if (appMode != "console") {
                        Row(
                            horizontalArrangement = Arrangement.Center,
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            listOf(1f, 2f, 3f).forEach { z ->
                                val active = kotlin.math.abs(selectedZoom - z) < 0.25f
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        selectedZoom = z
                                        onLocalZoom(z)
                                    },
                                    contentPadding = PaddingValues(horizontal = 10.dp, vertical = 2.dp),
                                    modifier = Modifier.padding(horizontal = 3.dp).height(26.dp),
                                    colors = ButtonDefaults.buttonColors(
                                        containerColor = if (active) Color(0xFFFACC15) else Color(0x99000000)
                                    )
                                ) {
                                    Text(
                                        text = String.format(Locale.US, "%.0f×", z),
                                        color = if (active) Color.Black else Color.White,
                                        fontSize = 10.sp,
                                        fontWeight = FontWeight.Bold,
                                        maxLines = 1
                                    )
                                }
                            }
                            Button(
                                onClick = {
                                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                    onToggleCameraFacing()
                                },
                                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                                modifier = Modifier.padding(horizontal = 3.dp).height(26.dp),
                                colors = ButtonDefaults.buttonColors(containerColor = Color(0x99000000))
                            ) {
                                Text("🔄", fontSize = 11.sp, maxLines = 1)
                            }
                            Button(
                                onClick = {
                                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                    onToggleAutoFocus()
                                },
                                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                                modifier = Modifier.padding(horizontal = 3.dp).height(26.dp),
                                colors = ButtonDefaults.buttonColors(
                                    containerColor = if (autoFocusEnabled) Color(0xFF15803D) else Color(0xFFFACC15)
                                )
                            ) {
                                Text(
                                    if (autoFocusEnabled) "AF" else "MF",
                                    color = if (autoFocusEnabled) Color.White else Color.Black,
                                    fontSize = 10.sp,
                                    fontWeight = FontWeight.Bold,
                                    maxLines = 1
                                )
                            }
                            Button(
                                onClick = {
                                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                    showAiFraming = !showAiFraming
                                },
                                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                                modifier = Modifier.padding(horizontal = 3.dp).height(26.dp),
                                colors = ButtonDefaults.buttonColors(
                                    containerColor = if (showAiFraming) Color(0xFF22C55E) else Color(0x99000000)
                                )
                            ) {
                                Text(
                                    "AI",
                                    color = if (showAiFraming) Color.Black else Color.White,
                                    fontSize = 10.sp,
                                    fontWeight = FontWeight.Bold,
                                    maxLines = 1
                                )
                            }
                            Button(
                                onClick = {
                                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                    showVirtualCams = !showVirtualCams
                                },
                                contentPadding = PaddingValues(horizontal = 7.dp, vertical = 2.dp),
                                modifier = Modifier.padding(horizontal = 3.dp).height(26.dp),
                                colors = ButtonDefaults.buttonColors(
                                    containerColor = if (showVirtualCams) Color(0xFF9333EA) else Color(0x99000000)
                                )
                            ) {
                                Text("VCAM", color = Color.White, fontSize = 9.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                            }
                            Button(
                                onClick = {
                                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                    showManualWheel = !showManualWheel
                                },
                                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                                modifier = Modifier.padding(horizontal = 3.dp).height(26.dp),
                                colors = ButtonDefaults.buttonColors(
                                    containerColor = if (showManualWheel) Color(0xFFFACC15) else Color(0x99000000)
                                )
                            ) {
                                Text(
                                    "ISO",
                                    color = if (showManualWheel) Color.Black else Color.White,
                                    fontSize = 10.sp,
                                    fontWeight = FontWeight.Bold,
                                    maxLines = 1
                                )
                            }
                        }
                    }

                    // Mevo-style Virtual Cameras strip on Android (Wide / Left / Center / Right)
                    if (showVirtualCams && !simpleOperatorMode && appMode != "console") {
                        Row(
                            horizontalArrangement = Arrangement.Center,
                            modifier = Modifier.fillMaxWidth().padding(bottom = 2.dp)
                        ) {
                            listOf("wide" to "Общий", "left" to "Лево", "center" to "Центр", "right" to "Право").forEach { (id, lbl) ->
                                val active = activeVirtualCam == id
                                Button(
                                    onClick = {
                                        activeVirtualCam = id
                                        lastSavedText = "VCAM: $lbl"
                                    },
                                    contentPadding = PaddingValues(horizontal = 9.dp, vertical = 2.dp),
                                    modifier = Modifier.padding(horizontal = 3.dp).height(24.dp),
                                    colors = ButtonDefaults.buttonColors(
                                        containerColor = if (active) Color(0xFF9333EA) else Color(0x99000000)
                                    )
                                ) {
                                    Text(lbl, color = Color.White, fontSize = 9.5.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                                }
                            }
                        }
                    }

                    // Collapsible Manual Exposure & WB Panel (Blackmagic Camera parity on Android)
                    if (showManualWheel && appMode != "console") {
                        Column(
                            verticalArrangement = Arrangement.spacedBy(5.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = if (isLandscape) 78.dp else 4.dp)
                                .background(Color(0xD90B1020), RoundedCornerShape(12.dp))
                                .border(1.dp, Color.White.copy(alpha = 0.2f), RoundedCornerShape(12.dp))
                                .padding(horizontal = 10.dp, vertical = 7.dp)
                        ) {
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text(
                                    "ISO $manualIso · 1/$manualShutter · ${manualWb}K",
                                    color = Color(0xFFFACC15),
                                    fontSize = 10.sp,
                                    fontWeight = FontWeight.Bold,
                                    modifier = Modifier.weight(1f)
                                )
                                listOf(100, 200, 400, 800, 1600).forEach { iso ->
                                    Button(
                                        onClick = {
                                            manualIso = iso
                                            onManualExposure(iso, manualShutter)
                                        },
                                        contentPadding = PaddingValues(horizontal = 5.dp, vertical = 1.dp),
                                        modifier = Modifier.height(22.dp),
                                        colors = ButtonDefaults.buttonColors(
                                            containerColor = if (manualIso == iso) Color(0xFFFACC15) else Color(0xFF1F2937)
                                        )
                                    ) {
                                        Text("$iso", color = if (manualIso == iso) Color.Black else Color.White, fontSize = 9.sp, maxLines = 1)
                                    }
                                }
                            }
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                listOf(60, 120, 250, 500).forEach { sh ->
                                    Button(
                                        onClick = {
                                            manualShutter = sh
                                            onManualExposure(manualIso, sh)
                                        },
                                        contentPadding = PaddingValues(horizontal = 6.dp, vertical = 1.dp),
                                        modifier = Modifier.height(22.dp),
                                        colors = ButtonDefaults.buttonColors(
                                            containerColor = if (manualShutter == sh) Color(0xFF38BDF8) else Color(0xFF1F2937)
                                        )
                                    ) {
                                        Text("1/$sh", color = if (manualShutter == sh) Color.Black else Color.White, fontSize = 9.sp, maxLines = 1)
                                    }
                                }
                                Spacer(modifier = Modifier.weight(1f))
                                listOf("Зал+" to Triple(200, 120, 4200), "Зал-" to Triple(800, 120, 3800), "Ул." to Triple(100, 250, 5600)).forEach { (lbl, p) ->
                                    Button(
                                        onClick = {
                                            manualIso = p.first; manualShutter = p.second; manualWb = p.third
                                            onManualExposure(p.first, p.second)
                                            onManualWb(p.third)
                                        },
                                        contentPadding = PaddingValues(horizontal = 6.dp, vertical = 1.dp),
                                        modifier = Modifier.height(22.dp),
                                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF334155))
                                    ) {
                                        Text(lbl, color = Color.White, fontSize = 9.sp, maxLines = 1)
                                    }
                                }
                                Button(
                                    onClick = {
                                        onResetAutoExposure()
                                        lastSavedText = "Экспозиция и ББ: АВТО"
                                    },
                                    contentPadding = PaddingValues(horizontal = 6.dp, vertical = 1.dp),
                                    modifier = Modifier.height(22.dp),
                                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF15803D))
                                ) {
                                    Text("AUTO", color = Color.White, fontSize = 9.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                                }
                            }
                        }
                    }

                    // Compact Main Dock: portrait only (in landscape, independent thumb rails take over)
                    if (!isLandscape) Row(
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .fillMaxWidth()
                            .background(Color.Black.copy(alpha = 0.72f), RoundedCornerShape(14.dp))
                            .padding(6.dp)
                    ) {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .weight(1.1f)
                                .height(40.dp)
                                .background(
                                    if (pipelineRunning) Color(0xFFDC2626) else Color(0xFF1F2937),
                                    RoundedCornerShape(20.dp)
                                )
                                .combinedClickable(
                                    onClick = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        if (pipelineRunning) {
                                            lastSavedText = "Удерживайте СТОП для остановки эфира"
                                        } else {
                                            onTogglePipeline()
                                        }
                                    },
                                    onLongClick = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        onTogglePipeline()
                                    }
                                )
                        ) {
                            Text(
                                text = if (pipelineRunning) "СТОП*" else "LIVE",
                                color = Color.White,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1
                            )
                        }
                        Button(
                            onClick = onToggleAeAf,
                            contentPadding = PaddingValues(horizontal = 3.dp, vertical = 4.dp),
                            modifier = Modifier.weight(1f).height(40.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = if (aeAfLocked) Color(0xFFFACC15) else Color(0xFF1F2937)
                            )
                        ) {
                            Text(
                                if (aeAfLocked) "LOCK" else "AE/AF",
                                color = if (aeAfLocked) Color.Black else Color.White,
                                fontSize = 10.sp,
                                maxLines = 1
                            )
                        }
                        Button(
                            onClick = {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                showMiniConsole = !showMiniConsole
                            },
                            contentPadding = PaddingValues(horizontal = 3.dp, vertical = 4.dp),
                            modifier = Modifier.weight(1f).height(40.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = if (showMiniConsole) Color(0xFF15803D) else Color(0xFF1F2937)
                            )
                        ) {
                            Text("Пульт", fontSize = 10.sp, maxLines = 1)
                        }
                        Button(
                            onClick = { showStudioConsole = true },
                            contentPadding = PaddingValues(horizontal = 3.dp, vertical = 4.dp),
                            modifier = Modifier.weight(0.9f).height(40.dp),
                            colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF1F2937))
                        ) {
                            Text("🎛 Web", fontSize = 10.sp, maxLines = 1)
                        }
                        Button(
                            onClick = onToggleWs,
                            contentPadding = PaddingValues(horizontal = 3.dp, vertical = 4.dp),
                            modifier = Modifier.weight(0.85f).height(40.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = if (wsConnected) Color(0xFF15803D) else Color(0xFFFACC15)
                            )
                        ) {
                            Text(
                                if (wsConnected) "WS✓" else "WS",
                                color = if (wsConnected) Color.White else Color.Black,
                                fontSize = 10.sp,
                                maxLines = 1
                            )
                        }
                        Button(
                            onClick = onToggleScopeGrid,
                            contentPadding = PaddingValues(horizontal = 2.dp, vertical = 4.dp),
                            modifier = Modifier.weight(0.75f).height(40.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = if (showScopeGrid) Color(0xFF475569) else Color(0xFF1E293B)
                            )
                        ) {
                            Text("#", fontSize = 12.sp, maxLines = 1)
                        }
                        Button(
                            onClick = {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                onToggleOrientationLock()
                            },
                            contentPadding = PaddingValues(horizontal = 2.dp, vertical = 4.dp),
                            modifier = Modifier.weight(0.7f).height(40.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = if (isOrientationLocked) Color(0xFF475569) else Color(0xFF1E293B)
                            )
                        ) {
                            Text(if (isOrientationLocked) "🔒" else "↻", fontSize = 12.sp, maxLines = 1)
                        }
                        Button(
                            onClick = onToggleOled,
                            contentPadding = PaddingValues(horizontal = 2.dp, vertical = 4.dp),
                            modifier = Modifier.weight(0.75f).height(40.dp),
                            colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF1E293B))
                        ) {
                            Text("☾", fontSize = 12.sp, maxLines = 1)
                        }
                    }
                }
            }
        }

        // Independent full-height landscape thumb rails (zero collision with top telemetry or bottom dock)
        if (!isOledLock && !hudHidden && isLandscape) {
            Row(
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = 6.dp, vertical = 6.dp)
            ) {
                // Left rail: top = LIVE/STOP* + OLED, bottom = AE/AF + AI
                Column(
                    verticalArrangement = Arrangement.SpaceBetween,
                    modifier = Modifier.width(64.dp).fillMaxSize()
                ) {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(38.dp)
                                .background(
                                    if (pipelineRunning) Color(0xFFDC2626) else Color(0xB3000000),
                                    RoundedCornerShape(12.dp)
                                )
                                .combinedClickable(
                                    onClick = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        if (pipelineRunning) lastSavedText = "Удерживайте СТОП* для остановки эфира"
                                        else onTogglePipeline()
                                    },
                                    onLongClick = {
                                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                        onTogglePipeline()
                                    }
                                )
                        ) {
                            Text(
                                text = if (pipelineRunning) "СТОП*" else "LIVE",
                                color = Color.White,
                                fontSize = 10.sp,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1
                            )
                        }
                        Button(
                            onClick = onToggleOled,
                            contentPadding = PaddingValues(2.dp),
                            modifier = Modifier.fillMaxWidth().height(38.dp),
                            shape = RoundedCornerShape(12.dp),
                            colors = ButtonDefaults.buttonColors(containerColor = Color(0xB3000000))
                        ) {
                            Text("OLED", color = Color.White, fontSize = 10.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                        }
                    }
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Button(
                            onClick = onToggleAeAf,
                            contentPadding = PaddingValues(2.dp),
                            modifier = Modifier.fillMaxWidth().height(38.dp),
                            shape = RoundedCornerShape(12.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = if (aeAfLocked) Color(0xFFFACC15) else Color(0xB3000000)
                            )
                        ) {
                            Text(
                                if (aeAfLocked) "LOCK" else "AE/AF",
                                color = if (aeAfLocked) Color.Black else Color.White,
                                fontSize = 9.5.sp,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1
                            )
                        }
                        Button(
                            onClick = {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                showAiFraming = !showAiFraming
                            },
                            contentPadding = PaddingValues(2.dp),
                            modifier = Modifier.fillMaxWidth().height(38.dp),
                            shape = RoundedCornerShape(12.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = if (showAiFraming) Color(0xFF22C55E) else Color(0xB3000000)
                            )
                        ) {
                            Text(
                                "AI",
                                color = if (showAiFraming) Color.Black else Color.White,
                                fontSize = 10.sp,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1
                            )
                        }
                    }
                }

                // Right rail: top = Grid / Web / WS, bottom = Console / REC / GOAL+12s hero
                Column(
                    verticalArrangement = Arrangement.SpaceBetween,
                    modifier = Modifier.width(70.dp).fillMaxSize()
                ) {
                    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Button(
                            onClick = onToggleScopeGrid,
                            contentPadding = PaddingValues(2.dp),
                            modifier = Modifier.fillMaxWidth().height(38.dp),
                            shape = RoundedCornerShape(12.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = if (showScopeGrid) Color(0xFF15803D) else Color(0xB3000000)
                            )
                        ) {
                            Text("Сетка", color = Color.White, fontSize = 9.5.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                        }
                        Button(
                            onClick = { showStudioConsole = true },
                            contentPadding = PaddingValues(2.dp),
                            modifier = Modifier.fillMaxWidth().height(38.dp),
                            shape = RoundedCornerShape(12.dp),
                            colors = ButtonDefaults.buttonColors(containerColor = Color(0xB3000000))
                        ) {
                            Text("Настр.", color = Color.White, fontSize = 9.5.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                        }
                        Button(
                            onClick = onToggleWs,
                            contentPadding = PaddingValues(2.dp),
                            modifier = Modifier.fillMaxWidth().height(38.dp),
                            shape = RoundedCornerShape(12.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = if (wsConnected) Color(0xFF15803D) else Color(0xFFFACC15)
                            )
                        ) {
                            Text(
                                if (wsConnected) "WS OK" else "WS",
                                color = if (wsConnected) Color.White else Color.Black,
                                fontSize = 9.5.sp,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1
                            )
                        }
                    }
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Button(
                            onClick = {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                showMiniConsole = !showMiniConsole
                            },
                            contentPadding = PaddingValues(2.dp),
                            modifier = Modifier.fillMaxWidth().height(38.dp),
                            shape = RoundedCornerShape(12.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = if (showMiniConsole) Color(0xFF15803D) else Color(0xB3000000)
                            )
                        ) {
                            Text("Пульт", color = Color.White, fontSize = 9.5.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                        }
                        Button(
                            onClick = {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                showRecordingsDialog = true
                            },
                            contentPadding = PaddingValues(2.dp),
                            modifier = Modifier.fillMaxWidth().height(38.dp),
                            shape = RoundedCornerShape(12.dp),
                            colors = ButtonDefaults.buttonColors(containerColor = Color(0xB3000000))
                        ) {
                            Text("Записи", color = Color.White, fontSize = 9.5.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                        }
                        Button(
                            onClick = {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                val sNum = (slot.toIntOrNull() ?: 3).coerceIn(1, 9)
                                if (activePlugin.addsScore) {
                                    onQuickCommand("score.update", org.json.JSONObject().put("home_score", homeScore + 1))
                                }
                                onQuickCommand(
                                    "replay.trigger",
                                    org.json.JSONObject()
                                        .put("slot", sNum)
                                        .put("window_sec", activePlugin.windowSec)
                                        .put("aspect", "16:9")
                                        .put("tag", activePlugin.tag)
                                )
                                lastSavedText = "${activePlugin.name}: ${activePlugin.heroLabel}"
                                goalFlash = true
                            },
                            contentPadding = PaddingValues(2.dp),
                            modifier = Modifier.fillMaxWidth().height(50.dp),
                            shape = RoundedCornerShape(14.dp),
                            colors = ButtonDefaults.buttonColors(containerColor = Color(0xE69333EA))
                        ) {
                            Text(activePlugin.heroLabel, color = Color.White, fontSize = 9.5.sp, fontWeight = FontWeight.Black, maxLines = 1)
                        }
                    }
                }
            }
        }

        // Compact Larix-style telemetry sparkline popup (tap °C or CPU % in top bar)
        if (showPerfGraph && !isOledLock && !hudHidden) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .padding(top = 46.dp)
                    .background(Color(0xCC0B1020), RoundedCornerShape(12.dp))
                    .border(1.dp, Color.White.copy(alpha = 0.2f), RoundedCornerShape(12.dp))
                    .padding(horizontal = 12.dp, vertical = 8.dp)
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text("CPU $appCpuPct%", color = Color(0xFF38BDF8), fontSize = 9.sp, fontWeight = FontWeight.Bold)
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(2.dp),
                        verticalAlignment = Alignment.Bottom,
                        modifier = Modifier.height(24.dp)
                    ) {
                        cpuHistory.forEach { v ->
                            val barH = ((v / 100f) * 24f).coerceIn(3f, 24f)
                            Box(
                                modifier = Modifier
                                    .width(5.dp)
                                    .height(barH.dp)
                                    .background(if (v >= 85) Color.Red else Color(0xFF38BDF8), RoundedCornerShape(1.5.dp))
                            )
                        }
                    }
                }
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(
                        if (thermalWarn) "TEMP ${deviceTempC.toInt()}°C !" else "TEMP ${deviceTempC.toInt()}°C",
                        color = if (thermalWarn || deviceTempC >= 43.0) Color.Red else Color(0xFF4ADE80),
                        fontSize = 9.sp,
                        fontWeight = FontWeight.Bold
                    )
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(2.dp),
                        verticalAlignment = Alignment.Bottom,
                        modifier = Modifier.height(24.dp)
                    ) {
                        tempHistory.forEach { t ->
                            val barH = (((t - 25.0) / 25.0).toFloat() * 24f).coerceIn(3f, 24f)
                            Box(
                                modifier = Modifier
                                    .width(5.dp)
                                    .height(barH.dp)
                                    .background(
                                        if (t >= 43.0) Color.Red else if (t >= 39.0) Color.Yellow else Color(0xFF4ADE80),
                                        RoundedCornerShape(1.5.dp)
                                    )
                            )
                        }
                    }
                }
            }
        }

        if (goalFlash) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .border(6.dp, Color(0xF09333EA), RoundedCornerShape(14.dp))
            )
        }

        if (showInstantReplayDialog) {
            InstantReplayDialog(
                initialWindowSec = activePlugin.windowSec,
                onDismiss = { showInstantReplayDialog = false }
            )
        }

        if (showQrScannerDialog) {
            QrScannerDialog(
                onQrScanned = { raw ->
                    showQrScannerDialog = false
                    val trimmed = raw.trim()
                    if (trimmed.startsWith("mixcam://") || trimmed.startsWith("http://") || trimmed.startsWith("https://")) {
                        runCatching {
                            val uri = android.net.Uri.parse(trimmed)
                            uri.getQueryParameter("host")?.takeIf { it.isNotBlank() }?.let(onHostChange)
                            uri.getQueryParameter("port")?.takeIf { it.isNotBlank() }?.let(onPortChange)
                            uri.getQueryParameter("slot")?.takeIf { it.isNotBlank() }?.let(onSlotChange)
                            val tok = uri.getQueryParameter("token") ?: trimmed
                            onTokenChange(tok)
                        }.onFailure { onTokenChange(trimmed) }
                    } else if (trimmed.startsWith("{")) {
                        runCatching {
                            val obj = org.json.JSONObject(trimmed)
                            obj.optString("host").takeIf { it.isNotBlank() }?.let(onHostChange)
                            if (obj.has("port")) onPortChange(obj.getInt("port").toString())
                            if (obj.has("slot")) onSlotChange(obj.getInt("slot").toString())
                            obj.optString("token").takeIf { it.isNotBlank() }?.let(onTokenChange)
                        }.onFailure { onTokenChange(trimmed) }
                    } else {
                        onTokenChange(trimmed)
                    }
                    lastSavedText = "QR применён ✓"
                },
                onDismiss = { showQrScannerDialog = false }
            )
        }

        if (showRecordingsDialog) {
            RecordingsDialog(
                context = context,
                onDismiss = { showRecordingsDialog = false },
                onStatusMessage = { msg -> lastSavedText = msg }
            )
        }

        if (showStudioConsole) {
            val scheme = if (useTls) "https" else "http"
            val encToken = java.net.URLEncoder.encode(token.trim(), "UTF-8")
            val studioUrl = "$scheme://${host.trim()}:${port.trim()}/studio" + if (token.isNotBlank()) "?token=$encToken" else ""
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color.Black)
            ) {
                AndroidView(
                    factory = { ctx ->
                        android.webkit.WebView(ctx).apply {
                            settings.javaScriptEnabled = true
                            settings.domStorageEnabled = true
                            settings.mediaPlaybackRequiresUserGesture = false
                            webViewClient = android.webkit.WebViewClient()
                            loadUrl(studioUrl)
                        }
                    },
                    modifier = Modifier.fillMaxSize()
                )
                Button(
                    onClick = { showStudioConsole = false },
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .padding(8.dp)
                ) {
                    Text("✕ Камера")
                }
            }
        }
    }
}

@Composable
private fun RecordingsDialog(
    context: Context,
    onDismiss: () -> Unit,
    onStatusMessage: (String) -> Unit
) {
    val recRoot = remember { File(context.filesDir, "recordings") }
    var files by remember {
        mutableStateOf(
            recRoot.takeIf { it.exists() }
                ?.walkTopDown()
                ?.filter { it.isFile && it.extension.equals("mp4", ignoreCase = true) }
                ?.sortedByDescending { it.lastModified() }
                ?.toList()
                ?: emptyList()
        )
    }
    var localInfo by remember { mutableStateOf<String?>(null) }
    var playingFile by remember { mutableStateOf<File?>(null) }
    val dateFmt = remember { SimpleDateFormat("dd.MM HH:mm", Locale.getDefault()) }

    fun refreshList() {
        files = recRoot.takeIf { it.exists() }
            ?.walkTopDown()
            ?.filter { it.isFile && it.extension.equals("mp4", ignoreCase = true) }
            ?.sortedByDescending { it.lastModified() }
            ?.toList()
            ?: emptyList()
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("📁 Записи (${files.size})") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    text = "Хранилище: filesDir/recordings",
                    fontSize = 11.sp,
                    color = Color.Gray
                )
                localInfo?.let {
                    Text(it, fontSize = 12.sp, color = Color(0xFF16A34A))
                }
                playingFile?.let { pf ->
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        AndroidView(
                            factory = { ctx ->
                                android.widget.VideoView(ctx).apply {
                                    setVideoPath(pf.absolutePath)
                                    setMediaController(android.widget.MediaController(ctx).also { it.setAnchorView(this) })
                                    start()
                                }
                            },
                            modifier = Modifier.fillMaxWidth().height(160.dp)
                        )
                        TextButton(onClick = { playingFile = null }) {
                            Text("✕ Закрыть плеер", fontSize = 11.sp)
                        }
                    }
                }
                if (files.isEmpty()) {
                    Text("Пока нет записанных файлов .mp4", fontSize = 13.sp)
                } else {
                    LazyColumn(
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier.heightIn(max = 280.dp)
                    ) {
                        items(files, key = { it.absolutePath }) { file ->
                            val sizeMb = file.length() / (1024.0 * 1024.0)
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .background(Color(0x14000000), RoundedCornerShape(8.dp))
                                    .padding(8.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Text(file.name, fontWeight = FontWeight.SemiBold, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(
                                    text = String.format(Locale.US, "%.1f МБ · %s", sizeMb, dateFmt.format(Date(file.lastModified()))),
                                    fontSize = 11.sp,
                                    color = Color.Gray
                                )
                                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    OutlinedButton(
                                        onClick = { playingFile = file },
                                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 4.dp),
                                        modifier = Modifier.height(30.dp)
                                    ) {
                                        Text("▶ Смотреть", fontSize = 11.sp)
                                    }
                                    Button(
                                        onClick = {
                                            val resultMsg = saveMp4ToGallery(context, file)
                                            localInfo = resultMsg
                                            onStatusMessage(resultMsg)
                                        },
                                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 4.dp),
                                        modifier = Modifier.height(30.dp)
                                    ) {
                                        Text("В Галерею", fontSize = 11.sp)
                                    }
                                    OutlinedButton(
                                        onClick = {
                                            if (file.delete()) {
                                                localInfo = "Удалён: ${file.name}"
                                                refreshList()
                                            }
                                        },
                                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 4.dp),
                                        modifier = Modifier.height(30.dp)
                                    ) {
                                        Text("Удалить", fontSize = 11.sp, color = Color.Red)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) {
                Text("Закрыть")
            }
        }
    )
}

private fun saveMp4ToGallery(context: Context, file: File): String {
    return runCatching {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, file.name)
            put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
            put(MediaStore.Video.Media.RELATIVE_PATH, "${Environment.DIRECTORY_MOVIES}/MixCam")
            put(MediaStore.Video.Media.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
            ?: return "Ошибка: не удалось создать запись в Галерее"
        resolver.openOutputStream(uri)?.use { out ->
            file.inputStream().use { inp -> inp.copyTo(out) }
        } ?: return "Ошибка: поток Галереи недоступен"
        values.clear()
        values.put(MediaStore.Video.Media.IS_PENDING, 0)
        resolver.update(uri, values, null, null)
        "Сохранено в Movies/MixCam/${file.name}"
    }.getOrElse { err ->
        "Ошибка сохранения: ${err.message}"
    }
}

@Composable
private fun InstantReplayDialog(
    initialWindowSec: Int,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val latestFile = remember {
        val dir = File(context.filesDir, "recordings")
        dir.walkTopDown()
            .filter { it.isFile && (it.extension.equals("mp4", true) || it.extension.equals("mov", true)) && it.length() > 10_000L }
            .maxByOrNull { it.lastModified() }
    }
    var windowSec by remember { mutableStateOf(initialWindowSec) }
    var slowMo by remember { mutableStateOf(false) }
    var replayTick by remember { mutableStateOf(0) }
    var clipStatus by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Мгновенный повтор") },
        text = {
            if (latestFile == null) {
                Text("Записей пока нет. Нажмите LIVE/REC, чтобы MixCam сохранял локальный fMP4 для повтора без ПК.")
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    AndroidView(
                        factory = { ctx ->
                            android.widget.VideoView(ctx).apply {
                                setOnPreparedListener { mp ->
                                    val seekMs = (mp.duration - windowSec * 1000).coerceAtLeast(0)
                                    seekTo(seekMs)
                                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                                        runCatching {
                                            mp.playbackParams = mp.playbackParams.setSpeed(if (slowMo) 0.5f else 1.0f)
                                        }
                                    }
                                    start()
                                }
                            }
                        },
                        update = { vv ->
                            val tagKey = "${latestFile.absolutePath}:$windowSec:$slowMo:$replayTick"
                            if (vv.tag != tagKey) {
                                vv.tag = tagKey
                                vv.setVideoPath(latestFile.absolutePath)
                            }
                        },
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(210.dp)
                            .background(Color.Black, RoundedCornerShape(10.dp))
                    )
                    Text(
                        "${latestFile.name} · -${windowSec}с · ${if (slowMo) "0.5×" else "1.0×"}",
                        fontSize = 11.sp,
                        color = Color.LightGray
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
                        listOf(5, 12, 20).forEach { sec ->
                            Button(
                                onClick = { windowSec = sec },
                                contentPadding = PaddingValues(horizontal = 6.dp, vertical = 2.dp),
                                modifier = Modifier.weight(1f).height(30.dp),
                                colors = ButtonDefaults.buttonColors(
                                    containerColor = if (windowSec == sec) Color(0xFF9333EA) else Color(0xFF334155)
                                )
                            ) {
                                Text("-${sec}с", fontSize = 10.sp, maxLines = 1)
                            }
                        }
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
                        OutlinedButton(
                            onClick = { slowMo = !slowMo },
                            modifier = Modifier.weight(1f).height(32.dp)
                        ) {
                            Text(if (slowMo) "1.0×" else "0.5×", fontSize = 10.sp, maxLines = 1)
                        }
                        Button(
                            onClick = { replayTick++ },
                            modifier = Modifier.weight(1f).height(32.dp),
                            colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF16A34A))
                        ) {
                            Text("↺ Ещё раз", fontSize = 10.sp, maxLines = 1)
                        }
                    }
                    Button(
                        onClick = {
                            clipStatus = "Нарезка клипа ${windowSec}с…"
                            scope.launch(Dispatchers.IO) {
                                val res = trimMp4Clip(context, latestFile, windowSec)
                                clipStatus = res
                            }
                        },
                        modifier = Modifier.fillMaxWidth().height(34.dp),
                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF7C3AED))
                    ) {
                        Text("✂ Клип ${windowSec}с (MP4 в Галерею)", fontSize = 10.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                    }
                    clipStatus?.let {
                        Text(it, fontSize = 10.sp, color = Color(0xFF4ADE80))
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) { Text("Закрыть") }
        }
    )
}

private fun trimMp4Clip(context: Context, src: File, windowSec: Int): String {
    return runCatching {
        val extractor = android.media.MediaExtractor()
        extractor.setDataSource(src.absolutePath)
        val outDir = File(context.filesDir, "recordings/clips").apply { mkdirs() }
        val outFile = File(outDir, "clip_${windowSec}s_${System.currentTimeMillis()}.mp4")
        val muxer = android.media.MediaMuxer(outFile.absolutePath, android.media.MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var maxDurUs = 0L
        val trackMap = HashMap<Int, Int>()
        for (i in 0 until extractor.trackCount) {
            val fmt = extractor.getTrackFormat(i)
            val mime = fmt.getString(android.media.MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith("video/") || mime.startsWith("audio/")) {
                if (fmt.containsKey(android.media.MediaFormat.KEY_DURATION)) {
                    maxDurUs = maxOf(maxDurUs, fmt.getLong(android.media.MediaFormat.KEY_DURATION))
                }
                trackMap[i] = muxer.addTrack(fmt)
                extractor.selectTrack(i)
            }
        }
        val startUs = (maxDurUs - windowSec * 1_000_000L).coerceAtLeast(0L)
        if (startUs > 0L) extractor.seekTo(startUs, android.media.MediaExtractor.SEEK_TO_CLOSEST_SYNC)
        muxer.start()
        val buf = java.nio.ByteBuffer.allocate(1024 * 1024)
        val info = android.media.MediaCodec.BufferInfo()
        while (true) {
            val size = extractor.readSampleData(buf, 0)
            if (size < 0) break
            val ti = extractor.sampleTrackIndex
            val outIdx = trackMap[ti] ?: break
            info.offset = 0
            info.size = size
            info.presentationTimeUs = (extractor.sampleTime - startUs).coerceAtLeast(0L)
            info.flags = extractor.sampleFlags
            muxer.writeSampleData(outIdx, buf, info)
            extractor.advance()
        }
        muxer.stop()
        muxer.release()
        extractor.release()
        saveMp4ToGallery(context, outFile)
    }.getOrElse { err ->
        "Ошибка нарезки: ${err.message}"
    }
}
