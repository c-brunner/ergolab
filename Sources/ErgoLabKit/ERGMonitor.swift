// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Watches whether the bike really holds the target power in ERG mode.
///
/// Some bikes accept target-power commands (and answer SUCCESS) without changing the resistance. The ride
/// feeds this one measurement per second; when the measured power stays far from the target for
/// `window` seconds in a row, it reports `.notFollowing`, and the ride switches to steering the
/// resistance itself (`ResistanceController`). The verdict then stays for the rest of the ride.
public struct ERGMonitor: Sendable {
    public enum Verdict: Equatable, Sendable { case unknown, following, notFollowing }

    /// Seconds after a target change that are ignored (the bike needs time to react).
    public var grace: Int
    /// Consecutive seconds out of tolerance needed to give up on ERG.
    public var window: Int
    public var relativeTolerance: Double
    /// Never stricter than this many watts (low targets).
    public var absoluteToleranceWatts: Double
    public var minCadence: Double

    public private(set) var verdict: Verdict = .unknown
    private var lastTarget: Int?
    private var sinceChange = 0
    private var badSeconds = 0

    public init(grace: Int = 10, window: Int = 12, relativeTolerance: Double = 0.25,
                absoluteToleranceWatts: Double = 8, minCadence: Double = 40) {
        self.grace = grace; self.window = window; self.relativeTolerance = relativeTolerance
        self.absoluteToleranceWatts = absoluteToleranceWatts; self.minCadence = minCadence
    }

    @discardableResult
    public mutating func update(targetWatts: Int?, measuredWatts: Double, cadence: Double) -> Verdict {
        guard verdict != .notFollowing else { return verdict }      // sticky
        guard let target = targetWatts, target > 0 else {
            lastTarget = nil; sinceChange = 0; badSeconds = 0
            return verdict
        }
        if target != lastTarget {                                   // new step: give the bike time
            lastTarget = target; sinceChange = 0; badSeconds = 0
        }
        sinceChange += 1
        guard cadence >= minCadence, sinceChange > grace else { return verdict }

        let allowed = max(relativeTolerance * Double(target), absoluteToleranceWatts)
        if abs(measuredWatts - Double(target)) > allowed {
            badSeconds += 1
            if badSeconds >= window { verdict = .notFollowing }
        } else {
            badSeconds = 0
            verdict = .following
        }
        return verdict
    }
}
