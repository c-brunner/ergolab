// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// FTP test protocols.
///
/// Trick: the test workouts are defined in *absolute watts* by running the engine with
/// `ftp: 100`, so "percent of FTP" equals watts. (A ramp test exists precisely because
/// the rider's FTP is unknown or stale.)
public enum FTPTest {
    public static let referenceFTP = 100

    // MARK: Ramp test

    /// Warm-up, then +`stepWatts` every minute until the rider stops.
    public static func rampWorkout(startWatts: Double = 50, stepWatts: Double = 10, steps: Int = 30) -> Workout {
        var segs = [Segment(duration: 180, startIntensity: startWatts * 0.8)]          // 3 min easy spin
        for i in 0..<steps {
            segs.append(Segment(duration: 60, startIntensity: startWatts + Double(i) * stepWatts))
        }
        return Workout(id: "test.ramp", title: "Ramp Test",
                       summary: "Power rises every minute until you can't continue. FTP = 75 % of your best minute.",
                       goal: .test, difficulty: 5, segments: segs)
    }

    /// Best rolling 60-second average of 1 Hz power samples.
    public static func bestMinute(samples: [Int]) -> Double? {
        guard samples.count >= 60 else { return nil }
        var sum = samples[0..<60].reduce(0, +)
        var best = sum
        for i in 60..<samples.count {
            sum += samples[i] - samples[i - 60]
            best = max(best, sum)
        }
        return Double(best) / 60.0
    }

    public static func rampFTP(samples: [Int]) -> Int? {
        bestMinute(samples: samples).map { Int(($0 * 0.75).rounded()) }
    }

    // MARK: 20-minute test

    /// Warm-up (~20 min incl. openers), free 20-minute effort, cool-down.
    /// Warm-up percentages are relative to the rider's *current* FTP estimate.
    public static func twentyMinuteWorkout() -> Workout {
        var segs: [Segment] = [
            Segment(duration: 300, startIntensity: 50, endIntensity: 65)       // progressive spin
        ]
        for _ in 0..<3 {                                                          // 3 × 1 min fast legs
            segs.append(Segment(duration: 60, startIntensity: 85))
            segs.append(Segment(duration: 60, startIntensity: 55))
        }
        segs.append(Segment(duration: 300, startIntensity: 55))                  // easy
        segs.append(Segment(duration: 300, startIntensity: 110))                 // 5 min hard opener
        segs.append(Segment(duration: 300, startIntensity: 50))                  // recover
        segs.append(Segment(duration: 1200, startIntensity: 100, mode: .free))   // the test
        segs.append(Segment(duration: 300, startIntensity: 50, endIntensity: 30))
        return Workout(id: "test.twenty", title: "20-minute FTP Test",
                       summary: "Warm up, then ride 20 minutes as hard as you can pace. FTP = 95 % of your average.",
                       goal: .test, difficulty: 5, segments: segs)
    }

    /// Start of the free 20-minute block, in seconds from the workout start.
    public static func twentyMinuteTestStart() -> TimeInterval {
        var t: TimeInterval = 0
        for s in twentyMinuteWorkout().segments {
            if s.mode == .free { return t }
            t += s.duration
        }
        return t
    }

    /// `samples` = the 1 Hz power of the 20-minute block only.
    public static func twentyMinuteFTP(samples: [Int]) -> Int? {
        guard samples.count >= 1140 else { return nil }          // allow ~1 min of dropouts
        let avg = Double(samples.reduce(0, +)) / Double(samples.count)
        return Int((avg * 0.95).rounded())
    }

    // MARK: Result for a finished test ride

    /// `power` = the whole ride at 1 Hz (missing values as 0). Returns the estimated FTP,
    /// or `nil` if the workout is not a test or the data is too short.
    public static func result(workoutID: String, power: [Int]) -> Int? {
        switch workoutID {
        case "test.ramp":
            return rampFTP(samples: power)
        case "test.twenty":
            let start = Int(twentyMinuteTestStart())
            guard power.count > start else { return nil }
            let end = min(start + 1200, power.count)
            return twentyMinuteFTP(samples: Array(power[start..<end]))
        default:
            return nil
        }
    }
}
