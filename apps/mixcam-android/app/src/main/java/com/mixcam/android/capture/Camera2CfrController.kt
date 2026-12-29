package com.mixcam.android.capture

import android.annotation.SuppressLint
import android.content.Context
import android.hardware.camera2.CameraAccessException
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.TotalCaptureResult
import android.hardware.camera2.params.MeteringRectangle
import android.hardware.camera2.params.RggbChannelVector
import android.os.Handler
import android.os.HandlerThread
import android.util.Range
import android.view.Surface
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

data class CaptureFpsStats(
    val fpsAvg: Double,
    val fpsDropPct: Double,
    val lockedAeAf: Boolean
)

/**
 * Real Camera2 CFR capture controller:
 * - Selects rear wide camera and locks AE target FPS range ([60,60] or [30,30] fallback)
 * - Outputs zero-copy frames directly to MediaCodec's input Surface (+ optional preview Surface)
 * - Tracks real frame timestamps to compute fpsAvg & fpsDropPct
 */
class Camera2CfrController(private val context: Context) {
    private val cameraManager = context.getSystemService(CameraManager::class.java)
    private var thread: HandlerThread? = null
    private var handler: Handler? = null
    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null
    private var outputSurfaces: List<Surface> = emptyList()
    private var targetFps: Int = 60
    private var lockedRange: Range<Int> = Range(60, 60)

    @Volatile
    var isAeAfLocked: Boolean = false
        private set

    @Volatile
    var isAutoFocusEnabled: Boolean = true
        private set

    @Volatile
    var isFrontCamera: Boolean = false
        private set

    @Volatile
    private var remoteZoomRatio: Float = 1.0f

    @Volatile
    private var remoteEvSteps: Int = 0

    @Volatile
    private var manualExposureEnabled: Boolean = false

    @Volatile
    private var manualIso: Int = 400

    @Volatile
    private var manualShutterDenom: Int = 120

    @Volatile
    private var manualWbEnabled: Boolean = false

    @Volatile
    private var manualWbKelvin: Int = 4800

    private val frameCountWindow = AtomicInteger(0)
    private val droppedFramesWindow = AtomicInteger(0)
    private val windowStartNs = AtomicLong(0L)
    private val lastFrameNs = AtomicLong(0L)

    @Volatile
    private var lastFpsAvg: Double = 60.0

    @Volatile
    private var lastFpsDropPct: Double = 0.0

