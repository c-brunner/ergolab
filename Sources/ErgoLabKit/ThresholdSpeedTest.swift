// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Threshold speed test for treadmill runs: the counterpart of the FTP tests.
///
/// Protocol (the 30-minute time trial): warm up, then run 30 minutes as hard as you can hold evenly, choosing the belt
/// speed yourself (a free segment). Threshold speed = the average speed of the **last 20 minutes** of that block; the
/// first 10 minutes are for settling into the effort. The warm-up percentages are relative to the rider's *current*
/// threshold speed, like the FTP tests' warm-ups.
public enum ThresholdSpeedTest {
    public static let workoutID = "test.threshold"
    /// Length of the free block and of the part that counts, in seconds.
    public static let blockSeconds = 1800
    public static let countedSeconds = 1200
    /// A result needs this much of the block recorded (about a minute of dropouts is allowed).
    static let minimumBlockSeconds = 1740

    public static func workout() -> Workout {
        var segs: [Segment] = [
            Segment(duration: 480, startIntensity: 60, endIntensity: 75),        // progressive jog
        ]
        for _ in 0..<2 {                                                          // 2 x 1 min at threshold pace
            segs.append(Segment(duration: 60, startIntensity: 95))
            segs.append(Segment(duration: 60, startIntensity: 65))
        }
        segs.append(Segment(duration: 180, startIntensity: 60))                  // easy
        segs.append(Segment(duration: TimeInterval(blockSeconds), startIntensity: 100, mode: .free))   // the test
        segs.append(Segment(duration: 300, startIntensity: 60, endIntensity: 40))
        return Workout(id: workoutID, title: "30-minute Threshold Speed Test",
                       summary: "Warm up, then run 30 minutes as fast as you can hold evenly, setting the speed yourself. Threshold speed = your average over the last 20 minutes.",
                       goal: .test, difficulty: 5, segments: segs, sport: .running)
    }

    /// Start of the free 30-minute block, in seconds from the workout start.
    public static func blockStart() -> TimeInterval {
        var t: TimeInterval = 0
        for s in workout().segments {
            if s.mode == .free { return t }
            t += s.duration
        }
        return t
    }

    /// The estimated threshold speed in km/h (to 0.1), from the belt speed of the whole run at 1 Hz (missing values as 0).
    /// `nil` when this is not the test or the block was not run (nearly) to the end.
    public static func result(workoutID id: String, speedKmh: [Double]) -> Double? {
        guard id == workoutID else { return nil }
        let start = Int(blockStart())
        guard speedKmh.count > start else { return nil }
        let block = Array(speedKmh[start..<min(start + blockSeconds, speedKmh.count)])
        guard block.count >= minimumBlockSeconds else { return nil }
        let counted = block.suffix(countedSeconds)
        let average = counted.reduce(0, +) / Double(counted.count)
        guard average > 0 else { return nil }
        return (average * 10).rounded() / 10
    }
}
