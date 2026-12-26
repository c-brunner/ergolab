// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// How a course is ridden or run. Stored with the course; the rider can change it before each start.
public struct CourseSettings: Codable, Equatable, Sendable {
    /// Running: belt speed as % of the rider's threshold speed (the grade is set as treadmill incline).
    public var runPercentThreshold: Double = 80
    /// Cycling: effort on flat ground, as % of FTP.
    public var bikeFlatPercentFTP: Double = 70
    /// Cycling: speed on flat ground in km/h. It sets how long the course takes and how much a climb costs.
    public var bikeFlatSpeedKmh: Double = 25

    public init() {}
    public init(runPercentThreshold: Double = 80, bikeFlatPercentFTP: Double = 70, bikeFlatSpeedKmh: Double = 25) {
        self.runPercentThreshold = runPercentThreshold
        self.bikeFlatPercentFTP = bikeFlatPercentFTP
        self.bikeFlatSpeedKmh = bikeFlatSpeedKmh
    }
}

/// Turns a route into a workout the engine can run: treadmill incline follows the grade, bike power follows
/// the grade through a simple riding model. Time based, like every workout: the course takes as long as
/// its length divided by the (virtual) speed.
public enum CourseWorkout {
    /// A course never asks for more than this share of FTP, or less than `minimumBikePercent`.
    public static let maximumBikePercent = 110.0
    public static let minimumBikePercent = 30.0
    /// Rider and bike on top of the rider's weight, in kg.
    public static let bikeMassKg = 10.0

    /// One stretch of the route.
    public struct Step: Equatable, Sendable {
        public var meters: Double
        /// Grade in percent (negative = downhill).
        public var gradePercent: Double
    }

    /// Steps of about `spacing` metres with the grade of each. Without elevation every grade is 0.
    public static func steps(points: [GeoPoint], spacing: Double = 50) -> [Step] {
        let samples = CourseMath.smoothed(CourseMath.resample(points, spacing: spacing), radius: 2)
        let hasElevation = samples.allSatisfy { $0.elevation != nil }
        return zip(samples, samples.dropFirst()).compactMap { a, b in
            let length = CourseMath.distance(a, b)
            guard length > 0.5 else { return nil }
            let grade = hasElevation ? ((b.elevation ?? 0) - (a.elevation ?? 0)) / length * 100 : 0
            return Step(meters: length, gradePercent: grade)
        }
    }

    /// Speed factor on a grade: slower uphill, a little faster downhill (0.35 ... 1.3 of the flat speed).
    public static func speedFactor(gradePercent: Double) -> Double {
        min(max(1 - 0.08 * gradePercent, 0.35), 1.3)
    }

    /// Bike power in watts for a stretch: the effort on the flat plus the power to lift rider and bike up the grade
    /// at the speed held there (negative on a descent, i.e. less), limited to `minimumBikePercent ... maximumBikePercent` of FTP.
    public static func bikeWatts(gradePercent: Double, settings: CourseSettings, ftp: Int, weightKg: Double) -> Double {
        let flat = settings.bikeFlatPercentFTP * Double(ftp) / 100
        let metresPerSecond = settings.bikeFlatSpeedKmh / 3.6 * speedFactor(gradePercent: gradePercent)
        let climbing = (weightKg + bikeMassKg) * 9.81 * (gradePercent / 100) * metresPerSecond
        let low = minimumBikePercent * Double(ftp) / 100, high = maximumBikePercent * Double(ftp) / 100
        return min(max(flat + climbing, low), high)
    }

    public static func workout(id: String, title: String, points: [GeoPoint], sport: Sport,
                               settings: CourseSettings, ftp: Int, thresholdSpeedKmh: Double,
                               weightKg: Double) -> Workout {
        let stats = CourseMath.stats(points)
        let range = WorkoutValidation.inclineRange
        let spacing = max(50, stats.distanceMeters / 1200)             // keeps a long ride below the segment limit
        // (seconds, intensity, incline) per step, then equal neighbours are joined.
        var pieces: [(seconds: Double, meters: Double, intensity: Double, incline: Double?)] = []
        for step in steps(points: points, spacing: spacing) {
            let seconds: Double, intensity: Double, incline: Double?
            if sport == .running {
                let kmh = RunMath.speedKmh(percent: settings.runPercentThreshold, threshold: thresholdSpeedKmh)
                seconds = step.meters / max(kmh / 3.6, 0.1)
                intensity = settings.runPercentThreshold
                incline = min(max((step.gradePercent * 2).rounded() / 2, range.lowerBound), range.upperBound)   // treadmill steps of 0.5 %
            } else {
                let watts = bikeWatts(gradePercent: step.gradePercent, settings: settings, ftp: ftp, weightKg: weightKg)
                seconds = step.meters / (settings.bikeFlatSpeedKmh / 3.6 * speedFactor(gradePercent: step.gradePercent))
                intensity = (watts / Double(max(ftp, 1)) * 100).rounded()
                // The grade rides along (0.5 % steps): a trainer that simulates slopes is sent it instead of the power.
                incline = (step.gradePercent.clamped(to: BikeControlSettings.gradeRange) * 2).rounded() / 2
            }
            if let last = pieces.last, last.intensity == intensity, last.incline == incline {
                pieces[pieces.count - 1].seconds += seconds
                pieces[pieces.count - 1].meters += step.meters
            } else {
                pieces.append((seconds, step.meters, intensity, incline))
            }
        }
        // Stretches shorter than the shortest allowed segment are absorbed by the one before.
        var merged: [(seconds: Double, meters: Double, intensity: Double, incline: Double?)] = []
        for piece in pieces {
            if piece.seconds < WorkoutValidation.minSegmentSeconds, !merged.isEmpty {
                merged[merged.count - 1].seconds += piece.seconds
                merged[merged.count - 1].meters += piece.meters
            } else {
                merged.append(piece)
            }
        }
        // Whole seconds, carrying the rounding error forward so the total stays right.
        var carry = 0.0
        let segments: [Segment] = merged.map { piece in
            let exact = piece.seconds + carry
            let whole = max(exact.rounded(), WorkoutValidation.minSegmentSeconds)
            carry = exact - whole
            return Segment(duration: whole, startIntensity: piece.intensity, inclinePercent: piece.incline,
                           distanceMeters: max(piece.meters, 0.1))
        }
        let kilometres = stats.distanceMeters / 1000
        var summary = String(format: "%.1f km", kilometres)
        if stats.hasElevation { summary += String(format: ", %.0f m climbing, %.0f m descending", stats.ascentMeters, stats.descentMeters) }
        summary += sport == .running ? ". The treadmill incline follows the route." : ". The power follows the route's climbs and descents."
        let steepness = stats.distanceMeters > 0 ? stats.ascentMeters / stats.distanceMeters * 100 : 0
        return Workout(id: id, title: title, summary: summary, goal: steepness > 2 ? .climbing : .endurance,
                       difficulty: min(5, max(1, 1 + Int(steepness.rounded()) + Int(kilometres / 25))),
                       segments: segments, sport: sport)
    }
}
