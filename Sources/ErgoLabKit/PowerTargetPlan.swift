// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Which target power a bike ride uses when the rider can pick one by hand (the power column on the ride screen).
///
/// The workout's segment target is the default. A pick inside a segment that has a target overrides it, also in later
/// segments, until `followWorkout()`. A pick in a free segment (no workout target) simply becomes the target; it is
/// dropped when a segment with its own target starts, unless an override is active.
public struct PowerTargetPlan: Sendable, Equatable {
    /// The power the rider picked, if any.
    public private(set) var manualWatts: Int?
    /// The rider's pick replaces the workout's targets.
    public private(set) var overridden = false

    public init() {}

    /// The power the bike should be held at: `nil` means free (the rider sets the resistance).
    public func effectiveTarget(workoutTarget: Int?) -> Int? {
        if overridden { return manualWatts }
        return workoutTarget ?? manualWatts
    }

    public mutating func pick(_ watts: Int, workoutTarget: Int?) {
        manualWatts = watts
        if workoutTarget != nil { overridden = true }
    }

    /// Call when a new segment starts.
    public mutating func segmentChanged(workoutTarget: Int?) {
        if !overridden, workoutTarget != nil { manualWatts = nil }
    }

    /// Back to the workout's targets (or to free resistance when the segment has none).
    public mutating func followWorkout() {
        manualWatts = nil
        overridden = false
    }
}

/// The stops of the power column: lowest, highest and step in watts, editable on the Devices tab.
public struct PowerSteps: StoredSettings, Equatable, Sendable {
    public var minWatts = 50
    public var maxWatts = 450
    public var stepWatts = 10

    public static let storageKey = "powerSteps"
    public static let minRange = 0...600
    public static let maxRange = 50...2000
    public static let stepRange = 5...50

    public init() {}

    /// Missing keys keep their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PowerSteps()
        minWatts = try c.decodeIfPresent(Int.self, forKey: .minWatts) ?? d.minWatts
        maxWatts = try c.decodeIfPresent(Int.self, forKey: .maxWatts) ?? d.maxWatts
        stepWatts = try c.decodeIfPresent(Int.self, forKey: .stepWatts) ?? d.stepWatts
    }

    /// Every value inside its allowed range, and the highest at least one step above the lowest.
    public var clamped: PowerSteps {
        var s = self
        s.stepWatts = stepWatts.clamped(to: Self.stepRange)
        s.minWatts = minWatts.clamped(to: Self.minRange)
        s.maxWatts = maxWatts.clamped(to: Self.maxRange)
        if s.maxWatts < s.minWatts + s.stepWatts { s.maxWatts = min(s.minWatts + s.stepWatts, Self.maxRange.upperBound) }
        return s
    }

    /// Lowest first: `minWatts`, `minWatts + step`, ... up to `maxWatts`.
    public var stops: [Int] {
        let s = clamped
        return Array(stride(from: s.minWatts, through: s.maxWatts, by: s.stepWatts))
    }

    public var normalized: PowerSteps { clamped }
}
