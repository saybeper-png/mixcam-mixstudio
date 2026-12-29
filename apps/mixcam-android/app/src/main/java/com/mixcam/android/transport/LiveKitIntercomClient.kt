package com.mixcam.android.transport

import android.content.Context
import io.livekit.android.LiveKit
import io.livekit.android.room.Room
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * Full-duplex WebRTC intercom client powered by LiveKit Android SDK.
 * Fetches a room token from MixStudio Control Plane (`/api/intercom/livekit-token`)
 * and connects directly with live microphone publishing.
 */
class LiveKitIntercomClient(private val context: Context) {
    private var room: Room? = null
    @Volatile var isConnected: Boolean = false
        private set
    @Volatile var isMicEnabled: Boolean = true
        private set
    @Volatile var statusMessage: String = "Интерком выкл."
        private set

    suspend fun connect(
        host: String,
        port: String,
        useTls: Boolean,
        authToken: String,
        identity: String,
        roomName: String = "mixcam"
    ): String {
        val scheme = if (useTls) "https" else "http"
        val urlStr = "$scheme://${host.trim()}:${port.trim()}/api/intercom/livekit-token?identity=$identity&room=$roomName"
        val tokenPair = withContext(Dispatchers.IO) {
            runCatching {
                val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 4000
                    readTimeout = 4000
                    if (authToken.isNotBlank()) {
                        setRequestProperty("Authorization", "Bearer ${authToken.trim()}")
                    }
                }
                try {
                    if (conn.responseCode != 200) return@runCatching null
                    val body = conn.inputStream.bufferedReader().readText()
                    val obj = JSONObject(body)
                    val lkUrl = obj.optString("url")
                    val lkTok = obj.optString("token")
                    if (lkUrl.isNotBlank() && lkTok.isNotBlank()) lkUrl to lkTok else null
                } finally {
                    conn.disconnect()
                }
            }.getOrNull()
        } ?: run {
            statusMessage = "Токен LiveKit недоступен"
            return statusMessage
        }

        return runCatching {
            val lkRoom = LiveKit.create(appContext = context.applicationContext)
            lkRoom.connect(url = tokenPair.first, token = tokenPair.second)
            lkRoom.localParticipant.setMicrophoneEnabled(true)
            room = lkRoom
            isConnected = true
            isMicEnabled = true
            statusMessage = "🎙 LiveKit в эфире ($roomName)"
            statusMessage
        }.getOrElse { err ->
            isConnected = false
            statusMessage = "Ошибка LiveKit: ${err.message}"
            statusMessage
        }
    }

    suspend fun setMicEnabled(enabled: Boolean): String {
        val lkRoom = room ?: return "Интерком выкл."
        runCatching { lkRoom.localParticipant.setMicrophoneEnabled(enabled) }
        isMicEnabled = enabled
        statusMessage = if (enabled) "🎙 Микрофон ВКЛ" else "🔇 Микрофон MUTE"
        return statusMessage
    }

    fun disconnect(): String {
        runCatching { room?.disconnect() }
        room = null
        isConnected = false
        isMicEnabled = false
        statusMessage = "Интерком выкл."
        return statusMessage
    }
}
