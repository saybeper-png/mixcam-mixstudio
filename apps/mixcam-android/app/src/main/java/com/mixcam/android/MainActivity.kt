package com.mixcam.android

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import com.mixcam.android.core.VideoCodecProfile
import com.mixcam.android.transport.ControlWsClient

class MainActivity : ComponentActivity() {
    private var captureService: CameraCaptureService? = null
    private var serviceBound = false
    private lateinit var wsClient: ControlWsClient
    private var previewSurface: Surface? = null

    private var tallyState by mutableStateOf("OFF")
    private var isOledLock by mutableStateOf(false)
    private var showScopeGrid by mutableStateOf(false)
    private var isOrientationLocked by mutableStateOf(false)
    private var homeScore by mutableStateOf(0)
    private var awayScore by mutableStateOf(0)
    private var homeFouls by mutableStateOf(0)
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
    private var statusText by mutableStateOf("Отключено")
    private var activeCueText by mutableStateOf<String?>(null)
    private val cueHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private var clearCueRunnable: Runnable? = null
    private var hostInput by mutableStateOf("192.168.50.10")
    private var portInput by mutableStateOf("8443")
    private var slotInput by mutableStateOf("3")
    private var tokenInput by mutableStateOf("")
    private var useTls by mutableStateOf(true)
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

        fun savePrefs() {
            prefs.edit()
                .putString("host", hostInput.trim())
                .putString("port", portInput.trim())
                .putString("slot", slotInput.trim())
                .putString("token", tokenInput.trim())
                .putBoolean("use_tls", useTls)
                .putBoolean("use_hevc", useHevcTier1)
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
            wsClient.port = portInput.toIntOrNull() ?: 8443
            wsClient.slot = (slotInput.toIntOrNull() ?: 3).coerceIn(1, 9)
            wsClient.token = tokenInput.trim()
            wsClient.useTls = useTls
            wsClient.connect()
        }

