// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// How a course is ridden on a bike: the machine holds the route's target power, or it simulates the route's grade.
public enum CourseControlMode: String, Codable, CaseIterable, Sendable {
    case automatic, power, slope

    public var label: String {
        switch self {
        case .automatic: "Automatic"
        case .power: "Target power"
        case .slope: "Slope simulation"
        }
    }
}

public extension Workout {
    /// Shows a grade/incline line: runs, and bike courses whose segments carry the route's grade.
    var showsIncline: Bool { sport == .running || segments.contains { $0.inclinePercent != nil } }
}

/// What the app knows about the connected bike, for choosing how a course controls it.
public struct BikeTraits: Equatable, Sendable {
    /// A Tacx trainer controlled with FE-C messages (`FEC`): it always simulates a slope.
    public var usesFEC = false
    /// The machine says it supports simulation parameters (FTMS feature bit).
    public var supportsSimulation = false
    /// The machine says it holds a target power (FTMS), or is a Tacx trainer.
    public var supportsTargetPower = false
    /// Bikes known to follow resistance commands only (R-Q002): their simulation was never tested.
    public var resistanceCommandsTrusted = false

    public init(usesFEC: Bool = false, supportsSimulation: Bool = false, supportsTargetPower: Bool = false,
                resistanceCommandsTrusted: Bool = false) {
        self.usesFEC = usesFEC; self.supportsSimulation = supportsSimulation
        self.supportsTargetPower = supportsTargetPower; self.resistanceCommandsTrusted = resistanceCommandsTrusted
    }
}

/// Rider-chosen control of a bike on courses, and a power adjustment per machine. Kept as JSON in `UserDefaults`.
public struct BikeControlSettings: StoredSettings, Equatable, Sendable {
    public var courseMode = CourseControlMode.automatic
    /// Target power sent to a machine, in percent of the workout's target, by machine identifier (default 100).
    public var powerPercent: [String: Int] = [:]

    public static let storageKey = "bikeControl"
    public static let percentRange = 80...120

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        courseMode = (try? c.decodeIfPresent(CourseControlMode.self, forKey: .courseMode)) ?? .automatic
        powerPercent = try c.decodeIfPresent([String: Int].self, forKey: .powerPercent) ?? [:]
    }

    public var normalized: BikeControlSettings {
        var s = self
        s.powerPercent = powerPercent.mapValues { $0.clamped(to: Self.percentRange) }.filter { $0.value != 100 }
        return s
    }

    public func percent(forMachine id: String?) -> Int { id.flatMap { powerPercent[$0] } ?? 100 }

    public mutating func setPercent(_ percent: Int, forMachine id: String) {
        powerPercent[id] = percent.clamped(to: Self.percentRange)
        self = normalized
    }

    /// The target power to send: the workout's target scaled by the machine's percentage.
    public func commandedWatts(_ target: Int, forMachine id: String?) -> Int {
        Int((Double(target) * Double(percent(forMachine: id)) / 100).rounded())
    }

    /// Whether a course sends the grade instead of a target power to this bike.
    ///
    /// Automatic: Tacx trainers (FE-C), and FTMS machines that simulate but cannot hold a target power themselves and do
    /// not already work by resistance level. Machines that hold a power stay on target power unless the rider asks for
    /// slope simulation, which every FTMS machine that lists it, and every Tacx trainer, can be given.
    public func usesSlope(_ traits: BikeTraits) -> Bool {
        switch courseMode {
        case .power: false
        case .slope: traits.usesFEC || traits.supportsSimulation
        case .automatic:
            traits.usesFEC || (traits.supportsSimulation && !traits.supportsTargetPower && !traits.resistanceCommandsTrusted)
        }
    }

    /// The grade (percent) a course sends: limited to what trainers take comfortably.
    public static let gradeRange: ClosedRange<Double> = -15...20
}
