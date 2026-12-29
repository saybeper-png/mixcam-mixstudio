import Foundation

public struct AutoFrameState: Sendable, Equatable {
    public let centerX: Double      // 0...1 normalized
    public let centerY: Double      // 0...1 normalized
    public let targetZoom: Double   // 1.0...2.5
    public let ballSpeed: Double    // normalized units / sec
    public let modeLabel: String    // "ШИРОКИЙ" | "СРЕДНИЙ" | "КРУПНЫЙ"

    public init(centerX: Double, centerY: Double, targetZoom: Double, ballSpeed: Double, modeLabel: String) {
        self.centerX = centerX
        self.centerY = centerY
        self.targetZoom = targetZoom
        self.ballSpeed = ballSpeed
        self.modeLabel = modeLabel
    }
}

/// Velocity-reactive Virtual PTZ auto-framing controller (Stage 1 MVP).
/// Smoothly tracks ball + nearby players centroid and adjusts zoom inversely
/// to ball speed (fast pass -> zoom out to keep context, slow battle -> zoom in).
public final class AutoFramingController: @unchecked Sendable {
    public var minZoom: Double = 1.0
    public var maxZoom: Double = 2.2
    public var maxZoomRatePerSec: Double = 0.55

    private let lock = NSLock()
    private var smoothedX: Double = 0.5
    private var smoothedY: Double = 0.5
    private var lastRawX: Double = 0.5
    private var lastRawY: Double = 0.5
    private var smoothedSpeed: Double = 0.0
    private var currentZoom: Double = 1.0
    private var demoTime: Double = 0.0

    public init() {}

    public func reset() {
        lock.lock()
        smoothedX = 0.5
        smoothedY = 0.5
        lastRawX = 0.5
        lastRawY = 0.5
        smoothedSpeed = 0.0
        currentZoom = minZoom
        demoTime = 0.0
        lock.unlock()
    }

    /// Feed a detected target point (normalized 0...1) and elapsed seconds `dt`.
    public func update(targetX: Double, targetY: Double, dt: Double) -> AutoFrameState {
        let safeDt = max(0.016, min(0.5, dt))
        let clampedX = max(0.05, min(0.95, targetX))
        let clampedY = max(0.05, min(0.95, targetY))

        lock.lock()
        defer { lock.unlock() }

        let dx = clampedX - lastRawX
        let dy = clampedY - lastRawY
        let rawSpeed = sqrt(dx * dx + dy * dy) / safeDt
        lastRawX = clampedX
        lastRawY = clampedY

        // Exponential smoothing (lightweight Kalman approximation)
        smoothedSpeed = smoothedSpeed * 0.78 + rawSpeed * 0.22
        let followAlpha = min(0.35, safeDt * 3.5)
        let deltaCenter = sqrt(pow(clampedX - smoothedX, 2) + pow(clampedY - smoothedY, 2))
        if deltaCenter > 0.025 { // deadzone prevents micro-jitter
            smoothedX += (clampedX - smoothedX) * followAlpha
            smoothedY += (clampedY - smoothedY) * followAlpha
        }

        // Fast ball -> zoom OUT (wide); slow ball -> zoom IN (tight)
        let desiredZoom = max(minZoom, min(maxZoom, minZoom + (maxZoom - minZoom) / (1.0 + smoothedSpeed * 3.2)))
        let maxStep = maxZoomRatePerSec * safeDt
        if abs(desiredZoom - currentZoom) > 0.04 {
            if desiredZoom > currentZoom {
                currentZoom = min(desiredZoom, currentZoom + maxStep)
            } else {
                currentZoom = max(desiredZoom, currentZoom - maxStep)
            }
        }

        let label: String
        if smoothedSpeed > 0.45 {
            label = "ШИРОКИЙ"
        } else if smoothedSpeed > 0.18 {
            label = "СРЕДНИЙ"
        } else {
            label = "КРУПНЫЙ"
        }

        return AutoFrameState(
            centerX: smoothedX,
            centerY: smoothedY,
            targetZoom: (currentZoom * 10.0).rounded() / 10.0,
            ballSpeed: (smoothedSpeed * 100.0).rounded() / 100.0,
            modeLabel: label
        )
    }

    /// Generates a realistic alternating fast-pass / slow-duel demo trajectory
    /// for previewing the Virtual PTZ framing overlay on device.
    public func stepDemo(dt: Double = 0.066) -> AutoFrameState {
        lock.lock()
        demoTime += dt
        let t = demoTime
        lock.unlock()

        // Alternating fast counterattack wave and slower midfield battle
        let speedMod = (sin(t * 0.45) > 0.25) ? 2.1 : 0.45
        let x = 0.5 + 0.30 * sin(t * 0.65 * speedMod)
        let y = 0.5 + 0.16 * sin(t * 1.15 * speedMod + 0.8)
        return update(targetX: x, targetY: y, dt: dt)
    }
}
