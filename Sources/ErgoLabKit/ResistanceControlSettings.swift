// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// The tunable parts of `PowerResistanceController`, editable on the Devices tab.
public struct ResistanceControlSettings: StoredSettings, Equatable, Sendable {
    /// Most levels the resistance may move per second.
    public var maxStep: Int = 4
    /// Differences below this many levels are ignored (stops flutter from cadence noise).
    public var hysteresis: Double = 0.6
    /// Starting value of the power-per-level-per-rpm factor (R-Q002: about 0.05).
    public var initialGain: Double = 0.05
    /// Learn the factor from the ride (recommended); off keeps `initialGain` fixed.
    public var learnsGain: Bool = true
    /// Seconds after a change before power readings are used to learn the factor.
    public var calibrateAfter: Int = 8
    /// Below this cadence (rpm) the resistance is left alone.
    public var minCadence: Double = 20

    public static let storageKey = "resistanceControl"

    public init() {}

    /// Missing keys (settings saved by an older version) keep their defaults instead of failing the decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ResistanceControlSettings()
        maxStep = try c.decodeIfPresent(Int.self, forKey: .maxStep) ?? d.maxStep
        hysteresis = try c.decodeIfPresent(Double.self, forKey: .hysteresis) ?? d.hysteresis
        initialGain = try c.decodeIfPresent(Double.self, forKey: .initialGain) ?? d.initialGain
        learnsGain = try c.decodeIfPresent(Bool.self, forKey: .learnsGain) ?? d.learnsGain
        calibrateAfter = try c.decodeIfPresent(Int.self, forKey: .calibrateAfter) ?? d.calibrateAfter
        minCadence = try c.decodeIfPresent(Double.self, forKey: .minCadence) ?? d.minCadence
    }

    public static let maxStepRange = 1...10
    public static let hysteresisRange = 0.3...3.0
    public static let gainRange = 0.02...0.10
    public static let calibrateRange = 4...15
    public static let cadenceRange = 10.0...40.0

    /// Pulls every value back into its allowed range (settings come from disk).
    public var clamped: ResistanceControlSettings {
        var s = self
        s.maxStep = maxStep.clamped(to: Self.maxStepRange)
        s.hysteresis = hysteresis.clamped(to: Self.hysteresisRange)
        s.initialGain = initialGain.clamped(to: Self.gainRange)
        s.calibrateAfter = calibrateAfter.clamped(to: Self.calibrateRange)
        s.minCadence = minCadence.clamped(to: Self.cadenceRange)
        return s
    }

    public var normalized: ResistanceControlSettings { clamped }

    public static func decode(_ data: Data) -> ResistanceControlSettings { load(from: data) }
}
