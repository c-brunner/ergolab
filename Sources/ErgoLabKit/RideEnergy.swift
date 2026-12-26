// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Adds up the energy of a ride second by second. A bike uses the measured power and the ride time (the calorie
/// model of `PowerMath`); a run uses the measured speed and incline (ACSM, `RunMath`). The rider's weight only
/// matters for runs.
public struct RideEnergy: Sendable, Equatable {
    public private(set) var kilocalories = 0.0
    private var joules = 0.0
    private var seconds = 0.0

    public init() {}

    /// Adds `dt` seconds of riding or running. For runs `inclinePercent` is what the treadmill reports, or the
    /// workout's target when it reports none.
    public mutating func add(sport: Sport, live: BikeSample, targetInclinePercent: Double?,
                             weightKg: Double, seconds dt: TimeInterval) {
        if sport == .running {
            kilocalories += RunMath.kilocalories(speedKmh: live.speedKmh ?? 0,
                                                 inclinePercent: live.inclinePercent ?? targetInclinePercent ?? 0,
                                                 weightKg: weightKg, seconds: dt)
        } else {
            joules += Double(max(live.powerWatts ?? 0, 0)) * dt
            seconds += dt
            kilocalories = PowerMath.kilocalories(joules: joules, seconds: seconds)
        }
    }
}