    @SuppressLint("MissingPermission")
    fun start(
        surfaces: List<Surface>,
        requestedFps: Int = 60,
        onError: (String) -> Unit = {}
    ) {
        stop()
        if (surfaces.isEmpty()) return
        outputSurfaces = surfaces
        targetFps = requestedFps
        lastFpsAvg = requestedFps.toDouble()
        lastFpsDropPct = 0.0
        windowStartNs.set(System.nanoTime())
        lastFrameNs.set(0L)
        frameCountWindow.set(0)
        droppedFramesWindow.set(0)

        val ht = HandlerThread("MixCam-Camera2").apply { start() }
        thread = ht
        val h = Handler(ht.looper)
        handler = h

        val camId = findPreferredCameraId()
        if (camId == null) {
            onError("Камера не найдена")
            return
        }

        lockedRange = chooseCfrRange(camId, requestedFps)

        try {
            cameraManager.openCamera(camId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    cameraDevice = camera
                    createCaptureSession(camera)
                }

                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    cameraDevice = null
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    cameraDevice = null
                    onError("Camera2 error code: $error")
                }
            }, h)
        } catch (e: CameraAccessException) {
            onError("CameraAccessException: ${e.reason}")
        }
    }

    private fun findPreferredCameraId(): String? {
        val desiredFacing = if (isFrontCamera) {
            CameraCharacteristics.LENS_FACING_FRONT
        } else {
            CameraCharacteristics.LENS_FACING_BACK
        }
        return try {
            cameraManager.cameraIdList.firstOrNull { id ->
                val chars = cameraManager.getCameraCharacteristics(id)
                chars.get(CameraCharacteristics.LENS_FACING) == desiredFacing
            } ?: cameraManager.cameraIdList.firstOrNull()
        } catch (_: CameraAccessException) {
            null
        }
    }

    private fun chooseCfrRange(camId: String, requestedFps: Int): Range<Int> {
        return try {
            val chars = cameraManager.getCameraCharacteristics(camId)
            val ranges = chars.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES) ?: emptyArray()
            val exact = ranges.firstOrNull { it.lower == requestedFps && it.upper == requestedFps }
            val fallback30 = ranges.firstOrNull { it.lower == 30 && it.upper == 30 }
            val bestCovering = ranges.filter { it.upper >= requestedFps }.maxByOrNull { it.lower }
            exact ?: fallback30 ?: bestCovering ?: Range(requestedFps, requestedFps)
        } catch (_: CameraAccessException) {
            Range(requestedFps, requestedFps)
        }
    }

    private fun createCaptureSession(camera: CameraDevice) {
        try {
            @Suppress("DEPRECATION")
            camera.createCaptureSession(outputSurfaces, object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(session: CameraCaptureSession) {
                    captureSession = session
                    applyRepeatingRequest()
                }

                override fun onConfigureFailed(session: CameraCaptureSession) {
                    // Session config failed
                }
            }, handler)
        } catch (_: CameraAccessException) {
            // ignore
        }
    }

    fun toggleAeAfLock(): Boolean {
        isAeAfLocked = !isAeAfLocked
        if (isAeAfLocked) isAutoFocusEnabled = false
        applyRepeatingRequest()
        return isAeAfLocked
    }

    fun toggleAutoFocus(): Boolean {
        isAutoFocusEnabled = !isAutoFocusEnabled
        if (isAutoFocusEnabled) isAeAfLocked = false
        applyRepeatingRequest()
        return isAutoFocusEnabled
    }

    fun focusAtPoint(normX: Float, normY: Float) {
        val camera = cameraDevice ?: return
        val session = captureSession ?: return
        val id = camera.id
        try {
            val chars = cameraManager.getCameraCharacteristics(id)
            val sensorRect = chars.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE) ?: return
            val cx = (normX.coerceIn(0.05f, 0.95f) * sensorRect.width()).toInt()
            val cy = (normY.coerceIn(0.05f, 0.95f) * sensorRect.height()).toInt()
            val halfW = (sensorRect.width() * 0.08f).toInt().coerceAtLeast(32)
            val halfH = (sensorRect.height() * 0.08f).toInt().coerceAtLeast(32)
            val left = (cx - halfW).coerceIn(0, sensorRect.width() - halfW)
            val top = (cy - halfH).coerceIn(0, sensorRect.height() - halfH)
            val right = (cx + halfW).coerceIn(left + 1, sensorRect.width())
            val bottom = (cy + halfH).coerceIn(top + 1, sensorRect.height())
            val metering = arrayOf(MeteringRectangle(left, top, right - left, bottom - top, MeteringRectangle.METERING_WEIGHT_MAX))

            isAutoFocusEnabled = true
            isAeAfLocked = false
            val triggerBuilder = camera.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
                outputSurfaces.forEach { addTarget(it) }
                set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, lockedRange)
                set(CaptureRequest.CONTROL_AF_REGIONS, metering)
                set(CaptureRequest.CONTROL_AE_REGIONS, metering)
                set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_AUTO)
                set(CaptureRequest.CONTROL_AF_TRIGGER, CameraMetadata.CONTROL_AF_TRIGGER_START)
                if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.R) {
                    set(CaptureRequest.CONTROL_ZOOM_RATIO, remoteZoomRatio)
                }
            }
            session.capture(triggerBuilder.build(), captureCallback, handler)
            applyRepeatingRequest()
        } catch (_: Exception) {
            // Device may not support AF regions
        }
    }

    fun toggleCameraFacing(): Boolean {
        isFrontCamera = !isFrontCamera
        val surfs = outputSurfaces
        val fps = targetFps
        if (surfs.isNotEmpty()) {
            start(surfs, fps)
        }
        return isFrontCamera
    }

    fun applyRemoteControl(param: String, value: Double) {
        when (param) {
            "zoom" -> {
                remoteZoomRatio = value.toFloat().coerceIn(1.0f, 5.0f)
                applyRepeatingRequest()
            }
            "ev" -> {
                manualExposureEnabled = false
                remoteEvSteps = (value * 3.0).toInt().coerceIn(-12, 12)
                applyRepeatingRequest()
            }
            "wb" -> {
                setManualWbKelvin(value.toInt())
            }
        }
    }

    fun setManualExposure(iso: Int, shutterDenom: Int) {
        manualExposureEnabled = true
        manualIso = iso.coerceIn(50, 3200)
        manualShutterDenom = shutterDenom.coerceIn(30, 1000)
        applyRepeatingRequest()
    }

    fun setManualWbKelvin(kelvin: Int) {
        manualWbEnabled = true
        manualWbKelvin = kelvin.coerceIn(2800, 7500)
        applyRepeatingRequest()
    }

    fun resetAutoExposureAndWb() {
        manualExposureEnabled = false
        manualWbEnabled = false
        applyRepeatingRequest()
    }

    private fun kelvinToRggb(kelvin: Int): RggbChannelVector {
        // Simple broadcast-safe RGB white balance gain curve (centered around 5200K)
        val t = (kelvin.coerceIn(2800, 7500) - 5200f) / 2300f
        val rGain = (1.0f + t * 0.38f).coerceIn(0.6f, 2.2f)
        val bGain = (1.0f - t * 0.38f).coerceIn(0.6f, 2.2f)
        return RggbChannelVector(rGain, 1.0f, 1.0f, bGain)
    }

    private fun applyRepeatingRequest() {
        val camera = cameraDevice ?: return
        val session = captureSession ?: return
        try {
            val builder = camera.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
                outputSurfaces.forEach { addTarget(it) }
                set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, lockedRange)
                set(CaptureRequest.CONTROL_AE_LOCK, isAeAfLocked)
                set(CaptureRequest.CONTROL_AWB_LOCK, isAeAfLocked)
                if (manualExposureEnabled) {
                    set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_OFF)
                    set(CaptureRequest.SENSOR_SENSITIVITY, manualIso)
                    set(CaptureRequest.SENSOR_EXPOSURE_TIME, 1_000_000_000L / manualShutterDenom.toLong())
                } else {
                    set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
                    set(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION, remoteEvSteps)
                }
                if (manualWbEnabled) {
                    set(CaptureRequest.CONTROL_AWB_MODE, CaptureRequest.CONTROL_AWB_MODE_OFF)
                    set(CaptureRequest.COLOR_CORRECTION_MODE, CaptureRequest.COLOR_CORRECTION_MODE_TRANSFORM_MATRIX)
                    set(CaptureRequest.COLOR_CORRECTION_GAINS, kelvinToRggb(manualWbKelvin))
                } else {
                    set(CaptureRequest.CONTROL_AWB_MODE, CaptureRequest.CONTROL_AWB_MODE_AUTO)
                }
                if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.R) {
                    set(CaptureRequest.CONTROL_ZOOM_RATIO, remoteZoomRatio)
                }
                set(
                    CaptureRequest.CONTROL_AF_MODE,
                    if (!isAutoFocusEnabled || isAeAfLocked) CaptureRequest.CONTROL_AF_MODE_OFF
                    else CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO
                )
            }
            session.setRepeatingRequest(builder.build(), captureCallback, handler)
        } catch (_: CameraAccessException) {
            // ignore
        }
    }

    private val captureCallback = object : CameraCaptureSession.CaptureCallback() {
        override fun onCaptureCompleted(
            session: CameraCaptureSession,
            request: CaptureRequest,
            result: TotalCaptureResult
        ) {
            val now = System.nanoTime()
            val prev = lastFrameNs.getAndSet(now)
            val expectedNs = 1_000_000_000.0 / targetFps.toDouble()
            if (prev > 0L && (now - prev) > expectedNs * 1.55) {
                droppedFramesWindow.incrementAndGet()
            }
            val count = frameCountWindow.incrementAndGet()
            val elapsedNs = now - windowStartNs.get()
            if (elapsedNs >= 1_000_000_000L && count > 0) {
                val secs = elapsedNs / 1_000_000_000.0
                lastFpsAvg = (count / secs).coerceIn(0.0, 240.0)
                val drops = droppedFramesWindow.getAndSet(0)
                lastFpsDropPct = (drops * 100.0 / (count + drops)).coerceIn(0.0, 100.0)
                frameCountWindow.set(0)
                windowStartNs.set(now)
            }
        }
    }

    fun readFpsStats(): CaptureFpsStats {
        return CaptureFpsStats(
            fpsAvg = lastFpsAvg,
            fpsDropPct = lastFpsDropPct,
            lockedAeAf = isAeAfLocked
        )
    }

    fun stop() {
        runCatching { captureSession?.stopRepeating() }
        runCatching { captureSession?.close() }
        captureSession = null
        runCatching { cameraDevice?.close() }
        cameraDevice = null
        thread?.quitSafely()
        thread = null
        handler = null
    }
}
