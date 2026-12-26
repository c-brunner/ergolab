// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Decides which speed and incline commands a run sends to the treadmill, and lets the rider override the workout.
///
/// The workout drives speed and incline: a command is due when a target changes (new segment, ramp) or after
/// `resend()`. When the rider picks a value inside a segment that has a target for it, that value is overridden: the
/// workout stops sending it, in later segments too, until `followWorkout()`. A pick in a free segment (no target)
/// overrides nothing. Speed and incline are overridden independently.
public struct TreadmillControlPlan: Sendable, Equatable {
    /// What to send now; `nil` means leave that value alone.
    public struct Commands: Sendable, Equatable {
        public var speedKmh: Double?
        public var inclinePercent: Double?
        public var isEmpty: Bool { speedKmh == nil && inclinePercent == nil }
    }

    /// A speed change smaller than this is not sent again (ramps change the target a little every second).
    public static let speedTolerance = 0.1

    public private(set) var speedOverridden = false
    public private(set) var inclineOverridden = false
    private var lastSentSpeed: Double?
    private var lastSentIncline: Double?

    public init() {}

    public var isOverriding: Bool { speedOverridden || inclineOverridden }

    /// The rider picked a speed; `targetSpeedKmh` is the current segment's target, `nil` in a free segment.
    public mutating func noteSpeedPick(targetSpeedKmh: Double?) {
        if targetSpeedKmh != nil { speedOverridden = true }
    }

    /// The rider picked an incline; `targetInclinePercent` is the current segment's target, `nil` if it has none.
    public mutating func noteInclinePick(targetInclinePercent: Double?) {
        if targetInclinePercent != nil { inclineOverridden = true }
    }

    /// Forget what was sent, so the next `commands` call sends the targets again (resume, new segment, skip).
    public mutating func resend() {
        lastSentSpeed = nil
        lastSentIncline = nil
    }

    /// Hands speed and incline back to the workout; the next `commands` call sends its targets again.
    public mutating func followWorkout() {
        speedOverridden = false
        inclineOverridden = false
        resend()
    }

    /// The commands due for the current targets. Overridden values and targets that were already sent give nothing.
    public mutating func commands(targetSpeedKmh: Double?, targetInclinePercent: Double?) -> Commands {
        var out = Commands()
        if let incline = targetInclinePercent, !inclineOverridden, incline != lastSentIncline {
            out.inclinePercent = incline
            lastSentIncline = incline
        }
        if let speed = targetSpeedKmh, !speedOverridden, abs(speed - (lastSentSpeed ?? -1)) >= Self.speedTolerance {
            out.speedKmh = speed
            lastSentSpeed = speed
        }
        return out
    }
}
