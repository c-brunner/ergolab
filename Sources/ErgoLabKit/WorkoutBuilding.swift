// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Building blocks for the custom workout builder. Pure logic so it is unit-tested.
public enum SegmentPresets {

    /// Smooth staircase from `from` to `to` in `stepSeconds` slices.
    public static func ramp(seconds: TimeInterval, from: Double, to: Double, stepSeconds: TimeInterval = 30) -> [Segment] {
        let n = max(Int((seconds / stepSeconds).rounded()), 1)
        return (0..<n).map { i in
            let f = n == 1 ? 0 : Double(i) / Double(n - 1)
            return Segment(duration: seconds / Double(n), startIntensity: from + (to - from) * f)
        }
    }

    public static func warmup(minutes: Int, from: Double = 45, to: Double = 65) -> [Segment] {
        ramp(seconds: Double(minutes) * 60, from: from, to: to)
    }

    public static func cooldown(minutes: Int, from: Double = 55, to: Double = 35) -> [Segment] {
        ramp(seconds: Double(minutes) * 60, from: from, to: to)
    }

    public static func steady(minutes: Double, percent: Double) -> [Segment] {
        [Segment(duration: minutes * 60, startIntensity: percent)]
    }

    public static func free(minutes: Double) -> [Segment] {
        [Segment(duration: minutes * 60, startIntensity: 60, mode: .free)]
    }

    /// `repeats` × (on, off).
    public static func intervals(repeats: Int, onSeconds: TimeInterval, onPercent: Double,
                                 offSeconds: TimeInterval, offPercent: Double) -> [Segment] {
        Array((0..<max(repeats, 1)).map { _ in
            [Segment(duration: onSeconds, startIntensity: onPercent),
             Segment(duration: offSeconds, startIntensity: offPercent)]
        }.joined())
    }
}

public enum WorkoutValidation {
    public static let intensityRange: ClosedRange<Double> = 20...200
    /// Default treadmill incline limits (in %, negative = decline); the rider's own limits are `TreadmillLimits`.
    public static let inclineRange: ClosedRange<Double> = TreadmillLimits.defaultIncline
    public static let minSegmentSeconds: TimeInterval = 5
    public static let minSegmentMeters = 50.0
    public static let maxTotalSeconds: TimeInterval = 4 * 3600

    /// Human-readable problems; empty means the workout can be saved.
    public static func issues(title: String, segments: [Segment]) -> [String] {
        var out: [String] = []
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append("Give the workout a name.") }
        if segments.isEmpty { out.append("Add at least one segment.") }
        if segments.contains(where: { $0.duration < minSegmentSeconds }) {
            out.append("Every segment must be at least \(Int(minSegmentSeconds)) seconds.")
        }
        if segments.contains(where: { $0.isDistanceBased && ($0.distanceMeters ?? 0) < minSegmentMeters }) {
            out.append("Every distance segment must be at least \(Int(minSegmentMeters)) metres.")
        }
        if segments.contains(where: {
            $0.mode == .targeted && !(intensityRange.contains($0.startIntensity) && intensityRange.contains($0.endIntensity))
        }) {
            out.append("Intensity must be between \(Int(intensityRange.lowerBound)) and \(Int(intensityRange.upperBound)) % FTP.")
        }
        if segments.reduce(0, { $0 + $1.duration }) > maxTotalSeconds { out.append("A workout can be at most 4 hours long.") }
        return out
    }

    /// 1...5 from the time-weighted average intensity of the targeted segments.
    public static func suggestedDifficulty(_ segments: [Segment]) -> Int {
        let targeted = segments.filter { $0.mode == .targeted }
        let total = targeted.reduce(0) { $0 + $1.duration }
        guard total > 0 else { return 1 }
        let avg = targeted.reduce(0.0) { $0 + $1.averageIntensity * $1.duration } / total
        switch avg {
        case ..<60: return 1
        case ..<70: return 2
        case ..<80: return 3
        case ..<95: return 4
        default: return 5
        }
    }
}