        sensorManager = getSystemService(Context.SENSOR_SERVICE) as? SensorManager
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
                    homeScore = homeScore,
                    awayScore = awayScore,
                    homeFouls = homeFouls,
                    onQuickCommand = { type, payload ->
                        if (type == "score.update") {
                            if (payload.has("home_score")) homeScore = payload.optInt("home_score")
                            if (payload.has("away_score")) awayScore = payload.optInt("away_score")
                            if (payload.has("home_fouls")) homeFouls = payload.optInt("home_fouls")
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
                            wsClient.port = portInput.toIntOrNull() ?: 8443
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

    override fun onResume() {
        super.onResume()
        sensorManager?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)?.let { accel ->
            sensorManager?.registerListener(horizonListener, accel, SensorManager.SENSOR_DELAY_UI)
        }
    }

    override fun onPause() {
        sensorManager?.unregisterListener(horizonListener)
        super.onPause()
    }

    override fun onDestroy() {
        wsClient.disconnect()
        if (serviceBound) {
            unbindService(connection)
            serviceBound = false
        }
        super.onDestroy()
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun MixCamScreen(
    tallyState: String,
    isOledLock: Boolean,
    showScopeGrid: Boolean,
    horizonDeg: Float,
    onToggleScopeGrid: () -> Unit,
    isOrientationLocked: Boolean,
    onToggleOrientationLock: () -> Unit,
    homeScore: Int,
    awayScore: Int,
    homeFouls: Int,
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
    val borderColor = when (tallyState) {
        "PGM" -> Color.Red
        "PVW" -> Color.Green
        else -> Color.DarkGray
    }
    var showStudioConsole by remember { mutableStateOf(false) }
    var showMiniConsole by remember { mutableStateOf(false) }
    var miniTransition by remember { mutableStateOf("CUT") }
    val haptic = androidx.compose.ui.platform.LocalHapticFeedback.current

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .border(width = if (isOledLock) 8.dp else 3.dp, color = borderColor)
            .then(
                if (isOledLock) {
                    Modifier.combinedClickable(onClick = {}, onLongClick = onToggleOled)
                } else {
                    Modifier
                }
            )
    ) {
        if (!isOledLock) {
            AndroidView(
                factory = { ctx ->
                    SurfaceView(ctx).apply {
                        holder.addCallback(object : SurfaceHolder.Callback {
                            override fun surfaceCreated(holder: SurfaceHolder) = onPreviewSurfaceReady(holder.surface)
                            override fun surfaceChanged(holder: SurfaceHolder, f: Int, w: Int, h: Int) = onPreviewSurfaceReady(holder.surface)
                            override fun surfaceDestroyed(holder: SurfaceHolder) = onPreviewSurfaceReady(null)
                        })
                    }
                },
                modifier = Modifier.fillMaxSize()
            )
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

        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(if (isOledLock) Color.Black else Color.Black.copy(alpha = 0.55f))
                .padding(16.dp),
            contentAlignment = Alignment.Center
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(
                    text = if (isOledLock) "OLED TALLY · КАМ $slot · $tallyState" else "MixCam Android · $tallyState",
                    color = borderColor,
                    style = MaterialTheme.typography.headlineSmall
                )
                Text(text = statusText, color = Color.LightGray)
                if (!activeCueText.isNullOrBlank()) {
                    Text(
                        text = "РЕЖИССЁР: $activeCueText",
                        color = Color(0xFFFACC15),
                        style = MaterialTheme.typography.titleMedium
                    )
                }
                if (isOledLock) {
                    Text(
                        text = "Удерживайте экран для выхода из Lock-Mode",
                        color = Color.Gray,
                        style = MaterialTheme.typography.bodySmall
                    )
                } else {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedTextField(value = host, onValueChange = onHostChange, label = { Text("IP ПК") }, modifier = Modifier.weight(1f))
                        OutlinedTextField(value = port, onValueChange = onPortChange, label = { Text("Порт") }, modifier = Modifier.weight(0.5f))
                        OutlinedTextField(value = slot, onValueChange = onSlotChange, label = { Text("Слот") }, modifier = Modifier.weight(0.4f))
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
                        label = { Text("Токен / QR-ссылка (mixcam:// или JSON)") },
                        modifier = Modifier.fillMaxWidth()
                    )
                    if (showMiniConsole) {
                        Column(
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .background(Color.Black.copy(alpha = 0.65f))
                                .padding(8.dp)
                        ) {
                            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
                                (1..4).forEach { camSlot ->
                                    Button(
                                        onClick = {
                                            haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
                                            val dur = if (miniTransition == "MIX") 500 else 0
                                            onQuickCommand(
                                                "scene.switch",
                                                org.json.JSONObject()
                                                    .put("scene_id", "cam${camSlot}_main")
                                                    .put("transition", miniTransition)
                                                    .put("dur_ms", dur)
                                            )
                                        },
                                        modifier = Modifier.weight(1f)
                                    ) {
                                        Text("К$camSlot", maxLines = 1)
                                    }
                                }
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
                                        miniTransition = if (miniTransition == "CUT") "MIX" else "CUT"
                                    },
                                    modifier = Modifier.weight(1f)
                                ) {
                                    Text(miniTransition, maxLines = 1)
                                }
                            }
                            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.fillMaxWidth()) {
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
                                        onQuickCommand("score.update", org.json.JSONObject().put("home_score", homeScore + 1))
                                    },
                                    modifier = Modifier.weight(1f)
                                ) {
                                    Text("ДОМ+$homeScore", maxLines = 1)
                                }
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
                                        onQuickCommand("score.update", org.json.JSONObject().put("away_score", awayScore + 1))
                                    },
                                    modifier = Modifier.weight(1f)
                                ) {
                                    Text("ГОС+$awayScore", maxLines = 1)
                                }
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
                                        onQuickCommand("score.update", org.json.JSONObject().put("home_fouls", homeFouls + 1))
                                    },
                                    modifier = Modifier.weight(1f)
                                ) {
                                    Text("ФОЛ:$homeFouls", maxLines = 1)
                                }
                                Button(
                                    onClick = {
                                        haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
                                        val sNum = (slot.toIntOrNull() ?: 3).coerceIn(1, 9)
                                        onQuickCommand(
                                            "replay.trigger",
                                            org.json.JSONObject()
                                                .put("slot", sNum)
                                                .put("window_sec", 12)
                                                .put("aspect", "16:9")
                                                .put("tag", "HIGHLIGHT")
                                        )
                                    },
                                    modifier = Modifier.weight(1f)
                                ) {
                                    Text("ПОВТОР", maxLines = 1)
                                }
                            }
                        }
                    }
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text("WSS", color = Color.LightGray)
                        Switch(checked = useTls, onCheckedChange = onTlsChange)
                        Text("HEVC", color = Color.LightGray)
                        Switch(checked = useHevcTier1, onCheckedChange = onHevcChange)
                        Button(onClick = {
                            haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
                            showMiniConsole = !showMiniConsole
                        }) { Text(if (showMiniConsole) "✕ Мини" else "⚡ Мини", maxLines = 1) }
                        Button(onClick = {
                            haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
                            onToggleOrientationLock()
                        }) { Text(if (isOrientationLocked) "🔒" else "↻", maxLines = 1) }
                    }
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Button(onClick = {
                            haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.LongPress)
                            onTogglePipeline()
                        }) { Text(if (pipelineRunning) "Стоп" else "LIVE", maxLines = 1) }
                        Button(onClick = onToggleAeAf) { Text(if (aeAfLocked) "AE:LOCK" else "AE/AF", maxLines = 1) }
                        Button(onClick = onToggleWs) { Text(if (wsConnected) "WS OK" else "WS", maxLines = 1) }
                        Button(onClick = onToggleOled) { Text("OLED", maxLines = 1) }
                        Button(onClick = { showStudioConsole = true }) { Text("🎛", maxLines = 1) }
                        Button(onClick = onToggleScopeGrid) { Text(if (showScopeGrid) "Сетка✓" else "Сетка", maxLines = 1) }
                    }
                }
            }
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
