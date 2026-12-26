// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Everything the ride screen needs to draw the current moment of a workout.
public struct EngineState: Sendable, Equatable {
    public var elapsed: TimeInterval
    public var segmentIndex: Int
    public var segmentElapsed: TimeInterval
    public var segmentRemaining: TimeInterval
    public var totalRemaining: TimeInterval
    /// `nil` for free segments (no target is sent to the bike).
    public var targetWatts: Int?
    /// Suggested cadence of the current segment, if the workout has one.
    public var targetCadence: Int?
    public var intensityPercent: Double
    public var zone: IntensityZone
    public var isFinished: Bool
    /// Running workouts: the belt speed (km/h) and incline (%) to set; `nil` for free segments and for bikes.
    public var targetSpeedKmh: Double? = nil
    public var targetIncline: Double? = nil
    /// Cycling courses: the grade (%) of the current stretch, for trainers that simulate a slope; `nil` elsewhere.
    public var targetGrade: Double? = nil
    /// Distance based workouts (courses): metres covered so far and still to go; `nil` otherwise.
    public var distanceElapsed: Double? = nil
    public var distanceRemaining: Double? = nil
    /// The current segment is a distance segment: its length, what is covered and what is left, in metres.
    /// `nil` for a time segment. (`segmentElapsed` and `segmentRemaining` stay the plan time of the segment.)
    public var segmentDistance: Double? = nil
    public var segmentDistanceElapsed: Double? = nil
    public var segmentDistanceRemaining: Double? = nil
}

/// A preview of the segment that starts in a few seconds.
public struct UpcomingSegment: Sendable, Equatable {
    /// Seconds until it begins (greater than 0).
    public var startsIn: TimeInterval
    /// Target at the start of the segment; `nil` for a free segment.
    public var targetWatts: Int?
    public var intensityPercent: Double
    public var zone: IntensityZone
    /// Running workouts: speed (km/h) and incline (%) of the next segment.
    public var targetSpeedKmh: Double? = nil
    public var targetIncline: Double? = nil
}

/// Deterministic workout timeline. It owns no timers: the caller feeds it
/// elapsed time with `advance(by:)`, so it is trivial to test and to drive
/// from `TimelineView`, a Task loop, or a unit test.
public struct WorkoutEngine: Sendable {
    public let workout: Workout
    public let ftp: Int
    /// Reference speed for running workouts (km/h); unused for cycling.
    public let thresholdSpeedKmh: Double
    public private(set) var elapsed: TimeInterval = 0
    private let starts: [TimeInterval]
    /// Metres at which each segment starts (only used by distance based workouts).
    private let distanceStarts: [Double]

    public init(workout: Workout, ftp: Int, thresholdSpeedKmh: Double = 10) {
        precondition(!workout.segments.isEmpty, "A workout needs at least one segment")
        self.workout = workout
        self.ftp = ftp
        self.thresholdSpeedKmh = thresholdSpeedKmh
        var acc: TimeInterval = 0
        var meters = 0.0
        var s: [TimeInterval] = []
        var d: [Double] = []
        for seg in workout.segments {
            s.append(acc)
            d.append(meters)
            acc += seg.duration
            meters += seg.distanceMeters ?? 0
        }
        self.starts = s
        self.distanceStarts = d
    }

    public var isFinished: Bool { elapsed >= workout.totalDuration }

    public var currentIndex: Int {
        if isFinished { return workout.segments.count - 1 }
        var idx = 0
        for (i, start) in starts.enumerated() where start <= elapsed { idx = i }
        return idx
    }

    /// Returns `true` when the segment changed, i.e. when a new target must be sent to the bike. Time only: a distance
    /// segment does not move on time, so use `advance(by:meters:)` for workouts that have them.
    @discardableResult
    public mutating func advance(by dt: TimeInterval) -> Bool { advance(by: dt, meters: 0) }

