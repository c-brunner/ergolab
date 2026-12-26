// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

// MARK: - Power zones

/// Zone buckets used for colouring and the "Warm-up Recovery Zone" style labels.
/// Thresholds are calibrated by eye from the reference screenshots
/// (grey ≈60 %, blue ≈60–80 %, orange ≈85 %, red ≈110 %+). Tune freely.
/// What the machine is: a bike (targets in % of FTP, power and resistance) or a treadmill (targets in % of the
/// rider's threshold speed, plus incline).
public enum Sport: String, Codable, CaseIterable, Sendable {
    case cycling, running

    public var title: String { self == .cycling ? "Cycling" : "Running" }
    public var symbol: String { self == .cycling ? "figure.outdoor.cycle" : "figure.run" }
    /// The rider's reference value that percentages refer to.
    public var referenceName: String { self == .cycling ? "FTP" : "threshold speed" }
    /// Name of the machine in the UI.
    public var machineName: String { self == .cycling ? "bike" : "treadmill" }
}

public enum IntensityZone: Int, CaseIterable, Codable, Sendable {
    case recovery, endurance, tempo, threshold, vo2max, anaerobic, neuromuscular

    public init(intensityPercent: Double) {
        switch intensityPercent {
        case ..<56: self = .recovery
        case ..<76: self = .endurance
        case ..<91: self = .tempo
        case ..<106: self = .threshold
        case ..<121: self = .vo2max
        case ..<151: self = .anaerobic
        default: self = .neuromuscular
        }
    }

    /// Zone of a running intensity, as % of the threshold speed. Speed zones sit closer together than power
    /// zones (a few percent of speed is a lot of effort), so the limits differ from the cycling ones.
    public init(intensityPercent: Double, sport: Sport) {
        guard sport == .running else { self.init(intensityPercent: intensityPercent); return }
        switch intensityPercent {
        case ..<78: self = .recovery
        case ..<88: self = .endurance
        case ..<95: self = .tempo
        case ..<102: self = .threshold
        case ..<110: self = .vo2max
        case ..<125: self = .anaerobic
        default: self = .neuromuscular
        }
    }

    public var label: String {
        switch self {
        case .recovery: "Active Recovery"
        case .endurance: "Endurance"
        case .tempo: "Tempo"
        case .threshold: "Lactate Threshold"
        case .vo2max: "VO2 Max"
        case .anaerobic: "Anaerobic Capacity"
        case .neuromuscular: "Neuromuscular Power"
        }
    }
}

// MARK: - Power maths

public enum PowerMath {
    /// 55 % of 110 W = 60.5 → 61 W.
    public static func watts(percent: Double, ftp: Int) -> Int {
        // Multiply first, divide last: 55 × 110 / 100 is exactly 60.5, so it rounds to 61 reliably.
        Int((percent * Double(ftp) / 100.0).rounded())
    }

    /// Food energy per joule of pedalling work. 0.001315 kcal/J corresponds to an efficiency
    /// of 18 %. This value and `restingKilocaloriesPerSecond` were fitted to calorie figures displayed by another
    /// training app for known efforts; the model itself (work / efficiency + a resting share) is ordinary physiology.
    public static let kilocaloriesPerJoule = 0.001315
    /// Energy the body uses anyway, charged for every second of riding (1.17 kcal per minute).
    public static let restingKilocaloriesPerSecond = 0.01955

    /// Food energy of a ride: `joules × kilocaloriesPerJoule + seconds × restingKilocaloriesPerSecond`.
    public static func kilocalories(joules: Double, seconds: Double) -> Double {
        joules * kilocaloriesPerJoule + seconds * restingKilocaloriesPerSecond
    }
}

// MARK: - Running maths

public enum RunMath {
    /// Target speed of a running segment in km/h, rounded to 0.1 (what treadmills accept).
    public static func speedKmh(percent: Double, threshold: Double) -> Double {
        (percent * threshold / 10.0).rounded() / 10.0
    }

