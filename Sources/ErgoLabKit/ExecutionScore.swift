// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// How closely a ride followed the workout's targets: power for bikes, belt speed for treadmills.
///
/// Every recorded second that had a workout target is compared with it (`RideSample.targetPower` /
/// `targetSpeedKmh`, the workout's own target, so a value the rider picked by hand counts as a deviation).
/// A second earns full credit within `tolerance` (5 %) of the target and less the further away it is, down to nothing at
/// `zeroCreditError` (25 %). The score is the average credit, 0 to 100. The seconds right after a big jump of the target
/// (a new segment) are not counted: the bike and the rider need a few seconds to get there.
public struct ExecutionScore: Sendable, Equatable {
    /// 0 to 100.
    public var score: Int
    /// Share of the scored time within the tolerance, 0 to 1.
    public var withinToleranceShare: Double
    /// Average of (actual - target) / target over the scored time, in percent: positive = above the target.
    public var averageDeviationPercent: Double
    /// Seconds that were compared (settling seconds and seconds without a target are not included).
    public var scoredSeconds: Int

    public static let tolerance = 0.05
    public static let zeroCreditError = 0.25
    /// A change of the target by more than this share starts a settling period.
    public static let jump = 0.10
    /// Fewer scored seconds than this give no score.
    public static let minimumSeconds = 60

    /// Seconds to ignore after a jump of the target.
    public static func settleSeconds(for sport: Sport) -> Int { sport == .running ? 6 : 8 }

    public var label: String {
        switch score {
        case 90...: "Excellent"
        case 75..<90: "Good"
        case 60..<75: "Fair"
        default: "Needs work"
        }
    }

    /// `nil` when the ride had no (or too little) targeted time, for example a free ride or a ride from an older version.
    public static func evaluate(samples: [RideSample], sport: Sport) -> ExecutionScore? {
        let settle = settleSeconds(for: sport)
        var previous: Double?
        var settling = 0
        var credit = 0.0, within = 0, deviation = 0.0, counted = 0

        for sample in samples {
            let target: Double? = sport == .running ? sample.targetSpeedKmh : sample.targetPower.map(Double.init)
            guard let target, target >= 1 else { previous = nil; settling = 0; continue }
            if let last = previous {
                if abs(target - last) / max(last, 1) > jump { settling = settle }
            } else {
                settling = settle
            }
            previous = target
            if settling > 0 { settling -= 1; continue }

            let actual: Double = sport == .running ? (sample.speedKmh ?? 0) : Double(sample.power ?? 0)
            let error = abs(actual - target) / target
            let share = min(max(1 - max(0, error - tolerance) / (zeroCreditError - tolerance), 0), 1)
            credit += share
            if error <= tolerance { within += 1 }
            deviation += (actual - target) / target
            counted += 1
        }

        guard counted >= minimumSeconds else { return nil }
        let n = Double(counted)
        return ExecutionScore(score: Int((credit / n * 100).rounded()),
                              withinToleranceShare: Double(within) / n,
                              averageDeviationPercent: deviation / n * 100,
                              scoredSeconds: counted)
    }
}
