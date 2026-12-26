// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Keeps the recorded samples in step with the time the ride was really active.
///
/// The ride records one sample per second, and a ride's duration is its number of samples. The tick that
/// records them does not run exactly once per second: it is a little late every time, and iOS suspends it
/// completely while the screen is locked or the app is in the background. Counting ticks therefore lost time
/// (a 30 minute workout was saved as 28:45). The clock instead adds up the real time and says how many
/// samples are due, so a late tick records the seconds it missed.
public struct RideClock: Sendable, Equatable {
    /// Real time spent riding (not paused), including the part of a second not yet recorded.
    public private(set) var activeSeconds: TimeInterval = 0
    /// Samples recorded so far.
    public private(set) var recorded = 0

    public init() {}

    /// Adds `dt` seconds of riding and returns how many samples have to be appended now.
    /// The remainder (less than a second) is carried over, also across a pause.
    public mutating func advance(by dt: TimeInterval) -> Int {
        activeSeconds += max(dt, 0)
        let due = Int(activeSeconds)
        let missing = max(due - recorded, 0)
        recorded += missing
        return missing
    }
}