    /// Speed in km/h for a pace typed as "5:30" (minutes:seconds per km) or "5" (whole minutes).
    /// `nil` for anything else or paces outside 2:00...20:00 per km.
    public static func speedKmh(paceText: String) -> Double? {
        let parts = paceText.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        var seconds: Int
        switch parts.count {
        case 1:
            guard let m = Int(parts[0]) else { return nil }
            seconds = m * 60
        case 2:
            guard let m = Int(parts[0]), parts[1].count == 2, let s = Int(parts[1]), s < 60 else { return nil }
            seconds = m * 60 + s
        default: return nil
        }
        guard (120...1200).contains(seconds) else { return nil }
        return (3600 / Double(seconds) * 100).rounded() / 100
    }

    /// Metres climbed by running `segments` (targeted steps at their average speed and incline; descents do not count).
    public static func ascent(segments: [Segment], thresholdSpeedKmh: Double) -> Double {
        segments.reduce(0) { total, s in
            let incline = s.inclinePercent ?? 0
            guard incline > 0, s.mode == .targeted else { return total }
            let metresPerSecond = speedKmh(percent: s.averageIntensity, threshold: thresholdSpeedKmh) / 3.6
            return total + s.duration * metresPerSecond * incline / 100
        }
    }

    /// "5:30" for 10.9 km/h: minutes and seconds per kilometre. `nil` when standing still.
    public static func pace(speedKmh: Double) -> String? {
        guard speedKmh >= 0.5 else { return nil }
        let secondsPerKm = Int((3600 / speedKmh).rounded())
        return String(format: "%d:%02d", secondsPerKm / 60, secondsPerKm % 60)
    }

    /// Energy of running or walking on a treadmill (ACSM metabolic equation for level and graded running):
    /// VO2 = 0.2 v + 0.9 v grade + 3.5 ml/kg/min with v in m/min, 5 kcal per litre of oxygen.
    /// Includes resting metabolism, like the cycling estimate.
    public static func kilocalories(speedKmh: Double, inclinePercent: Double, weightKg: Double, seconds: Double) -> Double {
        let v = max(speedKmh, 0) * 1000 / 60
        let vo2 = 0.2 * v + 0.9 * v * max(inclinePercent, 0) / 100 + 3.5
        return vo2 * weightKg / 1000 * 5 * seconds / 60
    }
}

// MARK: - Segments & workouts

public struct Segment: Codable, Hashable, Sendable {
    public enum Mode: String, Codable, Sendable {
        /// The app sets a target power / resistance.
        case targeted
        /// Rider chooses the effort (e.g. the all-out part of a 20-minute test).
        case free
    }

    public var duration: TimeInterval
    public var startIntensity: Double
    public var endIntensity: Double
    public var mode: Mode
    /// Suggested pedalling speed in rpm, shown next to the cadence tile. Not enforced (the bike cannot set
    /// cadence); `nil` means no suggestion. Optional so rides and workouts saved before it existed still decode.
    public var cadenceTarget: Int?
    /// Treadmill incline in percent for running segments (negative = decline); `nil` means level (0 %) and is
    /// what every cycling segment has. Optional so workouts saved before treadmills existed still decode.
    public var inclinePercent: Double?
    /// Length of the stretch in metres for a distance segment (courses, and segments the rider gave a length instead of
    /// a time): it ends when that distance has been covered, not after a time. The `duration` is then only the nominal
    /// time at the planned pace, used for the chart's width and for estimates (`nominalSeconds`). `nil` = a time
    /// segment. Optional so everything saved before it existed still decodes.
    public var distanceMeters: Double?

    /// The saved JSON keeps the original key names (`startPercentFTP`, `endPercentFTP`) so workouts and rides saved
    /// by earlier versions, and the files in iCloud, still decode. Do not rename the strings.
    private enum CodingKeys: String, CodingKey {
        case duration, mode, cadenceTarget, inclinePercent, distanceMeters
        case startIntensity = "startPercentFTP"
        case endIntensity = "endPercentFTP"
    }

