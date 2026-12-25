package com.mixcam.android

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.IBinder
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat

class MainActivity : ComponentActivity() {
    private var captureService: CameraCaptureService? = null
    private var serviceBound = false
    private lateinit var wsClient: ControlWsClient

    private var tallyState by mutableStateOf("OFF")
    private var isOledLock by mutableStateOf(false)
    private var wsConnected by mutableStateOf(false)
    private var statusText by mutableStateOf("Отключено")
    private var hostInput by mutableStateOf("192.168.50.10")
    private var portInput by mutableStateOf("8443")
    private var slotInput by mutableStateOf("3")
    private var tokenInput by mutableStateOf("")
    private var useTls by mutableStateOf(true)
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
        }

        ensurePermissionsAndStartService()

        setContent {
            MaterialTheme {
                MixCamScreen(
                    tallyState = tallyState,
                    isOledLock = isOledLock,
                    wsConnected = wsConnected,
                    statusText = statusText,
                    host = hostInput,
                    port = portInput,
                    slot = slotInput,
                    token = tokenInput,
                    useTls = useTls,
                    onHostChange = { hostInput = it },
                    onPortChange = { portInput = it },
                    onSlotChange = { slotInput = it },
                    onTokenChange = { tokenInput = it },
                    onTlsChange = { useTls = it },
                    onToggleWs = {
                        if (wsConnected) {
                            wsClient.disconnect()
                        } else {
                            wsClient.host = hostInput.trim()
                            wsClient.port = portInput.toIntOrNull() ?: 8443
                            wsClient.slot = (slotInput.toIntOrNull() ?: 3).coerceIn(1, 9)
                            wsClient.token = tokenInput.trim()
                            wsClient.useTls = useTls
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
    wsConnected: Boolean,
    statusText: String,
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
    onToggleWs: () -> Unit,
    onToggleOled: () -> Unit
) {
    val borderColor = when (tallyState) {
        "PGM" -> Color.Red
        "PVW" -> Color.Green
        else -> Color.DarkGray
    }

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
            .padding(20.dp),
        contentAlignment = Alignment.Center
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.fillMaxWidth()
        ) {
            Text(
                text = if (isOledLock) "OLED TALLY · КАМ $slot · $tallyState" else "MixCam Android · $tallyState",
                color = borderColor,
                style = MaterialTheme.typography.headlineSmall
            )
            Text(text = statusText, color = Color.LightGray)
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
                OutlinedTextField(value = token, onValueChange = onTokenChange, label = { Text("Токен / JWT из QR") }, modifier = Modifier.fillMaxWidth())
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("WSS (TLS)", color = Color.LightGray)
                    Switch(checked = useTls, onCheckedChange = onTlsChange)
                    Button(onClick = onToggleWs) {
                        Text(if (wsConnected) "Откл. WS" else "Подкл. WS")
                    }
                    Button(onClick = onToggleOled) {
                        Text("OLED Lock")
                    }
                }
            }
        }
    }
}
