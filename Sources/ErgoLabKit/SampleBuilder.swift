// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// What one second of a ride records, and the number the plan chart draws for it. The two sports differ here and
/// nowhere else in the recording, so the rule lives in one tested place instead of `isRun` branches in the session.
public enum SampleBuilder {
    /// The recorded second. `distanceMeters` is the distance so far (the ride screen's). Runs record the incline and the
    /// workout's own target speed; bike rides record the workout's own target power. The target is the workout's, not
    /// what the rider picked, so a pick counts as a deviation in the execution score.
    public static func sample(sport: Sport, live: BikeSample, distanceMeters: Double, state: EngineState) -> RideSample {
        let running = sport == .running
        return RideSample(power: live.powerWatts,
                          cadence: live.cadenceRpm.map { Int($0.rounded()) },
                          speedKmh: live.speedKmh,
                          distanceMeters: distanceMeters,
                          heartRate: live.heartRate,
                          inclinePercent: running ? live.inclinePercent : nil,
                          targetPower: running ? nil : state.targetWatts,
                          targetSpeedKmh: running ? state.targetSpeedKmh : nil)
    }

    /// The achieved intensity in the plan chart's own unit: power as % of FTP for a bike, belt speed as % of the
    /// threshold speed for a run. `nil` when nothing was measured.
    public static func achievedPercent(sport: Sport, live: BikeSample, ftp: Int, thresholdSpeedKmh: Double) -> Double? {
        if sport == .running {
            return live.speedKmh.map { $0 / max(thresholdSpeedKmh, 0.1) * 100 }
        }
        return live.powerWatts.map { Double($0) / Double(max(ftp, 1)) * 100 }
    }
}
