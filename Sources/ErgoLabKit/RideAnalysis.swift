// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Everything the ride summary needs that is calculated from the samples, worked out once.
///
/// The samples of a saved ride are stored as one JSON blob; decoding it takes a noticeable time for a long ride, so a
/// screen decodes it once (off the main thread) into this value instead of once per number it shows.
public struct RideAnalysis: Sendable {
    public let samples: [RideSample]
    public let sport: Sport
    /// Runs: metres climbed and descended, calculated from speed x incline; 0 for bikes.
    public let ascent: Double
    public let descent: Double
    /// Runs: the average incline in percent, `nil` for bikes and for runs without incline.
    public let averageIncline: Double?
    public let maxSpeedKmh: Double?
    /// `nil` for free rides and rides without recorded targets.
    public let execution: ExecutionScore?

    public var hasIncline: Bool { averageIncline != nil }

    public init(samples: [RideSample], sport: Sport) {
        self.samples = samples
        self.sport = sport
        let recording = RideRecording(start: Date(timeIntervalSince1970: 0), samples: samples, calories: 0, sport: sport)
        if sport == .running {
            let elevation = recording.elevation
            ascent = elevation.ascent
            descent = elevation.descent
            averageIncline = recording.inclineSummary?.average
        } else {
            ascent = 0
            descent = 0
            averageIncline = nil
        }
        maxSpeedKmh = samples.compactMap(\.speedKmh).max()
        execution = ExecutionScore.evaluate(samples: samples, sport: sport)
    }

    /// Decodes the stored samples (an unreadable blob gives an empty ride) and analyses them.
    public static func decode(_ data: Data, sport: Sport) -> RideAnalysis {
        let samples = SampleCodec.decode(data)
        return RideAnalysis(samples: samples, sport: sport)
    }
}
