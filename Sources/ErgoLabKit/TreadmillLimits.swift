// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Speed and incline limits for the treadmill, editable under the Devices tab.
///
/// Where a limit comes from, strongest first: the value the rider set, the range the connected treadmill reports,
/// the range it reported the last time it was connected (so the workout editor knows it while disconnected), and
/// finally a default (0...20 km/h, -6...40 %, the NordicTrack X16).
public struct TreadmillLimits: StoredSettings, Equatable, Sendable {
    /// Set by the rider; `nil` follows the treadmill.
    public var speedMin: Double?
    public var speedMax: Double?
    public var inclineMin: Double?
    public var inclineMax: Double?
    /// Width of one button in the speed and incline columns of the ride screen; `nil` uses the defaults
    /// (`QuickSteps.speedStepKmh`, `QuickSteps.inclineStepPercent`).
    public var speedStep: Double?
    public var inclineStep: Double?
    /// What the treadmill reported when it was last connected.
    public var lastReportedSpeed: ClosedRange<Double>?
    public var lastReportedIncline: ClosedRange<Double>?

    public static let storageKey = "treadmillLimits"
    public static let defaultSpeed: ClosedRange<Double> = 0...20
    public static let defaultIncline: ClosedRange<Double> = -6...40
    /// What the settings screen allows.
    public static let speedBounds: ClosedRange<Double> = 0...30
    public static let inclineBounds: ClosedRange<Double> = -15...60
    /// Allowed button widths (km/h and %).
    public static let speedStepBounds: ClosedRange<Double> = 0.5...5
    public static let inclineStepBounds: ClosedRange<Double> = 0.5...10

    public init() {}

    /// Belt speed limits in km/h. `reported` is the live range of the connected treadmill, if any.
    public func speedRange(reported: ClosedRange<Double>? = nil) -> ClosedRange<Double> {
        Self.resolve(min: speedMin, max: speedMax, live: reported, stored: lastReportedSpeed,
                     fallback: Self.defaultSpeed, bounds: Self.speedBounds)
    }

    /// Incline limits in percent (negative = decline).
    public func inclineRange(reported: ClosedRange<Double>? = nil) -> ClosedRange<Double> {
        Self.resolve(min: inclineMin, max: inclineMax, live: reported, stored: lastReportedIncline,
                     fallback: Self.defaultIncline, bounds: Self.inclineBounds)
    }

    /// Button width of the speed column in km/h.
    public var speedStepWidth: Double {
        Swift.min(Swift.max(speedStep ?? QuickSteps.speedStepKmh, Self.speedStepBounds.lowerBound), Self.speedStepBounds.upperBound)
    }

    /// Button width of the incline column in percent.
    public var inclineStepWidth: Double {
        Swift.min(Swift.max(inclineStep ?? QuickSteps.inclineStepPercent, Self.inclineStepBounds.lowerBound), Self.inclineStepBounds.upperBound)
    }

    public var hasOverrides: Bool { [speedMin, speedMax, inclineMin, inclineMax, speedStep, inclineStep].contains { $0 != nil } }
    public var hasReported: Bool { lastReportedSpeed != nil || lastReportedIncline != nil }

    public mutating func resetOverrides() {
        speedMin = nil; speedMax = nil; inclineMin = nil; inclineMax = nil; speedStep = nil; inclineStep = nil
    }

    private static func resolve(min lo: Double?, max hi: Double?, live: ClosedRange<Double>?, stored: ClosedRange<Double>?,
                                fallback: ClosedRange<Double>, bounds: ClosedRange<Double>) -> ClosedRange<Double> {
        func clamp(_ v: Double) -> Double { Swift.min(Swift.max(v, bounds.lowerBound), bounds.upperBound) }
        let lower = clamp(lo ?? live?.lowerBound ?? stored?.lowerBound ?? fallback.lowerBound)
        let upper = clamp(hi ?? live?.upperBound ?? stored?.upperBound ?? fallback.upperBound)
        return lower <= upper ? lower...upper : fallback
    }
}

/// The stops of the quick-pick sliders on the ride screen: 1 km/h steps for the speed, 2.5 % steps for the incline.
public enum QuickSteps {
    public static let speedStepKmh = 1.0
    public static let inclineStepPercent = 2.5

    /// Multiples of `step` inside `range`, lowest first. (0 and negative multiples are included when in range.)
    public static func values(in range: ClosedRange<Double>, step: Double) -> [Double] {
        guard step > 0 else { return [] }
        let first = Int((range.lowerBound / step - 1e-9).rounded(.up))
        let last = Int((range.upperBound / step + 1e-9).rounded(.down))
        guard first <= last else { return [] }
        return (first...last).map { Double($0) * step }
    }

    /// Multiples of `step` from the first one above 0 (a stopped belt is not a speed to pick) up to the limit.
    public static func speeds(in range: ClosedRange<Double>, step: Double = speedStepKmh) -> [Double] {
        guard step > 0, range.upperBound >= step else { return [] }
        return values(in: max(range.lowerBound, step)...range.upperBound, step: step)
    }

    public static func inclines(in range: ClosedRange<Double>, step: Double = inclineStepPercent) -> [Double] {
        values(in: range, step: step)
    }

    /// Index of the stop closest to `value`; `nil` when there are no stops.
    public static func nearestIndex(of value: Double, in stops: [Double]) -> Int? {
        stops.indices.min { abs(stops[$0] - value) < abs(stops[$1] - value) }
    }
}
