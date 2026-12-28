package com.mixcam.android.transport

import android.os.Build
import android.os.Handler
import android.os.Looper
import com.mixcam.android.AndroidTelemetry
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONArray
import org.json.JSONObject
import java.net.URLEncoder
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlin.math.min

class ControlWsClient(
    var host: String = "192.168.0.205",
    var port: Int = 8080,
    var token: String = "",
    var slot: Int = 3,
    var useTls: Boolean = false
) {
    private val httpClient = OkHttpClient.Builder()
        .pingInterval(15, TimeUnit.SECONDS)
        .build()

    private val handler = Handler(Looper.getMainLooper())
    private var webSocket: WebSocket? = null
    private var telemetryRunnable: Runnable? = null
    private var reconnectRunnable: Runnable? = null
    private var manualDisconnect = false
    private var reconnectDelayMs = 1500L
    private var lastCommandSentMs = 0L
    private var measuredRttMs = 0.0
    private var lastIntercomClipId: String? = null

    var onTallyChanged: ((String, Boolean) -> Unit)? = null
    var onRecordingCommand: ((Boolean, String?) -> Unit)? = null
    var onFailoverPromoted: ((Int) -> Unit)? = null
    var onCameraControl: ((String, Double) -> Unit)? = null
    var onCameraCue: ((String, Long) -> Unit)? = null
    var onConnectionChanged: ((Boolean, String) -> Unit)? = null
    var onProtocolError: ((Int, String) -> Unit)? = null
    var onIntercomAudio: ((ByteArray) -> Unit)? = null
    var onScoreUpdated: ((Int?, Int?, Int?, Int?) -> Unit)? = null
    var onClockUpdated: ((Boolean, Int?) -> Unit)? = null
    var onChatUpdated: ((List<String>) -> Unit)? = null
    var telemetryProvider: (() -> AndroidTelemetry?)? = null

    fun sendQuickCommand(type: String, payload: JSONObject) {
        sendEnvelope(type, payload)
    }

    fun connect() {
        if (token.isBlank()) {
            onConnectionChanged?.invoke(false, "Укажите токен или отсканируйте QR")
            return
        }
        manualDisconnect = false
        cancelReconnect()
        webSocket?.close(1000, "Reconnecting")

        val scheme = if (useTls) "wss" else "ws"
        val encodedToken = URLEncoder.encode(token.trim(), "UTF-8")
        val url = "$scheme://$host:$port/ws/v1?token=$encodedToken"
        val request = Request.Builder().url(url).build()

        webSocket = httpClient.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(ws: WebSocket, response: Response) {
                reconnectDelayMs = 1500L
                onConnectionChanged?.invoke(true, "WS: Онлайн ($scheme)")
                sendRegister()
                startTelemetryLoop()
                fetchInitialState()
            }

            override fun onMessage(ws: WebSocket, text: String) {
                handleIncoming(text)
            }

            override fun onFailure(ws: WebSocket, t: Throwable, response: Response?) {
                stopTelemetryLoop()
                onConnectionChanged?.invoke(false, "Ошибка WS: ${t.message}")
                scheduleReconnect()
            }

            override fun onClosed(ws: WebSocket, code: Int, reason: String) {
                stopTelemetryLoop()
                onConnectionChanged?.invoke(false, "Отключено ($code)")
                if (code != 4001 && code != 4003 && code != 4009) {
                    scheduleReconnect()
                }
            }
        })
    }

    fun disconnect() {
        manualDisconnect = true
        cancelReconnect()
        stopTelemetryLoop()
        webSocket?.close(1000, "Client stopped")
        webSocket = null
        onConnectionChanged?.invoke(false, "Отключено")
    }

    private fun scheduleReconnect() {
        if (manualDisconnect) return
        cancelReconnect()
        val delay = reconnectDelayMs
        reconnectDelayMs = min(30000L, reconnectDelayMs * 2)
        val r = Runnable { connect() }
        reconnectRunnable = r
        handler.postDelayed(r, delay)
    }

    private fun cancelReconnect() {
        reconnectRunnable?.let { handler.removeCallbacks(it) }
        reconnectRunnable = null
    }

    private fun sendEnvelope(type: String, payload: JSONObject) {
        val env = JSONObject()
            .put("id", UUID.randomUUID().toString())
            .put("type", type)
            .put("ts_ms", System.currentTimeMillis())
            .put("token", token)
            .put("payload", payload)
        lastCommandSentMs = System.currentTimeMillis()
        webSocket?.send(env.toString())
    }

    fun sendRegister() {
        val payload = JSONObject()
            .put("device_id", "${Build.MANUFACTURER}-${Build.MODEL}")
            .put("label", "КАМ $slot · Android")
            .put("slot", slot)
            .put("tier", "tier2")
            .put("os", "Android ${Build.VERSION.RELEASE}")
            .put("caps", JSONArray(listOf("cfr60", "h264", "oled_tally")))
            .put("srt_path", "cam$slot")
            .put("battery_temp_only", true)
        sendEnvelope("camera.register", payload)
    }

    fun sendTelemetry() {
        val t = telemetryProvider?.invoke() ?: return
        val payload = JSONObject()
            .put("slot", slot)
            .put("fps_avg", t.fpsAvg)
            .put("fps_drop", t.fpsDrop)
            .put("temp_c", t.tempC)
            .put("bat_pct", t.batPct)
            .put("rtt_ms", measuredRttMs)
            .put("temp_source", t.tempSource)
            .put("thermal_state", t.thermalState)
        sendEnvelope("telemetry.report", payload)
    }

    private fun startTelemetryLoop() {
        stopTelemetryLoop()
        val runnable = object : Runnable {
            override fun run() {
                sendTelemetry()
                pollIntercomLatest()
                pollChatLatest()
                handler.postDelayed(this, 2000L)
            }
        }
        telemetryRunnable = runnable
        handler.post(runnable)
    }

    private fun pollChatLatest() {
        if (token.isBlank() || onChatUpdated == null) return
        val scheme = if (useTls) "https" else "http"
        val req = Request.Builder()
            .url("$scheme://$host:$port/api/chat/messages?limit=3")
            .header("Authorization", "Bearer ${token.trim()}")
            .build()
        httpClient.newCall(req).enqueue(object : okhttp3.Callback {
            override fun onFailure(call: okhttp3.Call, e: java.io.IOException) {}
            override fun onResponse(call: okhttp3.Call, response: Response) {
                response.use { res ->
                    if (!res.isSuccessful) return
                    val body = res.body?.string() ?: return
                    val arr = runCatching { JSONObject(body).optJSONArray("messages") }.getOrNull() ?: return
                    val list = buildList {
                        for (i in 0 until arr.length()) {
                            val obj = arr.optJSONObject(i) ?: continue
                            val author = obj.optString("author", "Чат")
                            val text = obj.optString("text", "")
                            if (text.isNotBlank()) add("$author: $text")
                        }
                    }
                    handler.post { onChatUpdated?.invoke(list) }
                }
            }
        })
    }

    private fun pollIntercomLatest() {
        if (token.isBlank() || onIntercomAudio == null) return
        val scheme = if (useTls) "https" else "http"
        val req = Request.Builder()
            .url("$scheme://$host:$port/api/intercom/latest?slot=$slot")
            .header("Authorization", "Bearer ${token.trim()}")
            .build()
        httpClient.newCall(req).enqueue(object : okhttp3.Callback {
            override fun onFailure(call: okhttp3.Call, e: java.io.IOException) {}
            override fun onResponse(call: okhttp3.Call, response: Response) {
                response.use { res ->
                    if (!res.isSuccessful) return
                    val body = res.body?.string() ?: return
                    val clip = runCatching { JSONObject(body).optJSONObject("clip") }.getOrNull() ?: return
                    val clipId = clip.optString("id")
                    val b64 = clip.optString("audio_b64")
                    if (clipId.isBlank() || b64.isBlank() || clipId == lastIntercomClipId) return
                    lastIntercomClipId = clipId
                    val bytes = runCatching { android.util.Base64.decode(b64, android.util.Base64.DEFAULT) }.getOrNull() ?: return
                    handler.post { onIntercomAudio?.invoke(bytes) }
                }
            }
        })
    }

    private fun fetchInitialState() {
        if (token.isBlank()) return
        val scheme = if (useTls) "https" else "http"
        val req = Request.Builder()
            .url("$scheme://$host:$port/api/state")
            .header("Authorization", "Bearer ${token.trim()}")
            .build()
        httpClient.newCall(req).enqueue(object : okhttp3.Callback {
            override fun onFailure(call: okhttp3.Call, e: java.io.IOException) {}
            override fun onResponse(call: okhttp3.Call, response: Response) {
                response.use { res ->
                    if (!res.isSuccessful) return
                    val body = res.body?.string() ?: return
                    val score = runCatching { JSONObject(body).optJSONObject("score") }.getOrNull() ?: return
                    dispatchScorePayload(score)
                }
            }
        })
    }

    private fun dispatchScorePayload(payload: JSONObject) {
        val hs = if (payload.has("home_score")) payload.optInt("home_score") else null
        val as_ = if (payload.has("away_score")) payload.optInt("away_score") else null
        val hf = if (payload.has("home_fouls")) payload.optInt("home_fouls") else null
        val af = if (payload.has("away_fouls")) payload.optInt("away_fouls") else null
        val clockRunning = if (payload.has("clock_running")) payload.optBoolean("clock_running") else null
        val period = if (payload.has("period")) payload.optInt("period") else null
        handler.post {
            onScoreUpdated?.invoke(hs, as_, hf, af)
            if (clockRunning != null) {
                onClockUpdated?.invoke(clockRunning, period)
            }
        }
    }

    private fun stopTelemetryLoop() {
        telemetryRunnable?.let { handler.removeCallbacks(it) }
        telemetryRunnable = null
    }

    private fun handleIncoming(text: String) {
        runCatching {
            val json = JSONObject(text)
            val type = json.optString("type")
            val payload = json.optJSONObject("payload") ?: return
            when (type) {
                "ack" -> {
                    if (lastCommandSentMs > 0L) {
                        measuredRttMs = (System.currentTimeMillis() - lastCommandSentMs).coerceAtLeast(0L).toDouble()
                    }
                }
                "error" -> {
                    val code = payload.optInt("code", 4009)
                    val name = payload.optString("name", "ERROR")
                    onProtocolError?.invoke(code, name)
                    if (code == 4001 || code == 4003) {
                        manualDisconnect = true
                        cancelReconnect()
                    }
                }
                "tally.set" -> {
                    val targetSlot = payload.optInt("slot", slot)
                    if (targetSlot == slot) {
                        val state = payload.optString("state", "OFF")
                        val lockOled = payload.optBoolean("lock_oled", false)
                        onTallyChanged?.invoke(state, lockOled)
                    }
                }
                "recording.start" -> onRecordingCommand?.invoke(true, payload.optString("match_id"))
                "recording.stop" -> onRecordingCommand?.invoke(false, payload.optString("match_id"))
                "failover.promote" -> {
                    val promoted = payload.optInt("promoted_slot", -1)
                    if (promoted > 0) onFailoverPromoted?.invoke(promoted)
                }
                "camera.control" -> {
                    val targetSlot = payload.optInt("slot", slot)
                    if (targetSlot == slot) {
                        val param = payload.optString("param", "")
                        val value = payload.optDouble("value", 0.0)
                        if (param.isNotBlank()) onCameraControl?.invoke(param, value)
                    }
                }
                "camera.cue" -> {
                    val targetSlot = payload.optInt("slot", slot)
                    if (targetSlot == slot) {
                        val cueText = payload.optString("text", "")
                        val durationMs = payload.optLong("duration_ms", 4000L)
                        if (cueText.isNotBlank()) onCameraCue?.invoke(cueText, durationMs)
                    }
                }
                "score.update" -> dispatchScorePayload(payload)
                "state.snapshot" -> {
                    payload.optJSONObject("score")?.let { dispatchScorePayload(it) }
                }
            }
        }
    }
}
