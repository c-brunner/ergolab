// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// The planned pace of a distance segment, to give it a nominal time. The time is used for the width of the segment in the
/// chart, for the estimated duration and energy and for the plan time of the engine; the segment itself ends by distance.
public enum NominalPace {
    /// Runs: the speed of the segment's average intensity (the rider's threshold speed times the percentage); free runs
    /// count as 70 % of the threshold. Bikes: 25 km/h at 70 % FTP, scaled with the cube root of the power (air
    /// resistance dominates on the flat), 10 to 45 km/h; free rides count as 20 km/h.
    public static func speedKmh(of segment: Segment, sport: Sport, thresholdSpeedKmh: Double) -> Double {
        if sport == .running {
            let percent = segment.mode == .free ? 70 : segment.averageIntensity
            return max(RunMath.speedKmh(percent: percent, threshold: thresholdSpeedKmh), 1)
        }
        if segment.mode == .free { return 20 }
        return min(max(25 * cbrt(max(segment.averageIntensity, 1) / 70), 10), 45)
    }

    /// Whole seconds (at least the shortest segment) that `meters` take at the planned pace.
    public static func seconds(forMeters meters: Double, segment: Segment, sport: Sport, thresholdSpeedKmh: Double) -> TimeInterval {
        let speed = speedKmh(of: segment, sport: sport, thresholdSpeedKmh: thresholdSpeedKmh) / 3.6
        return max((meters / speed).rounded(), WorkoutValidation.minSegmentSeconds)
    }

    /// A good starting length for a time segment that becomes a distance segment: what it covers at the planned pace,
    /// rounded to `step` metres (at least one step).
    public static func meters(forSeconds seconds: TimeInterval, segment: Segment, sport: Sport, thresholdSpeedKmh: Double, step: Double) -> Double {
        let speed = speedKmh(of: segment, sport: sport, thresholdSpeedKmh: thresholdSpeedKmh) / 3.6
        return max((seconds * speed / step).rounded() * step, step)
    }
}

public extension Segment {
    /// This segment as a distance segment of `meters`, with the nominal time at the planned pace.
    func withDistance(_ meters: Double, sport: Sport, thresholdSpeedKmh: Double) -> Segment {
        var copy = self
        copy.distanceMeters = meters
        copy.duration = NominalPace.seconds(forMeters: meters, segment: self, sport: sport, thresholdSpeedKmh: thresholdSpeedKmh)
        return copy
    }
}
