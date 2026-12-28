package com.mixcam.android.core

/**
 * Adaptive Bitrate (ABR) controller with hysteresis for SRT mobile uplink.
 * Steps down bitrate when RTT spikes or frame drops rise, and recovers gradually when stable.
 */
class AbrController(initialBitrateBps: Int = 6_000_000) {
    private val steps = intArrayOf(2_500_000, 4_000_000, 6_000_000, 10_000_000)
    private var stepIndex: Int = steps.indexOfFirst { it >= initialBitrateBps }.let { if (it >= 0) it else steps.lastIndex }
    private var stableTicks: Int = 0

    val currentBitrateBps: Int
        get() = steps[stepIndex]

    /** Updates ABR state from telemetry and returns the new target bitrate if changed. */
    fun update(rttMs: Double, fpsDrop: Double): Int? {
        if (rttMs >= 120.0 || fpsDrop >= 8.0) {
            stableTicks = 0
            if (stepIndex > 0) {
                stepIndex -= 1
                return currentBitrateBps
            }
            return null
        }

        if (rttMs <= 35.0 && fpsDrop <= 1.0) {
            stableTicks += 1
            if (stableTicks >= 5 && stepIndex < steps.lastIndex) {
                stableTicks = 0
                stepIndex += 1
                return currentBitrateBps
            }
        } else {
            stableTicks = 0
        }
        return null
    }
}
