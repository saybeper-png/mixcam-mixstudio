package com.mixcam.android.core

import kotlin.math.abs
import kotlin.math.pow
import kotlin.math.round
import kotlin.math.sin
import kotlin.math.sqrt

data class AutoFrameState(
    val centerX: Float,
    val centerY: Float,
    val targetZoom: Float,
    val ballSpeed: Float,
    val modeLabel: String
)

/**
 * Velocity-reactive Virtual PTZ auto-framing controller (Stage 1 MVP).
 * Smoothly tracks ball + nearby players centroid and adjusts zoom inversely
 * to ball speed (fast pass -> zoom out, slow battle -> zoom in).
 */
class AutoFramingController(
    private val minZoom: Double = 1.0,
    private val maxZoom: Double = 2.2,
    private val maxZoomRatePerSec: Double = 0.55
) {
    private var smoothedX = 0.5
    private var smoothedY = 0.5
    private var lastRawX = 0.5
    private var lastRawY = 0.5
    private var smoothedSpeed = 0.0
    private var currentZoom = minZoom
    private var demoTime = 0.0

    fun reset() {
        smoothedX = 0.5
        smoothedY = 0.5
        lastRawX = 0.5
        lastRawY = 0.5
        smoothedSpeed = 0.0
        currentZoom = minZoom
        demoTime = 0.0
    }

    fun update(targetX: Double, targetY: Double, dt: Double): AutoFrameState {
        val safeDt = dt.coerceIn(0.016, 0.5)
        val cx = targetX.coerceIn(0.05, 0.95)
        val cy = targetY.coerceIn(0.05, 0.95)

        val dx = cx - lastRawX
        val dy = cy - lastRawY
        val rawSpeed = sqrt(dx * dx + dy * dy) / safeDt
        lastRawX = cx
        lastRawY = cy

        smoothedSpeed = smoothedSpeed * 0.78 + rawSpeed * 0.22
        val followAlpha = (safeDt * 3.5).coerceAtMost(0.35)
        val deltaCenter = sqrt((cx - smoothedX).pow(2) + (cy - smoothedY).pow(2))
        if (deltaCenter > 0.025) {
            smoothedX += (cx - smoothedX) * followAlpha
            smoothedY += (cy - smoothedY) * followAlpha
        }

        val desiredZoom = (minZoom + (maxZoom - minZoom) / (1.0 + smoothedSpeed * 3.2))
            .coerceIn(minZoom, maxZoom)
        val maxStep = maxZoomRatePerSec * safeDt
        if (abs(desiredZoom - currentZoom) > 0.04) {
            currentZoom = if (desiredZoom > currentZoom) {
                (currentZoom + maxStep).coerceAtMost(desiredZoom)
            } else {
                (currentZoom - maxStep).coerceAtLeast(desiredZoom)
            }
        }

        val label = when {
            smoothedSpeed > 0.45 -> "ШИРОКИЙ"
            smoothedSpeed > 0.18 -> "СРЕДНИЙ"
            else -> "КРУПНЫЙ"
        }

        return AutoFrameState(
            centerX = smoothedX.toFloat(),
            centerY = smoothedY.toFloat(),
            targetZoom = (round(currentZoom * 10.0) / 10.0).toFloat(),
            ballSpeed = (round(smoothedSpeed * 100.0) / 100.0).toFloat(),
            modeLabel = label
        )
    }

    fun stepDemo(dt: Double = 0.066): AutoFrameState {
        demoTime += dt
        val speedMod = if (sin(demoTime * 0.45) > 0.25) 2.1 else 0.45
        val x = 0.5 + 0.30 * sin(demoTime * 0.65 * speedMod)
        val y = 0.5 + 0.16 * sin(demoTime * 1.15 * speedMod + 0.8)
        return update(x, y, dt)
    }
}
