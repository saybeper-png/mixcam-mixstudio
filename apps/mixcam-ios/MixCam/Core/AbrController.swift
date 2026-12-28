import Foundation

/// Adaptive Bitrate (ABR) controller with hysteresis for SRT mobile uplink.
/// Steps down bitrate when RTT spikes or frame drops rise, and recovers gradually when stable.
public struct AbrController: Sendable {
    public static let bitrateStepsBps: [Int] = [2_500_000, 4_000_000, 6_000_000, 10_000_000]

    private var stepIndex: Int
    private var stableTicks: Int = 0

    public init(initialBitrateBps: Int = 6_000_000) {
        if let idx = Self.bitrateStepsBps.firstIndex(where: { $0 >= initialBitrateBps }) {
            self.stepIndex = idx
        } else {
            self.stepIndex = Self.bitrateStepsBps.count - 1
        }
    }

    public var currentBitrateBps: Int {
        Self.bitrateStepsBps[stepIndex]
    }

    /// Updates ABR state from telemetry and returns the new target bitrate if changed.
    public mutating func update(rttMs: Double, fpsDrop: Double) -> Int? {
        if rttMs >= 120.0 || fpsDrop >= 8.0 {
            stableTicks = 0
            if stepIndex > 0 {
                stepIndex -= 1
                return currentBitrateBps
            }
            return nil
        }

        if rttMs <= 35.0 && fpsDrop <= 1.0 {
            stableTicks += 1
            if stableTicks >= 5 && stepIndex < Self.bitrateStepsBps.count - 1 {
                stableTicks = 0
                stepIndex += 1
                return currentBitrateBps
            }
        } else {
            stableTicks = 0
        }
        return nil
    }
}
