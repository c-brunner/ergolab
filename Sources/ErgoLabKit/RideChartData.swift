// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// One thing a ride chart can show. Different units share one chart by being drawn on their own scale (see
/// `MetricSeries.scale`); the exception is a metric and its plan, which share one so that the plan can be compared.
public enum ChartMetric: String, CaseIterable, Identifiable, Sendable, Codable {
    case power, speed, incline, cadence, heartRate
    /// What the workout asked for at that second: the target power on a bike, the target belt speed on a treadmill.
    case planned

    public var id: String { rawValue }

    /// The value of one recorded second, `nil` when the sample has none.
    public func value(of sample: RideSample, sport: Sport) -> Double? {
        switch self {
        case .power:     return sample.power.map(Double.init)
        case .speed:     return sample.speedKmh
        case .incline:   return sample.inclinePercent
        case .cadence:   return sample.cadence.map(Double.init)
        case .heartRate: return sample.heartRate.map(Double.init)
        case .planned:   return sport == .running ? sample.targetSpeedKmh : sample.targetPower.map(Double.init)
        }
    }

    public func title(sport: Sport) -> String {
        switch self {
        case .power:     return "Power"
        case .speed:     return "Speed"
        case .incline:   return "Incline"
        case .cadence:   return "Cadence"
        case .heartRate: return "Heart rate"
        case .planned:   return sport == .running ? "Planned speed" : "Planned power"
        }
    }

    public func unit(sport: Sport) -> String {
        switch self {
        case .power:     return "W"
        case .speed:     return "km/h"
        case .incline:   return "%"
        case .cadence:   return "rpm"
        case .heartRate: return "bpm"
        case .planned:   return sport == .running ? "km/h" : "W"
        }
    }

    /// Metrics whose scale starts at zero. Heart rate and incline use their own lowest value, so a 120 to 170 bpm
    /// ride or a decline does not get squashed against the bottom.
    var startsAtZero: Bool { self != .heartRate && self != .incline }

    /// The metric whose scale this one shares (a plan and what was achieved are drawn on the same scale).
    func scalePartner(sport: Sport) -> ChartMetric? {
        switch (self, sport) {
        case (.planned, .running), (.speed, .running): return self == .planned ? .speed : .planned
        case (.planned, .cycling), (.power, .cycling): return self == .planned ? .power : .planned
        default: return nil
        }
    }
}

public struct MetricPoint: Sendable, Hashable {
    public let minute: Double
    public let value: Double
}

/// One bar of the planned power (or planned belt speed): a stretch of the ride the plan held about one value, with the zone
/// of that value (`nil` when the zone reference is unknown).
public struct PlannedBar: Sendable, Hashable, Identifiable {
    public let startMinute: Double
    public let endMinute: Double
    /// The plan in the metric's own unit (W or km/h), the mean over the bar.
    public let value: Double
    public let zone: IntensityZone?

    public var id: Double { startMinute }
}

/// The points of one metric, thinned for drawing, with the range it is drawn on.
public struct MetricSeries: Sendable, Identifiable {
    public let metric: ChartMetric
    public let sport: Sport
    public let points: [MetricPoint]
    /// The scale: the value at the bottom and at the top of the chart.
    public let scale: ClosedRange<Double>
    /// The lowest and highest value actually recorded (`nil` when there is none).
    public let recorded: ClosedRange<Double>?
    /// Mean of the points.
    public let average: Double?

    public var id: String { metric.id }

    /// The points as runs without a gap, so a line is not drawn across a stretch with no reading (a dropped sensor).
    /// A gap is a distance of more than one and a half times the usual spacing of the points.
    public var segments: [[MetricPoint]] {
        guard points.count > 1 else { return points.isEmpty ? [] : [points] }
        let step = zip(points, points.dropFirst()).map { $1.minute - $0.minute }.min() ?? 0
        var runs: [[MetricPoint]] = [[points[0]]]
        for point in points.dropFirst() {
            if let last = runs[runs.count - 1].last, point.minute - last.minute > step * 1.5 { runs.append([point]) }
            else { runs[runs.count - 1].append(point) }
        }
        return runs
    }

    /// Where a value lies between the bottom (0) and the top (1) of the chart.
    public func normalised(_ value: Double) -> Double {
        let span = scale.upperBound - scale.lowerBound
        guard span > 0 else { return 0.5 }
        return ((value - scale.lowerBound) / span).clamped(to: 0...1)
    }

    /// The value at a time (minutes), taken from the nearest point; `nil` when the series has no point within
    /// `tolerance` minutes (a gap, for example a heart rate strap that dropped out).
    public func value(atMinute minute: Double, tolerance: Double = 0.5) -> Double? {
        guard let nearest = points.min(by: { abs($0.minute - minute) < abs($1.minute - minute) }),
              abs(nearest.minute - minute) <= tolerance else { return nil }
        return nearest.value
    }
}