    /// `endIntensity == nil` means a flat segment. The intensity is % of FTP for cycling; for running workouts it is % of the rider's
    /// threshold speed.
    public init(duration: TimeInterval,
                startIntensity: Double,
                endIntensity: Double? = nil,
                mode: Mode = .targeted,
                cadenceTarget: Int? = nil,
                inclinePercent: Double? = nil,
                distanceMeters: Double? = nil) {
        self.duration = duration
        self.startIntensity = startIntensity
        self.endIntensity = endIntensity ?? startIntensity
        self.mode = mode
        self.cadenceTarget = cadenceTarget
        self.inclinePercent = inclinePercent
        self.distanceMeters = distanceMeters
    }

    /// A distance segment: it ends after `distanceMeters`, not after `duration`.
    public var isDistanceBased: Bool { (distanceMeters ?? 0) > 0 }

    /// Linear interpolation inside the segment (ramps are first-class).
    public func intensityPercent(at elapsed: TimeInterval) -> Double {
        guard duration > 0 else { return startIntensity }
        let f = min(max(elapsed / duration, 0), 1)
        return startIntensity + (endIntensity - startIntensity) * f
    }

    public var averageIntensity: Double { (startIntensity + endIntensity) / 2 }
    public var zone: IntensityZone { IntensityZone(intensityPercent: averageIntensity) }
    public func zone(for sport: Sport) -> IntensityZone { IntensityZone(intensityPercent: averageIntensity, sport: sport) }
}

public enum WorkoutGoal: String, Codable, CaseIterable, Sendable {
    case fatBurning, endurance, strength, test
    case recovery, hiit, climbing, threshold, cadence

    public var title: String {
        switch self {
        case .fatBurning: "Fat burning"
        case .endurance: "Endurance"
        case .strength: "Strength"
        case .test: "Tests"
        case .recovery: "Recovery"
        case .hiit: "HIIT"
        case .climbing: "Climbing"
        case .threshold: "Threshold"
        case .cadence: "Cadence"
        }
    }

    public var tagline: String {
        switch self {
        case .fatBurning: "Long, easy efforts at a pace you can keep up."
        case .endurance: "Go steadily for longer, with energy to spare."
        case .strength: "Big gears and short surges to build force in your legs."
        case .test: "Find out your FTP."
        case .recovery: "Easy pedalling to freshen up tired legs."
        case .hiit: "Short, hard intervals for a big effect in little time."
        case .climbing: "Long and punchy climbs without leaving the room."
        case .threshold: "Raise the power you can hold for an hour."
        case .cadence: "Smoother, faster pedalling and better technique."
        }
    }

    /// The tagline with treadmill wording for running.
    public func tagline(for sport: Sport) -> String {
        guard sport == .running else { return tagline }
        switch self {
        case .threshold: return "Raise the speed you can hold for an hour."
        case .climbing: return "Hill training on the treadmill incline."
        case .recovery: return "Easy running to freshen up tired legs."
        case .hiit: return "Short, fast intervals for a big effect in little time."
        case .endurance: return "Build your aerobic base, one easy kilometre at a time."
        default: return tagline
        }
    }

    /// SF Symbol for category cards.
    public var symbol: String {
        switch self {
        case .fatBurning: "flame"
        case .endurance: "figure.outdoor.cycle"
        case .strength: "bolt.fill"
        case .test: "gauge.with.needle"
        case .recovery: "leaf"
        case .hiit: "timer"
        case .climbing: "mountain.2"
        case .threshold: "chart.line.uptrend.xyaxis"
        case .cadence: "metronome"
        }
    }

    /// The categories shown on the Discovery screen, in display order (tests have their own shortcuts).
    public static let browsable: [WorkoutGoal] = [
        .fatBurning, .endurance, .threshold, .climbing, .hiit, .strength, .cadence, .recovery,
    ]
}

