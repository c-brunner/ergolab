// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

// MARK: - Per-ride statistics

public struct RideStats: Codable, Hashable, Sendable {
    public var start: Date
    public var duration: TimeInterval
    public var distanceMeters: Double
    public var calories: Int
    public var avgPower: Int?
    public var maxPower: Int?
    public var avgCadence: Int?
    public var avgHeartRate: Int?
    public var maxHeartRate: Int?
    public var normalizedPower: Int?
    /// Training load (shown under that name; the code keeps the short name `tss`): duration_h × IF² × 100, where IF = NP / FTP.
    public var tss: Double?

    public init(start: Date, duration: TimeInterval, distanceMeters: Double = 0, calories: Int = 0,
                avgPower: Int? = nil, maxPower: Int? = nil, avgCadence: Int? = nil,
                avgHeartRate: Int? = nil, maxHeartRate: Int? = nil,
                normalizedPower: Int? = nil, tss: Double? = nil) {
        self.start = start; self.duration = duration; self.distanceMeters = distanceMeters
        self.calories = calories; self.avgPower = avgPower; self.maxPower = maxPower
        self.avgCadence = avgCadence; self.avgHeartRate = avgHeartRate; self.maxHeartRate = maxHeartRate
        self.normalizedPower = normalizedPower; self.tss = tss
    }

    /// `thresholdSpeedKmh` is used for runs (the training stress then comes from the 30 s smoothed speed,
    /// like NP from power); cycling ignores it.
    public static func from(recording r: RideRecording, ftp: Int, thresholdSpeedKmh: Double? = nil) -> RideStats {
        if r.sport == .running {
            let hr = r.samples.compactMap(\.heartRate)
            let tenths = r.samples.map { Int(((($0.speedKmh ?? 0) * 10).rounded())) }
            let tss: Double? = {
                guard let threshold = thresholdSpeedKmh, threshold > 0, let ns = Metrics.normalizedPower(tenths) else { return nil }
                let intensity = Double(ns) / 10 / threshold
                return TimeInterval(r.samples.count) / 3600 * intensity * intensity * 100
            }()
            return RideStats(start: r.start, duration: TimeInterval(r.samples.count), distanceMeters: r.distanceMeters,
                             calories: r.calories,
                             avgHeartRate: hr.isEmpty ? nil : Int((Double(hr.reduce(0, +)) / Double(hr.count)).rounded()),
                             maxHeartRate: hr.max(), tss: tss)
        }
        let power = r.samples.map { $0.power ?? 0 }
        let measuredPower = r.samples.compactMap(\.power)
        let cadence = r.samples.compactMap(\.cadence)
        let hr = r.samples.compactMap(\.heartRate)
        func mean(_ a: [Int]) -> Int? { a.isEmpty ? nil : Int((Double(a.reduce(0, +)) / Double(a.count)).rounded()) }

        let np = Metrics.normalizedPower(power)
        return RideStats(
            start: r.start,
            duration: TimeInterval(r.samples.count),
            distanceMeters: r.distanceMeters,
            calories: r.calories,
            avgPower: mean(measuredPower),
            maxPower: measuredPower.max(),
            avgCadence: mean(cadence),
            avgHeartRate: mean(hr),
            maxHeartRate: hr.max(),
            normalizedPower: np,
            tss: np.flatMap { Metrics.tss(duration: TimeInterval(r.samples.count), normalizedPower: $0, ftp: ftp) }
        )
    }
}

extension RideRecording {
    /// Total height climbed and descended in metres, calculated from speed x incline (treadmills report no
    /// elevation). Zero for bikes and for samples without incline.
    public var elevation: (ascent: Double, descent: Double) {
        var up = 0.0, down = 0.0
        for s in samples {
            let d = s.elevationDelta
            if d > 0 { up += d } else { down -= d }
        }
        return (up, down)
    }

    /// Average, steepest climb and steepest descent of the incline (percent) over the samples that have one;
    /// `nil` for bikes and for runs without incline.
    public var inclineSummary: (average: Double, maxClimb: Double, maxDescent: Double)? {
        let values = samples.compactMap(\.inclinePercent)
        guard !values.isEmpty else { return nil }
        let mean = values.reduce(0, +) / Double(values.count)
        return (mean, max(values.max() ?? 0, 0), min(values.min() ?? 0, 0))
    }

