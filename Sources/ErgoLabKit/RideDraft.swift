// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// A snapshot of a ride in progress, written to disk every few seconds so a crash, a kill by the system
/// or an empty phone battery does not lose the ride. On the next launch the app offers to save it.
public struct RideDraft: Codable, Equatable, Sendable {
    /// The whole workout is stored (not just its id) so custom workouts that were edited or deleted
    /// afterwards can still be recovered.
    public var workout: Workout
    /// The FTP the ride was run against (100 W for the ramp test, which is defined in absolute watts).
    public var ftp: Int
    public var start: Date
    public var samples: [RideSample]
    public var calories: Int
    public var savedAt: Date
    /// Running: the threshold speed the ride was run against (km/h); `nil` for bikes and older drafts.
    public var thresholdSpeedKmh: Double?

    public init(workout: Workout, ftp: Int, start: Date, samples: [RideSample], calories: Int, savedAt: Date = Date(),
                thresholdSpeedKmh: Double? = nil) {
        self.thresholdSpeedKmh = thresholdSpeedKmh
        self.workout = workout
        self.ftp = ftp
        self.start = start
        self.samples = samples
        self.calories = calories
        self.savedAt = savedAt
    }

    /// Rides shorter than this are not worth recovering.
    public static let minimumSamples = 30

    public var isWorthSaving: Bool { samples.count >= Self.minimumSamples }

    /// True when the ride this draft belongs to is saved already: a stored ride starts at the same moment. Such a draft is a
    /// leftover (written after the ride was saved) and must not be offered for recovery.
    public func isAlreadySaved(inRidesStartingAt starts: [Date]) -> Bool {
        starts.contains { abs($0.timeIntervalSince(start)) < 1 }
    }

    public var recording: RideRecording {
        RideRecording(start: start, samples: samples, calories: calories, sport: workout.sport)
    }

    public static func decode(_ data: Data) -> RideDraft? {
        try? JSONDecoder().decode(RideDraft.self, from: data)
    }

    public func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }
}
