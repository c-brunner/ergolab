// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// A point of a course route. `elevation` (metres above sea level) is `nil` until it has been looked up
/// or read from a GPX file.
public struct GeoPoint: Codable, Equatable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var elevation: Double?

    public init(latitude: Double, longitude: Double, elevation: Double? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.elevation = elevation
    }
}

public struct CourseStats: Equatable, Sendable {
    public var distanceMeters: Double
    public var ascentMeters: Double
    public var descentMeters: Double
    public var lowestMeters: Double?
    public var highestMeters: Double?
    /// Steepest climb and descent in percent (descent is negative); 0 without elevation.
    public var steepestClimbPercent: Double
    public var steepestDescentPercent: Double
    public var hasElevation: Bool
}

/// Geometry of a route: distances, resampling, smoothing and grades.
public enum CourseMath {
    /// Distance in metres between two points (haversine on a spherical earth, ample for routes).
    public static func distance(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let radius = 6_371_008.8
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLat = lat2 - lat1, dLon = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * radius * asin(min(1, sqrt(h)))
    }

    public static func totalDistance(_ points: [GeoPoint]) -> Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    /// Points every `spacing` metres along the route (plus the last point), latitude, longitude and elevation
    /// interpolated linearly. Elevation is kept only where both neighbours have one.
    public static func resample(_ points: [GeoPoint], spacing: Double) -> [GeoPoint] {
        guard points.count >= 2, spacing > 0 else { return points }
        var out = [points[0]]
        var carried = 0.0                       // distance since the last emitted point
        for (a, b) in zip(points, points.dropFirst()) {
            let length = distance(a, b)
            guard length > 0 else { continue }
            var at = spacing - carried
            while at < length {
                let t = at / length
                var elevation: Double?
                if let ea = a.elevation, let eb = b.elevation { elevation = ea + (eb - ea) * t }
                out.append(GeoPoint(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                    longitude: a.longitude + (b.longitude - a.longitude) * t,
                                    elevation: elevation))
                at += spacing
            }
            carried = length - (at - spacing)
        }
        if let last = points.last, let kept = out.last, kept != last, distance(kept, last) > 0.5 { out.append(last) }
        return out
    }

    /// Elevations averaged over `radius` neighbours on each side. Elevation data from a map service is
    /// noisy (it comes from a coarse grid), and a few metres of noise are a steep grade over 50 m.
    public static func smoothed(_ points: [GeoPoint], radius: Int) -> [GeoPoint] {
        guard radius > 0, points.allSatisfy({ $0.elevation != nil }) else { return points }
        let heights = points.map { $0.elevation ?? 0 }
        return points.enumerated().map { index, point in
            // The window shrinks towards the ends so that the first and last heights stay as they are
            // (a one-sided average would pull them towards the middle and flatten a climb at its foot).
            let reach = min(radius, index, points.count - 1 - index)
            let lo = index - reach, hi = index + reach
            var smoothedPoint = point
            smoothedPoint.elevation = heights[lo...hi].reduce(0, +) / Double(hi - lo + 1)
            return smoothedPoint
        }
    }

    /// Distance, climbing and grades of a route, from `spacing`-metre samples with smoothed elevation.
    public static func stats(_ points: [GeoPoint], spacing: Double = 50, smoothingRadius: Int = 2) -> CourseStats {
        let distance = totalDistance(points)
        let samples = smoothed(resample(points, spacing: spacing), radius: smoothingRadius)
        let hasElevation = samples.count >= 2 && samples.allSatisfy { $0.elevation != nil }
        var ascent = 0.0, descent = 0.0, climb = 0.0, drop = 0.0
        if hasElevation {
            for (a, b) in zip(samples, samples.dropFirst()) {
                let length = CourseMath.distance(a, b)
                let delta = (b.elevation ?? 0) - (a.elevation ?? 0)
                if delta > 0 { ascent += delta } else { descent -= delta }
                if length > 1 {
                    let grade = delta / length * 100
                    climb = max(climb, grade); drop = min(drop, grade)
                }
            }
        }
        let heights = samples.compactMap(\.elevation)
        return CourseStats(distanceMeters: distance, ascentMeters: ascent, descentMeters: descent,
                           lowestMeters: hasElevation ? heights.min() : nil,
                           highestMeters: hasElevation ? heights.max() : nil,
                           steepestClimbPercent: climb, steepestDescentPercent: drop, hasElevation: hasElevation)
    }

    /// Elevation profile for a chart: cumulative distance in metres and smoothed height, about `maxPoints` long.
    public static func profile(_ points: [GeoPoint], maxPoints: Int = 300) -> [(distance: Double, elevation: Double)] {
        let total = totalDistance(points)
        guard total > 0 else { return [] }
        let samples = smoothed(resample(points, spacing: max(10, total / Double(maxPoints))), radius: 2)
        var out: [(Double, Double)] = []
        var along = 0.0
        for (index, point) in samples.enumerated() {
            if index > 0 { along += distance(samples[index - 1], point) }
            if let height = point.elevation { out.append((along, height)) }
        }
        return out
    }
}

/// A route with its cumulative distances, to find where the rider is after a given number of metres.
public struct CourseTrack: Sendable, Equatable {
    public let points: [GeoPoint]
    /// `cumulative[i]` is the distance in metres from the start to `points[i]`.
    public let cumulative: [Double]

    public init(points: [GeoPoint]) {
        self.points = points
        var total = 0.0
        var sums: [Double] = []
        for (index, point) in points.enumerated() {
            if index > 0 { total += CourseMath.distance(points[index - 1], point) }
            sums.append(total)
        }
        self.cumulative = sums
    }

    public var totalMeters: Double { cumulative.last ?? 0 }

    /// The position `meters` from the start (clamped to the route), interpolated between the two surrounding points.
    public func coordinate(at meters: Double) -> GeoPoint? {
        guard let first = points.first, let last = points.last else { return nil }
        if meters <= 0 { return first }
        if meters >= totalMeters { return last }
        var low = 0, high = points.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if cumulative[mid] <= meters { low = mid } else { high = mid }
        }
        let span = cumulative[high] - cumulative[low]
        let f = span > 0 ? (meters - cumulative[low]) / span : 0
        let a = points[low], b = points[high]
        let elevation: Double? = (a.elevation != nil && b.elevation != nil) ? a.elevation! + (b.elevation! - a.elevation!) * f : nil
        return GeoPoint(latitude: a.latitude + (b.latitude - a.latitude) * f,
                        longitude: a.longitude + (b.longitude - a.longitude) * f, elevation: elevation)
    }

    /// The part of the route up to `meters`, ending at the interpolated position.
    public func covered(upTo meters: Double) -> [GeoPoint] {
        guard let end = coordinate(at: meters) else { return [] }
        let count = cumulative.filter { $0 < meters }.count
        return Array(points.prefix(count)) + [end]
    }
}
