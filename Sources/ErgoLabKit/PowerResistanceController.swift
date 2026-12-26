// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Reaches a target power on a bike that can only be steered by its resistance level (R-Q002).
///
/// At a steady cadence the power of such a bike is proportional to resistance × cadence
/// (`power ≈ gain × level × cadence`; about 0.05 on the R-Q002). The controller therefore works
/// **every second**:
///  1. it computes the level the model says gives the target at the current (3 s smoothed) cadence,
///     `level = target / (gain × cadence)`, so cadence changes and new segment targets are followed at once;
///  2. it moves at most `maxStep` levels per second toward that level, and ignores differences below
///     `hysteresis` levels, so cadence noise does not make the level flutter;
///  3. it keeps the gain right by learning it from what the bike really delivers, but only from power
///     measured `calibrateAfter` seconds after the last change (the power lags a resistance change by
///     several seconds; reacting to that stale power is what made the old loop run away).
/// It does nothing while the rider is not pedalling or in free segments (no target).
public struct PowerResistanceController: Sendable {
    public private(set) var gain: Double
    public let range: ClosedRange<Int>
    public var minCadence: Double
    public var calibrateAfter: Int
    public var maxStep: Int
    public var hysteresis: Double
    public var learnsGain: Bool

    public init(range: ClosedRange<Int> = 1...80, settings: ResistanceControlSettings) {
        let s = settings.clamped
        self.init(range: range, initialGain: s.initialGain, minCadence: s.minCadence,
                  calibrateAfter: s.calibrateAfter, maxStep: s.maxStep, hysteresis: s.hysteresis)
        self.learnsGain = s.learnsGain
    }

    private var powers: [Double] = []
    private var cadences: [Double] = []
    private var sinceChange = 99
    private var lastCommanded: Int?

    public static let gainLimits = 0.015...0.15

    public init(range: ClosedRange<Int> = 1...80, initialGain: Double = 0.05, minCadence: Double = 20,
                calibrateAfter: Int = 8, maxStep: Int = 4, hysteresis: Double = 0.6) {
        self.range = range
        self.gain = initialGain.clamped(to: Self.gainLimits)
        self.minCadence = minCadence
        self.calibrateAfter = calibrateAfter
        self.maxStep = maxStep
        self.hysteresis = hysteresis
        self.learnsGain = true
    }

    /// Call once per second with the live values. Returns the level to command, or `nil` to leave it.
    public mutating func update(targetWatts: Int?, power: Double, cadence: Double, reportedLevel: Int?) -> Int? {
        sinceChange += 1
        powers.append(power); cadences.append(cadence)
        if powers.count > 4 { powers.removeFirst() }
        if cadences.count > 3 { cadences.removeFirst() }

        guard let target = targetWatts, target > 0 else { return nil }
        guard cadence >= minCadence else { return nil }

        // The level the bike is at: what we commanded; the reported value takes over once it has had time
        // to arrive (and corrects us if the bike did not apply a command).
        var current = lastCommanded ?? reportedLevel
        if let reported = reportedLevel, sinceChange >= 4 { current = reported }
        guard let current else { return nil }

        // 3. Learn the gain from settled data.
        if learnsGain, sinceChange >= calibrateAfter, powers.count >= 4, let level = reportedLevel, level >= 5 {
            let avgPower = powers.reduce(0, +) / Double(powers.count)
            let avgCadence = cadences.reduce(0, +) / Double(cadences.count)
            if avgPower >= 15, avgCadence >= 30 {
                let sample = avgPower / (Double(level) * avgCadence)
                gain = (0.7 * gain + 0.3 * sample).clamped(to: Self.gainLimits)
            }
        }

        // 1. + 2. Level from the model, limited per second.
        let smoothedCadence = cadences.reduce(0, +) / Double(cadences.count)
        let desired = Double(target) / (gain * smoothedCadence)
        guard abs(desired - Double(current)) >= hysteresis else { return nil }
        var proposed = Int(desired.rounded())
        proposed = min(max(proposed, current - maxStep), current + maxStep)
        proposed = proposed.clamped(to: range)
        guard proposed != current else { return nil }

        sinceChange = 0
        lastCommanded = proposed
        return proposed
    }

    // MARK: Advice only (bikes whose resistance the app cannot set)

    private var lastReported: Int?

    /// Like `update`, but nothing is commanded: returns the level the rider should set on the bike, or `nil`
    /// when the bike is already within 1.5 levels of it. The gain is learned from the level the bike
    /// reports, so the advice improves as the rider follows it.
    public mutating func advise(targetWatts: Int?, power: Double, cadence: Double, reportedLevel: Int?) -> Int? {
        sinceChange += 1
        if reportedLevel != lastReported { sinceChange = 0; lastReported = reportedLevel }
        powers.append(power); cadences.append(cadence)
        if powers.count > 4 { powers.removeFirst() }
        if cadences.count > 3 { cadences.removeFirst() }

        guard let target = targetWatts, target > 0, cadence >= minCadence, let level = reportedLevel else { return nil }
        if learnsGain, sinceChange >= calibrateAfter, powers.count >= 4, level >= 5 {
            let avgPower = powers.reduce(0, +) / Double(powers.count)
            let avgCadence = cadences.reduce(0, +) / Double(cadences.count)
            if avgPower >= 15, avgCadence >= 30 {
                gain = (0.7 * gain + 0.3 * avgPower / (Double(level) * avgCadence)).clamped(to: Self.gainLimits)
            }
        }
        let desired = Double(target) / (gain * (cadences.reduce(0, +) / Double(cadences.count)))
        guard abs(desired - Double(level)) >= 1.5 else { return nil }
        return Int(desired.rounded()).clamped(to: range)
    }
}