    /// Moves forward by `dt` seconds and `meters` covered in the same step. A time segment uses the time, a distance
    /// segment the metres: within it the position is the share of its length covered, so `elapsed` stays the "plan time"
    /// that the chart, the targets and `upcoming` use (a distance segment's `duration` is its nominal time at the planned
    /// pace). When a step ends one kind of segment part way, the rest of the step (time and metres in proportion) goes
    /// to the next one. Returns `true` when the workout entered a new segment.
    @discardableResult
    public mutating func advance(by dt: TimeInterval, meters: Double) -> Bool {
        let before = currentIndex
        let dt = max(dt, 0), meters = max(meters, 0)
        var timeLeft = dt, metersLeft = meters
        while !isFinished, timeLeft > 0 || metersLeft > 0 {
            let index = currentIndex
            let segment = workout.segments[index]
            let end = index + 1 < starts.count ? starts[index + 1] : workout.totalDuration
            if segment.isDistanceBased {
                guard metersLeft > 0 else { break }
                let length = segment.distanceMeters ?? 0
                let covered = length * min(max((elapsed - starts[index]) / max(segment.duration, 0.001), 0), 1)
                let toGo = length - covered
                if metersLeft >= toGo {
                    elapsed = end
                    metersLeft -= toGo
                    timeLeft = meters > 0 ? dt * metersLeft / meters : 0
                } else {
                    elapsed += metersLeft / length * segment.duration
                    break
                }
            } else {
                guard timeLeft > 0 else { break }
                let toGo = end - elapsed
                if timeLeft >= toGo {
                    elapsed = end
                    timeLeft -= toGo
                    metersLeft = dt > 0 ? meters * timeLeft / dt : 0
                } else {
                    elapsed += timeLeft
                    break
                }
            }
        }
        return currentIndex != before
    }

    /// Distance only: the same as `advance(by: 0, meters:)`.
    @discardableResult
    public mutating func advance(byMeters meters: Double) -> Bool { advance(by: 0, meters: meters) }

    /// Metres covered so far when the whole workout is distance based (a course); 0 otherwise.
    public var distanceElapsed: Double {
        guard workout.isDistanceBased else { return 0 }
        if isFinished { return workout.totalDistance }
        let index = currentIndex
        let segment = workout.segments[index]
        let share = min(max((elapsed - starts[index]) / max(segment.duration, 0.001), 0), 1)
        return distanceStarts[index] + (segment.distanceMeters ?? 0) * share
    }

    /// The next segment, when it begins within `seconds` and asks for something different from the current
    /// one (a flat segment with the same target as the one before it is not worth a message).
    /// `nil` otherwise, which also removes the message the moment the segment starts.
    /// In a distance segment the time is worked out from the metres left and the current speed (`speedMetersPerSecond`);
    /// without a speed (standing still) nothing is announced.
    public func upcoming(within seconds: TimeInterval = 5, speedMetersPerSecond: Double? = nil) -> UpcomingSegment? {
        guard !isFinished else { return nil }
        let idx = currentIndex
        let nextIndex = idx + 1
        guard nextIndex < workout.segments.count else { return nil }
        var remaining = starts[nextIndex] - elapsed
        if workout.segments[idx].isDistanceBased {
            guard let speed = speedMetersPerSecond, speed > 0.3 else { return nil }
            let share = min(max((elapsed - starts[idx]) / max(workout.segments[idx].duration, 0.001), 0), 1)
            remaining = (workout.segments[idx].distanceMeters ?? 0) * (1 - share) / speed
        }
        guard remaining > 0, remaining <= seconds else { return nil }

        let current = workout.segments[idx]
        let next = workout.segments[nextIndex]

        if workout.sport == .running {
            let nextSpeed = next.mode == .free ? nil : speed(of: next, at: 0)
            let currentEndSpeed = current.mode == .free ? nil : speed(of: current, at: current.duration)
            if next.startIntensity == next.endIntensity, nextSpeed == currentEndSpeed,
               (next.inclinePercent ?? 0) == (current.inclinePercent ?? 0), next.mode == current.mode { return nil }
            return UpcomingSegment(startsIn: remaining, targetWatts: nil,
                                   intensityPercent: next.mode == .free ? 70 : next.intensityPercent(at: 0),
                                   zone: next.mode == .free ? .endurance : next.zone(for: .running),
                                   targetSpeedKmh: nextSpeed, targetIncline: next.mode == .free ? nil : (next.inclinePercent ?? 0))
        }

        let watts = next.mode == .free ? nil : PowerMath.watts(percent: next.intensityPercent(at: 0), ftp: ftp)
        let currentEnd = current.mode == .free ? nil : PowerMath.watts(percent: current.intensityPercent(at: current.duration), ftp: ftp)
        if next.startIntensity == next.endIntensity, watts == currentEnd, next.mode == current.mode { return nil }

        let pct = next.mode == .free ? 70.0 : next.intensityPercent(at: 0)
        return UpcomingSegment(startsIn: remaining, targetWatts: watts, intensityPercent: pct,
                               zone: next.mode == .free ? .endurance : IntensityZone(intensityPercent: next.averageIntensity))
    }