public struct Workout: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var summary: String
    public var goal: WorkoutGoal
    /// 1...5 (the lightning bolts in the UI)
    public var difficulty: Int
    public var segments: [Segment]
    /// Cycling unless stated otherwise; workouts saved before treadmills existed have no sport.
    public var sport: Sport

    public init(id: String, title: String, summary: String, goal: WorkoutGoal,
                difficulty: Int, segments: [Segment], sport: Sport = .cycling) {
        self.id = id
        self.title = title
        self.summary = summary
        self.goal = goal
        self.difficulty = min(max(difficulty, 1), 5)
        self.segments = segments
        self.sport = sport
    }

    private enum CodingKeys: String, CodingKey { case id, title, summary, goal, difficulty, segments, sport }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        summary = try c.decode(String.self, forKey: .summary)
        goal = try c.decode(WorkoutGoal.self, forKey: .goal)
        difficulty = min(max(try c.decode(Int.self, forKey: .difficulty), 1), 5)
        segments = try c.decode([Segment].self, forKey: .segments)
        sport = try c.decodeIfPresent(Sport.self, forKey: .sport) ?? .cycling
    }

    public var totalDuration: TimeInterval { segments.reduce(0) { $0 + $1.duration } }

    /// A course: every segment has a length, and the workout advances with the distance covered.
    public var isDistanceBased: Bool { !segments.isEmpty && segments.allSatisfy(\.isDistanceBased) }
    /// At least one segment ends by distance (the others may end by time).
    public var hasDistanceSegments: Bool { segments.contains(where: \.isDistanceBased) }
    public var totalDistance: Double { segments.reduce(0) { $0 + ($1.distanceMeters ?? 0) } }

    /// Free segments are assumed to be ridden at 70 % FTP for the estimate.
    public func estimatedKilocalories(ftp: Int) -> Int {
        let joules = segments.reduce(0.0) { acc, s in
            let pct = s.mode == .free ? 70.0 : s.averageIntensity
            return acc + pct / 100.0 * Double(ftp) * s.duration
        }
        // Rounded down: an estimate should not promise more than the model gives.
        return Int(PowerMath.kilocalories(joules: joules, seconds: totalDuration).rounded(.down))
    }

    /// Energy estimate for either sport: pedalling work for bikes (`ftp`), the ACSM running equation for
    /// treadmills (`thresholdSpeedKmh`, `weightKg`). Free segments count as 70 %.
    public func estimatedKilocalories(profile: UserProfile, ftp: Int? = nil) -> Int {
        guard sport == .running else { return estimatedKilocalories(ftp: ftp ?? profile.ftp) }
        let total = segments.reduce(0.0) { acc, s in
            let pct = s.mode == .free ? 70.0 : s.averageIntensity
            let speed = RunMath.speedKmh(percent: pct, threshold: profile.thresholdSpeedKmh)
            return acc + RunMath.kilocalories(speedKmh: speed, inclinePercent: s.inclinePercent ?? 0,
                                              weightKg: profile.weightKg, seconds: s.duration)
        }
        return Int(total.rounded(.down))
    }

    /// Splits ramps into ≤`step`-second slices; used by charts and thumbnails.
    public func chartSlices(step: TimeInterval = 30) -> [(start: TimeInterval, duration: TimeInterval, percent: Double, zone: IntensityZone)] {
        var out: [(start: TimeInterval, duration: TimeInterval, percent: Double, zone: IntensityZone)] = []
        var t: TimeInterval = 0
        for seg in segments {
            if seg.startIntensity == seg.endIntensity || seg.duration <= step {
                out.append((t, seg.duration, seg.averageIntensity, seg.zone(for: sport)))
            } else {
                var local: TimeInterval = 0
                while local < seg.duration {
                    let d = min(step, seg.duration - local)
                    let pct = seg.intensityPercent(at: local + d / 2)
                    out.append((t + local, d, pct, IntensityZone(intensityPercent: pct, sport: sport)))
                    local += d
                }
            }
            t += seg.duration
        }
        return out
    }
}

// MARK: - Profile

