// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Detects a bike that accepts resistance commands (and answers SUCCESS) without ever changing its
/// resistance, like the R-Q002 in the bench tests. The ride reports each command and every second's
/// reported level; when three clearly different commands show no change while the rider is pedalling, the verdict
/// becomes `.unresponsive` and the app switches to telling the rider which level to set on the bike.
/// A single observed change makes the verdict `.responsive` for good.
public struct ResistanceEffectMonitor: Sendable {
    public enum Verdict: Equatable, Sendable { case unknown, responsive, unresponsive }

    /// Pedalling seconds to wait for a reaction after a command.
    public var window: Int
    public var failuresNeeded: Int
    public var minChange: Int
    public var minCadence: Double
    /// A command only counts as a test when it differs from the reported level by at least this much;
    /// asking for (almost) the level the bike already shows proves nothing.
    public var minGap: Int

    public private(set) var verdict: Verdict = .unknown
    private var baseline: Int?
    private var waited = 0
    private var failures = 0

    public init(window: Int = 10, failuresNeeded: Int = 3, minChange: Int = 1, minCadence: Double = 20, minGap: Int = 3) {
        self.minGap = minGap
        self.window = window; self.failuresNeeded = failuresNeeded
        self.minChange = minChange; self.minCadence = minCadence
    }

    /// Call whenever a resistance command is sent. A command sent while another is still being judged
    /// keeps the original baseline, so a steady stream of commands cannot postpone the verdict forever.
    public mutating func commandSent(commandedLevel: Int, reportedLevel: Int?) {
        guard verdict == .unknown, baseline == nil, let level = reportedLevel,
              abs(commandedLevel - level) >= minGap else { return }
        baseline = level
        waited = 0
    }

    @discardableResult
    public mutating func update(reportedLevel: Int?, cadence: Double) -> Verdict {
        guard verdict == .unknown, let before = baseline, let level = reportedLevel else { return verdict }
        if abs(level - before) >= minChange {
            verdict = .responsive
            baseline = nil
            return verdict
        }
        guard cadence >= minCadence else { return verdict }          // not pedalling: nothing to judge
        waited += 1
        if waited >= window {
            failures += 1
            baseline = nil
            if failures >= failuresNeeded { verdict = .unresponsive }
        }
        return verdict
    }
}
