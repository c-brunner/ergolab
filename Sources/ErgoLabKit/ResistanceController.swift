// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Calibration-free fallback for bikes that accept resistance commands but not a target power (no ERG).
///
/// Every few seconds the ride feeds it the recent average power and cadence. It nudges the resistance
/// level toward the target: power is roughly proportional to the resistance level at a steady cadence,
/// so the step is proportional to the error, damped (60 %) and limited to `maxStep` levels so the
/// pedals never jump. It does nothing while the rider is not pedalling, so it cannot wind up.
public struct ResistanceController: Sendable {
    public private(set) var level: Double
    public let range: ClosedRange<Double>
    public var tolerance: Double
    public var maxStep: Double
    public var minCadence: Double

    public init(startLevel: Double, range: ClosedRange<Double>,
                tolerance: Double = 0.06, maxStep: Double = 3, minCadence: Double = 20) {
        self.range = range
        self.level = startLevel.clamped(to: range).rounded()
        self.tolerance = tolerance
        self.maxStep = maxStep
        self.minCadence = minCadence
    }

    /// Returns the new level if it changed, `nil` if the resistance should stay as it is.
    public mutating func update(targetWatts: Int, measuredWatts: Double, cadence: Double) -> Double? {
        guard targetWatts > 0, cadence >= minCadence else { return nil }
        let target = Double(targetWatts)
        if abs(measuredWatts - target) <= target * tolerance { return nil }

        let ratio = measuredWatts > 1 ? target / measuredWatts : 2
        var proposed = level * (1 + (ratio - 1) * 0.6)
        proposed = min(max(proposed, level - maxStep), level + maxStep).rounded()
        if proposed == level { proposed = level + (ratio > 1 ? 1 : -1) }   // always move at least one level
        proposed = proposed.clamped(to: range)

        guard proposed != level else { return nil }
        level = proposed
        return proposed
    }
}