    private func speed(of seg: Segment, at t: TimeInterval) -> Double {
        RunMath.speedKmh(percent: seg.intensityPercent(at: t), threshold: thresholdSpeedKmh)
    }

    /// Skip forward to the start of the next segment (no-op on the last one).
    public mutating func skipToNextSegment() {
        let next = currentIndex + 1
        if next < starts.count { elapsed = starts[next] }
    }

    public var state: EngineState {
        let total = workout.totalDuration
        let idx = currentIndex
        let seg = workout.segments[idx]
        let segElapsed = isFinished ? seg.duration : elapsed - starts[idx]
        let pct = seg.intensityPercent(at: segElapsed)
        let running = workout.sport == .running
        let segmentShare = seg.duration > 0 ? min(max(segElapsed / seg.duration, 0), 1) : 1
        return EngineState(
            elapsed: elapsed,
            segmentIndex: idx,
            segmentElapsed: segElapsed,
            segmentRemaining: max(seg.duration - segElapsed, 0),
            totalRemaining: max(total - elapsed, 0),
            targetWatts: seg.mode == .free || running ? nil : PowerMath.watts(percent: pct, ftp: ftp),
            targetCadence: seg.cadenceTarget,
            intensityPercent: pct,
            zone: IntensityZone(intensityPercent: pct, sport: workout.sport),
            isFinished: isFinished,
            targetSpeedKmh: running && seg.mode != .free ? RunMath.speedKmh(percent: pct, threshold: thresholdSpeedKmh) : nil,
            targetIncline: running && seg.mode != .free ? (seg.inclinePercent ?? 0) : nil,
            targetGrade: !running && seg.mode != .free ? seg.inclinePercent : nil,
            distanceElapsed: workout.isDistanceBased ? distanceElapsed : nil,
            distanceRemaining: workout.isDistanceBased ? max(workout.totalDistance - distanceElapsed, 0) : nil,
            segmentDistance: seg.isDistanceBased ? seg.distanceMeters : nil,
            segmentDistanceElapsed: seg.isDistanceBased ? (seg.distanceMeters ?? 0) * segmentShare : nil,
            segmentDistanceRemaining: seg.isDistanceBased ? (seg.distanceMeters ?? 0) * (1 - segmentShare) : nil
        )
    }
}

// MARK: - Coaching

public enum CoachingHint: Sendable, Equatable {
    case free, onTarget, tooLow, tooHigh

    public var message: String? {
        switch self {
        case .free, .onTarget: nil
        case .tooLow: "Below target. Add a little power."
        case .tooHigh: "Above target. Take a little off."
        }
    }

    /// Compare a short rolling average (≈3 s) with the target; ±8 % is "on target".
    public static func evaluate(averageWatts: Double, targetWatts: Int?, tolerance: Double = 0.08) -> CoachingHint {
        guard let target = targetWatts, target > 0 else { return .free }
        if averageWatts < Double(target) * (1 - tolerance) { return .tooLow }
        if averageWatts > Double(target) * (1 + tolerance) { return .tooHigh }
        return .onTarget
    }
}

// MARK: - Resistance fallback (for bikes without ERG)

/// Maps target watts to a resistance level by linear interpolation between
/// calibration points you measure per bike (e.g. watts at 80 rpm for each level).
public struct ResistanceMap: Sendable {
    public struct Point: Sendable { public var watts: Double; public var level: Double
        public init(watts: Double, level: Double) { self.watts = watts; self.level = level } }
    private let points: [Point]

    public init(points: [Point]) {
        precondition(points.count >= 2)
        self.points = points.sorted { $0.watts < $1.watts }
    }

    public func level(forWatts w: Double) -> Double {
        if w <= points.first!.watts { return points.first!.level }
        if w >= points.last!.watts { return points.last!.level }
        for i in 1..<points.count where w <= points[i].watts {
            let a = points[i - 1], b = points[i]
            let f = (w - a.watts) / (b.watts - a.watts)
            return a.level + (b.level - a.level) * f
        }
        return points.last!.level
    }
}