public struct UserProfile: StoredSettings, Hashable, Sendable {
    public var name: String
    public var weightKg: Double
    public var heightCm: Double
    public var ftp: Int
    /// Speed the rider can hold for about an hour on the treadmill; running workouts are percentages of it.
    public var thresholdSpeedKmh: Double
    /// Ids of the favourite workouts: a built-in workout's id, or `custom.<uid>` for the rider's own.
    public var favorites: [String]
    /// A calendar day (see `Birthday`); `nil` until entered.
    public var birthday: Date?
    /// Maximum heart rate entered by the rider; `nil` follows the estimate from the age.
    public var maxHeartRate: Int?

    /// A new profile with all defaults (the `StoredSettings` requirement).
    public init() { self.init(name: "") }

    public init(name: String = "", weightKg: Double = 75, heightCm: Double = 175, ftp: Int = 150,
                favorites: [String] = [], thresholdSpeedKmh: Double = 10,
                birthday: Date? = nil, maxHeartRate: Int? = nil) {
        self.birthday = birthday
        self.maxHeartRate = maxHeartRate
        self.name = name
        self.weightKg = weightKg
        self.heightCm = heightCm
        self.ftp = ftp
        self.favorites = favorites
        self.thresholdSpeedKmh = thresholdSpeedKmh
    }

    private enum CodingKeys: String, CodingKey { case name, weightKg, heightCm, ftp, favorites, thresholdSpeedKmh, birthday, maxHeartRate }

    /// Profiles saved before favourites existed have no `favorites` key.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        weightKg = try c.decodeIfPresent(Double.self, forKey: .weightKg) ?? 75
        heightCm = try c.decodeIfPresent(Double.self, forKey: .heightCm) ?? 175
        ftp = try c.decodeIfPresent(Int.self, forKey: .ftp) ?? 150
        favorites = try c.decodeIfPresent([String].self, forKey: .favorites) ?? []
        thresholdSpeedKmh = try c.decodeIfPresent(Double.self, forKey: .thresholdSpeedKmh) ?? 10
        birthday = try c.decodeIfPresent(Date.self, forKey: .birthday)
        maxHeartRate = try c.decodeIfPresent(Int.self, forKey: .maxHeartRate)
    }

    /// Age in full years on `date` (in `calendar`, the rider's time zone by default); `nil` without a birthday.
    public func age(on date: Date = Date(), calendar: Calendar = .current) -> Int? {
        guard let birthday else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let b = utc.dateComponents([.year, .month, .day], from: birthday)
        let n = calendar.dateComponents([.year, .month, .day], from: date)
        guard let by = b.year, let bm = b.month, let bd = b.day,
              let ny = n.year, let nm = n.month, let nd = n.day else { return nil }
        let years = ny - by - ((nm, nd) < (bm, bd) ? 1 : 0)
        return max(years, 0)
    }

    /// Maximum heart rate calculated from the age (`HeartRate.estimatedMax`); `nil` without a birthday.
    public func estimatedMaxHeartRate(on date: Date = Date(), calendar: Calendar = .current) -> Int? {
        age(on: date, calendar: calendar).map(HeartRate.estimatedMax(age:))
    }

    /// The maximum heart rate in use: the rider's own, else calculated from the age, else a default.
    public func effectiveMaxHeartRate(on date: Date = Date(), calendar: Calendar = .current) -> Int {
        if let own = maxHeartRate { return own.clamped(to: HeartRate.allowedMax) }
        return estimatedMaxHeartRate(on: date, calendar: calendar) ?? HeartRate.defaultMax
    }

    public func isFavorite(_ workoutID: String) -> Bool { favorites.contains(workoutID) }

    public mutating func setFavorite(_ workoutID: String, _ on: Bool) {
        favorites.removeAll { $0 == workoutID }
        if on { favorites.append(workoutID) }
    }

    public var bmi: Double {
        let m = heightCm / 100
        return m > 0 ? weightKg / (m * m) : 0
    }

    public var wattsPerKg: Double { weightKg > 0 ? Double(ftp) / weightKg : 0 }
}
