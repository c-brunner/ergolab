// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// What the figure does: pedal a bike or run.
public enum LiveSport: String, CaseIterable, Sendable, Identifiable {
    case cycling, running
    public var id: String { rawValue }
    public var title: String { self == .cycling ? "Cycling" : "Running" }
    public var cadenceUnit: String { self == .cycling ? "rpm" : "steps/min" }
    public var cadenceRange: ClosedRange<Double> { self == .cycling ? 40...120 : 120...200 }
    public var speedRange: ClosedRange<Double> { self == .cycling ? 5...70 : 4...25 }
    public var defaultSpeed: Double { self == .cycling ? 30 : 10 }
    public var defaultCadence: Double { self == .cycling ? 85 : 170 }
    /// Cycles of the figure's pose per second at a cadence: crank turns, or strides (two steps).
    public func cyclesPerSecond(cadence: Double) -> Double { self == .cycling ? cadence / 60 : cadence / 120 }
    /// The camera sits closer and lower for a runner.
    public var cameraScale: Double { self == .cycling ? 1 : 0.75 }
}

/// Where the camera sits relative to the rider.
public enum CameraMode: String, CaseIterable, Sendable, Identifiable {
    case chase, far, handlebar
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .chase: return "Chase"
        case .far: return "Far chase"
        case .handlebar: return "Handlebar"
        }
    }
    /// Metres behind the rider along the route.
    public var behind: Double { self == .chase ? 4.5 : (self == .far ? 9 : 0) }
    /// Metres above the road surface.
    public var height: Double { self == .chase ? 1.85 : (self == .far ? 4.2 : 1.35) }
    /// Metres above the road surface at the point looked at.
    public var lookHeight: Double { self == .chase ? 0.75 : (self == .far ? 0.6 : 1.0) }
    /// Metres ahead of the rider along the route where the camera looks.
    public var lookAhead: Double { self == .chase ? 25 : (self == .far ? 30 : 25) }
    /// The rider is hidden when the camera is where the rider's eyes would be.
    public var showsRider: Bool { self != .handlebar }

    public func behindDistance(for sport: LiveSport) -> Double { behind * sport.cameraScale }
    public func cameraHeight(for sport: LiveSport) -> Double { self == .handlebar && sport == .running ? 1.62 : height * (sport == .running ? 0.9 : 1) }
    public func lookAtHeight(for sport: LiveSport) -> Double { self == .handlebar && sport == .running ? 1.3 : lookHeight }
}

/// Small calculations for the rider figure's motion (pedalling, tilt on slopes, lean in bends).
public enum RiderMotion {
    /// The crank angle in radians for a phase in revolutions (the phase may grow without limit).
    public static func crankAngle(phase: Double) -> Float {
        let turns = phase - phase.rounded(.down)
        return Float(turns * 2 * .pi)
    }

    /// Which of `frames` pre-built leg poses shows a phase in revolutions.
    public static func frameIndex(phase: Double, frames: Int) -> Int {
        guard frames > 0 else { return 0 }
        let turns = phase - phase.rounded(.down)
        return min(Int(turns * Double(frames)), frames - 1)
    }

    /// Nose-up angle (radians) of a rider on ground that rises from `heightBehind` to `heightAhead` over `span` metres.
    public static func pitch(heightBehind: Double, heightAhead: Double, span: Double) -> Double {
        guard span > 0 else { return 0 }
        return min(max(atan2(heightAhead - heightBehind, span), -0.35), 0.35)
    }

    /// Lean angle (radians, positive to the right) that balances a turn: `atan(v * turnRate / g)`, limited to about 22 degrees.
    /// `turnRate` is the change of heading in radians per second, positive clockwise (to the right).
    public static func lean(speed: Double, turnRate: Double) -> Double {
        min(max(atan(speed * turnRate / 9.81), -0.38), 0.38)
    }

    /// The signed shortest turn from one heading to another, in -pi ... pi.
    public static func angleDifference(from a: Double, to b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 2 * .pi)
        if d > .pi { d -= 2 * .pi }
        if d < -.pi { d += 2 * .pi }
        return d
    }
}