public enum RideChartData {
    /// The metrics a ride has data for, in the order the buttons are shown.
    public static func availableMetrics(samples: [RideSample], sport: Sport) -> [ChartMetric] {
        let order: [ChartMetric] = sport == .running
            ? [.speed, .planned, .incline, .heartRate]
            : [.power, .planned, .cadence, .speed, .heartRate]
        return order.filter { metric in
            let values = samples.compactMap { metric.value(of: $0, sport: sport) }
            guard !values.isEmpty else { return false }
            // A power or heart rate of zero everywhere means "no sensor", not data. Speed, cadence and incline are
            // real even when they stay at zero (a treadmill at a standstill is still a recording).
            switch metric {
            case .power, .heartRate, .cadence: return values.contains { $0 > 0 }
            default: return true
            }
        }
    }

    /// What is switched on when the chart opens: what was done and what was planned.
    public static func defaultMetrics(available: [ChartMetric], sport: Sport) -> Set<ChartMetric> {
        let wanted: [ChartMetric] = sport == .running ? [.speed, .planned] : [.power, .planned]
        return Set(wanted.filter(available.contains))
    }

    /// One metric as at most `maxPoints` points, each the average of an equal window of seconds (a window with no
    /// value leaves a gap, so a dropped sensor is not drawn as zero).
    public static func series(samples: [RideSample], metric: ChartMetric, sport: Sport, maxPoints: Int = 300) -> MetricSeries {
        let window = max(samples.count / max(maxPoints, 1), 1)
        var points: [MetricPoint] = []
        for start in stride(from: 0, to: samples.count, by: window) {
            let values = samples[start..<min(start + window, samples.count)].compactMap { metric.value(of: $0, sport: sport) }
            guard !values.isEmpty else { continue }
            points.append(MetricPoint(minute: Double(start) / 60, value: values.reduce(0, +) / Double(values.count)))
        }
        let all = samples.compactMap { metric.value(of: $0, sport: sport) }
        let recorded = all.min().flatMap { low in all.max().map { low...$0 } }

        // The scale also covers the partner (plan and achieved) so the two lines can be compared.
        var scaleValues = all
        if let partner = metric.scalePartner(sport: sport) {
            scaleValues += samples.compactMap { partner.value(of: $0, sport: sport) }
        }
        var low = scaleValues.min() ?? 0, high = scaleValues.max() ?? 1
        if metric.startsAtZero { low = min(low, 0) }
        if high <= low { high = low + 1 }
        let average = points.isEmpty ? nil : points.map(\.value).reduce(0, +) / Double(points.count)
        return MetricSeries(metric: metric, sport: sport, points: points, scale: low...high, recorded: recorded, average: average)
    }

    /// The plan of a ride as bars, like the ride chart draws it: consecutive seconds with (nearly) the same target form one
    /// bar, a ramp is cut into bars of at most `maxRampBarSeconds`, and a stretch with no target (a free segment) leaves a gap.
    /// `zoneReference` is the FTP (W) of a bike ride or the threshold speed (km/h) of a run, which turns the plan into a
    /// percentage and so into a zone; 0 or less leaves the zone out.
    public static func plannedBars(samples: [RideSample], sport: Sport, zoneReference: Double,
                                   maxRampBarSeconds: Int = 30) -> [PlannedBar] {
        let values = samples.map { ChartMetric.planned.value(of: $0, sport: sport) }
        guard let top = values.compactMap({ $0 }).max(), top > 0 else { return [] }
        let tolerance = top * 0.02
        var bars: [PlannedBar] = []
        var i = 0
        while i < values.count {
            guard let base = values[i] else { i += 1; continue }
            var j = i + 1
            var sum = base
            var flat = true
            while j < values.count, let v = values[j], abs(v - base) <= tolerance, flat || j - i < maxRampBarSeconds {
                if v != base { flat = false }
                sum += v
                j += 1
            }
            let mean = sum / Double(j - i)
            let zone = zoneReference > 0 ? IntensityZone(intensityPercent: mean / zoneReference * 100, sport: sport) : nil
            bars.append(PlannedBar(startMinute: Double(i) / 60, endMinute: Double(j) / 60, value: mean, zone: zone))
            i = j
        }
        return bars
    }

    /// How a value is written next to its unit: whole numbers for power, cadence and heart rate, one decimal otherwise.
    public static func formatted(_ value: Double, metric: ChartMetric, sport: Sport) -> String {
        let text: String
        switch metric {
        case .power, .cadence, .heartRate: text = String(Int(value.rounded()))
        case .planned where sport == .cycling: text = String(Int(value.rounded()))
        default: text = String(format: "%.1f", value)
        }
        return text + " " + metric.unit(sport: sport)
    }
}
