// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// One row of the segment table on the workout detail screen, already formatted for display.
public struct SegmentTableRow: Equatable, Sendable {
    /// 1-based position of the segment.
    public let number: Int
    /// The zone that colours the whole row.
    public let zone: IntensityZone
    /// "3:00", or "1:05:00" from one hour on; "400 m" or "1.2 km" for a distance segment.
    public let duration: String
    /// Cycling: watts ("214 W", "166–190 W" for a ramp). Running: pace ("5:30 /km", "6:00–5:30 /km").
    /// "Free ride" / "Free run" for segments where the rider chooses the effort.
    public let power: String
    /// Running only: "2 %" (negative = decline); "–" for free segments. `nil` on a bike.
    public let incline: String?
    /// The suggested cadence ("90 rpm"); `nil` when the segment has none.
    public let cadence: String?
}

/// A line of the segment list: a segment, or a loop that holds further entries (loops may nest).
public indirect enum SegmentTableEntry: Equatable, Sendable, Identifiable {
    case segment(SegmentTableRow)
    /// `id` numbers the loops in order of appearance; `totalDuration` is the time of all repeats together.
    case loop(id: Int, count: Int, totalDuration: String, entries: [SegmentTableEntry])

    /// Unique within one list: segments use their number, loops 1000 + their own number.
    public var id: Int {
        switch self {
        case .segment(let row): row.number
        case .loop(let id, _, _, _): 1000 + id
        }
    }
}

public enum SegmentTable {
    /// The rows for a workout, one per segment, loops written out. `ftp` is used for cycling workouts,
    /// `thresholdSpeedKmh` for running ones.
    public static func rows(for workout: Workout, ftp: Int, thresholdSpeedKmh: Double) -> [SegmentTableRow] {
        workout.segments.enumerated().map {
            row(number: $0.offset + 1, segment: $0.element, sport: workout.sport, ftp: ftp, thresholdSpeedKmh: thresholdSpeedKmh)
        }
    }

    /// The list with loops kept as loops. Segments are numbered in the order they are written (a segment inside
    /// a loop has one number, not one per repeat).
    public static func entries(for items: [WorkoutItem], sport: Sport, ftp: Int, thresholdSpeedKmh: Double) -> [SegmentTableEntry] {
        var segmentNumber = 0, loopNumber = 0
        func build(_ items: [WorkoutItem]) -> [SegmentTableEntry] {
            items.map { item in
                switch item {
                case .segment(let segment):
                    segmentNumber += 1
                    return .segment(row(number: segmentNumber, segment: segment, sport: sport, ftp: ftp, thresholdSpeedKmh: thresholdSpeedKmh))
                case .loop(let count, let inner):
                    loopNumber += 1
                    let id = loopNumber
                    let entries = build(inner)
                    let flat = WorkoutItem.flatten(inner)
                    let total: String
                    if flat.allSatisfy(\.isDistanceBased) {
                        total = distanceText(flat.reduce(0) { $0 + ($1.distanceMeters ?? 0) } * Double(count))
                    } else {
                        total = (flat.contains(where: \.isDistanceBased) ? "≈ " : "") + clock(flat.reduce(0) { $0 + $1.duration } * Double(count))
                    }
                    return .loop(id: id, count: count, totalDuration: total, entries: entries)
                }
            }
        }
        return build(items)
    }

    private static func row(number: Int, segment: Segment, sport: Sport, ftp: Int, thresholdSpeedKmh: Double) -> SegmentTableRow {
        let running = sport == .running
        let free = segment.mode == .free
        let power: String
        if free {
            power = running ? "Free run" : "Free ride"
        } else if running {
            power = paceText(segment, threshold: thresholdSpeedKmh)
        } else {
            power = wattsText(segment, ftp: ftp)
        }
        let incline: String? = running ? (free ? "–" : inclineText(segment.inclinePercent ?? 0))
            : segment.inclinePercent.map(inclineText)           // a bike course: the grade of the stretch
        return SegmentTableRow(number: number,
                               zone: segment.zone(for: sport),
                               duration: segment.isDistanceBased ? distanceText(segment.distanceMeters ?? 0) : clock(segment.duration),
                               power: power,
                               incline: incline,
                               cadence: segment.cadenceTarget.map { "\($0) rpm" })
    }

    /// "400 m", "1.2 km", "10 km": metres below one kilometre, otherwise kilometres with up to two decimals.
    public static func distanceText(_ meters: Double) -> String {
        if meters < 1000 { return "\(Int((meters / 10).rounded()) * 10) m" }
        var text = String(format: "%.2f", meters / 1000)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + " km"
    }

    /// "3:00" or "1:05:00" (rounded up to whole seconds, like the ride screen's clock).
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded(.up)), 0)
        let (hours, minutes, secs) = (total / 3600, total % 3600 / 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }

    private static func wattsText(_ s: Segment, ftp: Int) -> String {
        let start = PowerMath.watts(percent: s.startIntensity, ftp: ftp)
        let end = PowerMath.watts(percent: s.endIntensity, ftp: ftp)
        return start == end ? "\(start) W" : "\(start)–\(end) W"
    }

    private static func paceText(_ s: Segment, threshold: Double) -> String {
        func pace(_ percent: Double) -> String? { RunMath.pace(speedKmh: RunMath.speedKmh(percent: percent, threshold: threshold)) }
        guard let start = pace(s.startIntensity), let end = pace(s.endIntensity) else { return "–" }
        return start == end ? "\(start) /km" : "\(start)–\(end) /km"
    }

    private static func inclineText(_ percent: Double) -> String { "\(String(format: "%g", percent)) %" }
}