    /// Bike-reported cumulative distance when present, otherwise integrated from speed.
    public var distanceMeters: Double {
        var d = 0.0
        for s in samples {
            if let v = s.distanceMeters { d = v }
            else if let kmh = s.speedKmh { d += kmh / 3.6 }
        }
        return d
    }
}

public enum Metrics {
    /// Weighted average power (shown under that name): 30 s rolling average of 1 Hz power, mean of the 4th powers, 4th root.
    /// Needs at least 30 samples.
    public static func normalizedPower(_ power: [Int]) -> Int? {
        guard power.count >= 30 else { return nil }
        var window = power[0..<30].reduce(0, +)
        var acc = pow(Double(window) / 30, 4)
        var n = 1
        for i in 30..<power.count {
            window += power[i] - power[i - 30]
            acc += pow(Double(window) / 30, 4)
            n += 1
        }
        return Int((acc / Double(n)).squareRoot().squareRoot().rounded())
    }

    public static func tss(duration: TimeInterval, normalizedPower np: Int, ftp: Int) -> Double? {
        guard ftp > 0 else { return nil }
        let intensity = Double(np) / Double(ftp)
        return duration / 3600 * intensity * intensity * 100
    }
}

// MARK: - Daily / weekly / monthly / yearly summaries

public enum ReportPeriod: String, CaseIterable, Identifiable, Sendable {
    case day, week, month, year
    public var id: String { rawValue }

    public var component: Calendar.Component {
        switch self {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
    }

    public var title: String { rawValue.capitalized }

    /// How many buckets a chart should show by default.
    public var defaultCount: Int {
        switch self {
        case .day: 14
        case .week: 12
        case .month: 12
        case .year: 5
        }
    }
}

public struct ReportBucket: Identifiable, Equatable, Sendable {
    public var start: Date
    public var rides = 0
    public var duration: TimeInterval = 0
    public var distanceMeters = 0.0
    public var calories = 0
    public var tss = 0.0
    /// Duration-weighted average of the rides' average power.
    public var avgPower: Int?

    public var id: Date { start }
    public init(start: Date) { self.start = start }
}

public enum Reports {
    /// Groups rides into calendar buckets (only buckets that contain rides), oldest first.
    public static func buckets(_ rides: [RideStats], period: ReportPeriod, calendar: Calendar = .current) -> [ReportBucket] {
        var groups: [Date: [RideStats]] = [:]
        for r in rides {
            let key = calendar.dateInterval(of: period.component, for: r.start)?.start ?? r.start
            groups[key, default: []].append(r)
        }
        return groups.keys.sorted().map { key in
            var b = ReportBucket(start: key)
            let g = groups[key]!
            b.rides = g.count
            b.duration = g.reduce(0) { $0 + $1.duration }
            b.distanceMeters = g.reduce(0) { $0 + $1.distanceMeters }
            b.calories = g.reduce(0) { $0 + $1.calories }
            b.tss = g.reduce(0) { $0 + ($1.tss ?? 0) }
            let withPower = g.filter { $0.avgPower != nil }
            let weight = withPower.reduce(0) { $0 + $1.duration }
            if weight > 0 {
                b.avgPower = Int((withPower.reduce(0.0) { $0 + Double($1.avgPower!) * $1.duration } / weight).rounded())
            }
            return b
        }
    }

    /// The last `count` periods ending with the one that contains `now`, zero-filled, for charts.
    public static func recentBuckets(_ rides: [RideStats], period: ReportPeriod, count: Int? = nil,
                                     now: Date = Date(), calendar: Calendar = .current) -> [ReportBucket] {
        let n = max(count ?? period.defaultCount, 1)
        guard let current = calendar.dateInterval(of: period.component, for: now)?.start else { return [] }
        var starts = [current]
        for _ in 1..<n {
            guard let prev = calendar.date(byAdding: period.component, value: -1, to: starts[0]) else { break }
            starts.insert(prev, at: 0)
        }
        let existing = Dictionary(uniqueKeysWithValues: buckets(rides, period: period, calendar: calendar).map { ($0.start, $0) })
        return starts.map { existing[$0] ?? ReportBucket(start: $0) }
    }
}
