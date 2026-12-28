package com.mixcam.android.transport

import com.mixcam.android.core.StandaloneVideoMixer
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.net.Inet4Address
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Embedded standalone HTTP hub so an Android phone or tablet can act as the
 * central MixStudio host over Wi-Fi without any PC or Docker server.
 * Also stores lightweight K1..K4 JPEG preview frames in memory.
 */
class LocalHubServer(
    private val port: Int = 8080
) {
    private val running = AtomicBoolean(false)
    private var serverSocket: ServerSocket? = null
    private val executor = Executors.newCachedThreadPool()
    private val frames = ConcurrentHashMap<Int, Pair<ByteArray, Long>>()
    val mixer = StandaloneVideoMixer()
    val udpTsListener = UdpSrtListener(8890) { slot, bytes ->
        mixer.ingestTsData(slot, bytes)
    }

    @Volatile var localIp: String = "0.0.0.0"
        private set
    @Volatile var pgmSlot: Int = 1
        private set
    @Volatile var pvwSlot: Int = 2
        private set
    @Volatile var homeScore: Int = 0
        private set
    @Volatile var awayScore: Int = 0
        private set
    @Volatile var homeFouls: Int = 0
        private set
    @Volatile var clockRunning: Boolean = false
        private set
    @Volatile var period: Int = 1
        private set

    var onRemoteCommand: ((String, JSONObject) -> Unit)? = null
    var onPreviewUpdated: ((Int, ByteArray) -> Unit)? = null

    fun isRunning(): Boolean = running.get()

    fun start() {
        if (running.getAndSet(true)) return
        localIp = findLocalWifiIpv4() ?: "127.0.0.1"
        mixer.start()
        udpTsListener.start(defaultSlot = 1)
        executor.execute {
            runCatching {
                val ss = ServerSocket(port)
                ss.reuseAddress = true
                serverSocket = ss
                while (running.get()) {
                    val client = ss.accept()
                    executor.execute { handleClient(client) }
                }
            }
            running.set(false)
        }
    }

    fun stop() {
        udpTsListener.stop()
        mixer.stop()
        running.set(false)
        runCatching { serverSocket?.close() }
        serverSocket = null
    }

    fun applyLocalCommand(type: String, payload: JSONObject) {
        when (type) {
            "scene.switch" -> {
                val digits = payload.optString("scene_id").filter { it.isDigit() }
                val next = digits.toIntOrNull()
                if (next != null && next in 1..9) {
                    val tr = payload.optString("transition", "CUT")
                    val dur = payload.optLong("dur_ms", 500L)
                    mixer.switchPgm(next, tr, dur)
                    pvwSlot = pgmSlot
                    pgmSlot = next
                }
            }
            "score.update" -> {
                if (payload.has("home_score")) homeScore = payload.optInt("home_score").coerceAtLeast(0)
                if (payload.has("away_score")) awayScore = payload.optInt("away_score").coerceAtLeast(0)
                if (payload.has("home_fouls")) homeFouls = payload.optInt("home_fouls").coerceAtLeast(0)
                if (payload.has("clock_running")) clockRunning = payload.optBoolean("clock_running")
                if (payload.has("period")) period = payload.optInt("period").coerceAtLeast(1)
            }
        }
    }

    fun storeFrame(slot: Int, jpeg: ByteArray) {
        if (slot !in 1..9 || jpeg.isEmpty() || jpeg.size > 400_000) return
        frames[slot] = jpeg to System.currentTimeMillis()
        onPreviewUpdated?.invoke(slot, jpeg)
    }

    fun getFrame(slot: Int): ByteArray? = frames[slot]?.first

    fun isSlotOnline(slot: Int): Boolean {
        val ts = frames[slot]?.second ?: return false
        return (System.currentTimeMillis() - ts) < 6_000L
    }

    private fun handleClient(socket: Socket) {
        socket.use { sock ->
            runCatching {
                sock.soTimeout = 4000
                val input = BufferedInputStream(sock.getInputStream())
                val headerBuf = ByteArrayOutputStream()
                var prev3 = 0
                var prev2 = 0
                var prev1 = 0
                while (headerBuf.size() < 16384) {
                    val b = input.read()
                    if (b == -1) return
                    headerBuf.write(b)
                    if (prev3 == '\r'.code && prev2 == '\n'.code && prev1 == '\r'.code && b == '\n'.code) {
                        break
                    }
                    prev3 = prev2; prev2 = prev1; prev1 = b
                }
                val headerText = headerBuf.toString("UTF-8")
                val lines = headerText.split("\r\n")
                val reqParts = lines.firstOrNull()?.split(" ") ?: return
                val method = reqParts.getOrElse(0) { "GET" }
                val target = reqParts.getOrElse(1) { "/" }
                val path = target.substringBefore("?")
                val query = target.substringAfter("?", "")

                var contentLen = 0
                for (line in lines.drop(1)) {
                    if (line.lowercase().startsWith("content-length:")) {
                        contentLen = line.substringAfter(":").trim().toIntOrNull() ?: 0
                    }
                }
                val body = if (contentLen in 1..450_000) {
                    val arr = ByteArray(contentLen)
                    var read = 0
                    while (read < contentLen) {
                        val n = input.read(arr, read, contentLen - read)
                        if (n <= 0) break
                        read += n
                    }
                    arr.copyOf(read)
                } else ByteArray(0)

                val out = sock.getOutputStream()
                fun send(status: String, contentType: String, payload: ByteArray) {
                    val head = "HTTP/1.1 $status\r\n" +
                        "Content-Type: $contentType\r\n" +
                        "Content-Length: ${payload.size}\r\n" +
                        "Cache-Control: no-store\r\n" +
                        "Access-Control-Allow-Origin: *\r\n" +
                        "Connection: close\r\n\r\n"
                    out.write(head.toByteArray(Charsets.UTF_8))
                    out.write(payload)
                    out.flush()
                }

                when {
                    method == "OPTIONS" -> send("204 No Content", "text/plain", ByteArray(0))
                    method == "GET" && path == "/health" -> {
                        val json = JSONObject()
                            .put("ok", true)
                            .put("mode", "phone-host")
                            .put("host_ip", localIp)
                            .toString()
                        send("200 OK", "application/json", json.toByteArray())
                    }
                    method == "GET" && path == "/api/state" -> {
                        val score = JSONObject()
                            .put("home_score", homeScore)
                            .put("away_score", awayScore)
                            .put("home_fouls", homeFouls)
                            .put("clock_running", clockRunning)
                            .put("period", period)
                        val json = JSONObject()
                            .put("mode", "phone-host")
                            .put("pgm_slot", pgmSlot)
                            .put("pvw_slot", pvwSlot)
                            .put("score", score)
                            .toString()
                        send("200 OK", "application/json", json.toByteArray())
                    }
                    method == "POST" && path == "/api/preview/frame" -> {
                        val slot = query.split("&")
                            .firstOrNull { it.startsWith("slot=") }
                            ?.substringAfter("=")?.toIntOrNull() ?: 1
                        storeFrame(slot, body)
                        val json = JSONObject().put("ok", true).put("slot", slot).put("bytes", body.size).toString()
                        send("200 OK", "application/json", json.toByteArray())
                    }
                    method == "GET" && path.startsWith("/api/preview/frame/") -> {
                        val slot = path.removePrefix("/api/preview/frame/").toIntOrNull()
                        val jpeg = slot?.let { frames[it]?.first }
                        if (jpeg != null) {
                            send("200 OK", "image/jpeg", jpeg)
                        } else {
                            send("404 Not Found", "application/json", """{"error":"no_frame"}""".toByteArray())
                        }
                    }
                    method == "GET" && path == "/api/preview/status" -> {
                        val now = System.currentTimeMillis()
                        val slotsObj = JSONObject()
                        for (s in 1..4) {
                            val ts = frames[s]?.second
                            if (ts != null) {
                                val age = (now - ts).coerceAtLeast(0L)
                                slotsObj.put(s.toString(), JSONObject().put("online", age < 6000L).put("age_ms", age))
                            } else {
                                slotsObj.put(s.toString(), JSONObject().put("online", false).put("age_ms", JSONObject.NULL))
                            }
                        }
                        send("200 OK", "application/json", JSONObject().put("slots", slotsObj).toString().toByteArray())
                    }
                    method == "POST" && path == "/api/stream/ts" -> {
                        val slot = query.split("&")
                            .firstOrNull { it.startsWith("slot=") }
                            ?.substringAfter("=")?.toIntOrNull() ?: 1
                        mixer.ingestTsData(slot, body)
                        val json = JSONObject()
                            .put("ok", true)
                            .put("slot", slot)
                            .put("bytes", body.size)
                            .put("pgm_slot", mixer.pgmSlot)
                            .toString()
                        send("200 OK", "application/json", json.toByteArray())
                    }
                    method == "GET" && path == "/api/mixer/status" -> {
                        send("200 OK", "application/json", mixer.statusJson().toString().toByteArray())
                    }
                    method == "POST" && path == "/api/command" -> {
                        val obj = JSONObject(String(body, Charsets.UTF_8))
                        val type = obj.optString("type")
                        val payload = obj.optJSONObject("payload") ?: JSONObject()
                        if (type.isNotBlank()) {
                            applyLocalCommand(type, payload)
                            onRemoteCommand?.invoke(type, payload)
                            send("200 OK", "application/json", """{"ok":true}""".toByteArray())
                        } else {
                            send("400 Bad Request", "application/json", """{"error":"invalid_command"}""".toByteArray())
                        }
                    }
                    else -> send("404 Not Found", "application/json", """{"error":"not_found"}""".toByteArray())
                }
            }
        }
    }

    private fun findLocalWifiIpv4(): String? {
        return runCatching {
            val ifaces = NetworkInterface.getNetworkInterfaces()
            for (iface in ifaces) {
                if (!iface.isUp || iface.isLoopback) continue
                for (addr in iface.inetAddresses) {
                    if (addr is Inet4Address && !addr.isLoopbackAddress) {
                        val ip = addr.hostAddress
                        if (!ip.isNullOrBlank()) return ip
                    }
                }
            }
            null
        }.getOrNull()
    }
}
