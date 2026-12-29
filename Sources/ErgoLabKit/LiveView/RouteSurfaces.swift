// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A road, track or path of the map that the route can follow, with the look it has as the ride's own way.
public struct RideWay: Sendable, Equatable {
    /// `nil`: a road without a mapped surface (the setting decides).
    public var surface: RoadSurface?
    /// Tracks, cycleways, footways and paths: narrow, without lane lines, posts and guard rails.
    public var isPath: Bool
    /// The `width` tag in metres (paths only, roads keep the width of their surface).
    public var width: Double?
    public var points: [SIMD2<Double>]

    public init(surface: RoadSurface?, isPath: Bool, width: Double? = nil, points: [SIMD2<Double>]) {
        self.surface = surface
        self.isPath = isPath
        self.width = width
        self.points = points
    }

    /// Reads a highway way. Most mountain paths and forest tracks have no `surface` tag: the kind of way, the track grade and the hiking scale
    /// say what they look like. Stairs and unknown kinds give `nil`.
    public static func make(tags: [String: String], points: [SIMD2<Double>]) -> RideWay? {
        guard points.count >= 2, let kind = tags["highway"].flatMap({ StreetKind.kind(highway: $0) }) else { return nil }
        let tag = tags["surface"]
        guard kind == .track || kind == .path else {
            return RideWay(surface: tag.flatMap { OverpassParser.roadSurface(for: $0) }, isPath: false, points: points)
        }
        let width = tags["width"].flatMap { Double($0.replacingOccurrences(of: "m", with: "").trimmingCharacters(in: .whitespaces)) }
        let look = look(highway: tags["highway"] ?? "", surface: tag, grade: tags["tracktype"], hiking: tags["sac_scale"])
        // (Sand, mud and grass are as wide as the way that they lie on: a track or a path.)
        let usual: Double? = kind == .track ? (look == .sand || look == .mud ? Double(RoadSurface.track.width) : nil)
            : (look == .meadow ? Double(RoadSurface.trail.width) : nil)
        return RideWay(surface: look, isPath: true, width: width.map { min(max($0, 0.8), 4) } ?? usual, points: points)
    }

    /// The look of a track or path.
    static func look(highway: String, surface: String?, grade: String?, hiking: String?) -> RoadSurface {
        let loose = highway == "track" ? RoadSurface.track : .gravelPath
        switch surface {
        case "wood": return .boardwalk
        case "rock", "stone", "bare_rock", "scree", "rocks": return .rocky
        case "gravel", "fine_gravel", "compacted", "pebblestone", "unpaved": return loose
        case "sand": return .sand
        case "mud": return .mud
        case "grass": return .meadow
        case "dirt", "ground", "earth", "woodchips": return highway == "track" ? .track : .trail
        case let tag?: if OverpassParser.roadSurface(for: tag) == .asphalt { return .pavedPath }
        case nil: break
        }
        // Nothing known about the surface.
        switch highway {
        // (Grade 5 is a track on soft ground that is hardly to be seen in the grass.)
        case "track": return grade == "grade1" ? .pavedPath : (grade == "grade5" ? .meadow : .track)
        case "cycleway", "footway": return .pavedPath
        default: return hiking == nil || hiking == "hiking" || hiking == "strolling" ? .trail : .rocky
        }
    }
}

/// What the ride's way looks like along the route: runs of one surface with their widths. Everything that has to know how wide the way is and how
/// it lies in the ground asks here, so that the terrain, the ribbon, the plants, the rider and the camera agree.
///
/// A road lies 0.45 m above the ground heights in a cut of 0.8 m, which its 6 m hide. A path of 1.4 m would look like a plank in the air, so along
/// paths both shrink (`cut`, `lift`), blended over `blend` metres inside the path.
public struct RouteSurfaces: Sendable, Equatable {
    public struct Run: Sendable, Equatable {
        public var start: Double
        public var end: Double
        public var surface: RoadSurface
        public var width: Double
    }

    /// The way at one place of the route, as matched with the map.
    public struct Sample: Sendable, Equatable {
        public var surface: RoadSurface?
        public var isPath: Bool
        public var width: Double?
        public init(surface: RoadSurface?, isPath: Bool, width: Double? = nil) {
            self.surface = surface
            self.isPath = isPath
            self.width = width
        }
    }

    public static let sampleSpacing = 5.0
    /// Runs shorter than this are swallowed by a neighbour (a crossing, a wrong match).
    static let shortestRun = 40.0
    /// Gaps without a mapped way up to this length take the surface before them.
    static let longestGap = 120.0
    static let blend = 25.0
    /// Metres on each side of a change over which the width goes over.
    static let taper = 6.0
    static let roadCut = 0.8, pathCut = 0.12
    static let pathLift = 0.12

    /// Sorted, without overlaps. Between them, and without any, the fallback counts.
    public private(set) var runs: [Run] = []
    public var fallback: RoadSurface
    /// The course ends here; beyond both of its ends the first and last surface go on (so that a path keeps its shape up to the finish).
    private var length: Double

    public init(fallback: RoadSurface, runs: [Run] = []) {
        self.fallback = fallback
        self.runs = runs.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        length = self.runs.last?.end ?? 0
    }

    /// The runs from the matched samples (`samples[i]` stands for the `sampleSpacing` metres from `i * sampleSpacing`; `nil` = no way of the
    /// map there, or not known yet).
    public init(samples: [Sample?], fallback: RoadSurface) {
        self.init(fallback: fallback)
        length = Double(samples.count) * Self.sampleSpacing
        struct Piece { var count: Int; var surface: RoadSurface?; var widths: [Double] }
        let roadFallback = fallback.isPath ? RoadSurface.asphalt : fallback
        var pieces: [Piece] = []
        func append(_ surface: RoadSurface?, _ width: Double?) {
            if let last = pieces.last, last.surface == surface { pieces[pieces.count - 1].count += 1 } else { pieces.append(Piece(count: 1, surface: surface, widths: [])) }
            if let width { pieces[pieces.count - 1].widths.append(width) }
        }
        for sample in samples { append(sample.map { $0.surface ?? roadFallback }, sample?.width) }
        func merge() {
            var merged: [Piece] = []
            for piece in pieces {
                if let last = merged.last, last.surface == piece.surface {
                    merged[merged.count - 1].count += piece.count
                    merged[merged.count - 1].widths += piece.widths
                } else { merged.append(piece) }
            }
            pieces = merged
        }
        // Small gaps first, then the short runs, the shortest first (into the longer neighbour).
        for i in pieces.indices where pieces[i].surface == nil && Double(pieces[i].count) * Self.sampleSpacing <= Self.longestGap {
            if i > 0, let before = pieces[i - 1].surface { pieces[i].surface = before } else if i + 1 < pieces.count { pieces[i].surface = pieces[i + 1].surface }
        }
        merge()
        while let i = pieces.indices.filter({ pieces[$0].surface != nil && Double(pieces[$0].count) * Self.sampleSpacing < Self.shortestRun
            && (($0 > 0 && pieces[$0 - 1].surface != nil) || ($0 + 1 < pieces.count && pieces[$0 + 1].surface != nil)) })
            .min(by: { pieces[$0].count < pieces[$1].count }) {
            let before = i > 0 && pieces[i - 1].surface != nil ? pieces[i - 1].count : -1
            let after = i + 1 < pieces.count && pieces[i + 1].surface != nil ? pieces[i + 1].count : -1
            pieces[i].surface = pieces[before >= after ? i - 1 : i + 1].surface
            pieces[i].widths = []
            merge()
        }
        var index = 0
        for piece in pieces {
            let start = Double(index) * Self.sampleSpacing
            index += piece.count
            guard let surface = piece.surface else { continue }
            // Half of the run has to have a mapped width.
            let mapped = surface.isPath && piece.widths.count * 2 > piece.count ? piece.widths.sorted()[piece.widths.count / 2] : nil
            runs.append(Run(start: start, end: Double(index) * Self.sampleSpacing, surface: surface, width: mapped ?? Double(surface.width)))
        }
    }

    private func run(at place: Double) -> Run? {
        let distance = max(min(place, length - 0.01), 0)
        var low = 0, high = runs.count
        while low < high {
            let mid = (low + high) / 2
            if runs[mid].end <= distance { low = mid + 1 } else { high = mid }
        }
        return low < runs.count && runs[low].start <= distance ? runs[low] : nil
    }

    public func surface(at distance: Double) -> RoadSurface { run(at: distance)?.surface ?? fallback }
    public func isPath(at distance: Double) -> Bool { surface(at: distance).isPath }

    private func plainWidth(at distance: Double) -> Double { run(at: distance)?.width ?? Double(fallback.width) }

    /// The width of the ribbon: the width of the run, going over to the next one within `taper` metres on both sides of the change.
    public func width(at distance: Double) -> Double {
        let before = plainWidth(at: distance - Self.taper), here = plainWidth(at: distance), after = plainWidth(at: distance + Self.taper)
        if before == here && here == after { return here }
        var sum = 0.0
        for i in -4...4 { sum += plainWidth(at: distance + Double(i) * Self.taper / 4) }
        return sum / 9
    }

    /// How far to the right of the middle one rides: the middle of the right lane on a road, the middle of a path (there is no room for two sides).
    /// Where a road becomes a path it goes over within `laneChange` metres on both sides: the mean of the offsets there, with weights that fall to zero
    /// at both ends, taken exactly and not from samples, so that the bike glides over and does not hop.
    public func ridingOffset(at distance: Double) -> Double {
        func plain(_ d: Double) -> Double { isPath(at: d) ? 0 : plainWidth(at: d) / 4 }
        let from = distance - Self.laneChange, to = distance + Self.laneChange
        // (Beyond both ends of the course the first and the last surface go on, so there are no changes at the ends.)
        var changes: [Double] = []
        for run in runs where run.end > from && run.start < to {
            for place in [run.start, run.end] where place > max(from, 0) && place < min(to, length) && place != changes.last { changes.append(place) }
        }
        if changes.isEmpty { return plain(distance) }
        /// The share of the weights that lies before a place.
        func share(_ place: Double) -> Double {
            let x = min(max((place - distance) / Self.laneChange, -1), 1)
            return x < 0 ? (1 + x) * (1 + x) / 2 : 1 - (1 - x) * (1 - x) / 2
        }
        var sum = 0.0, start = from
        for end in changes + [to] {
            sum += plain((start + end) / 2) * (share(end) - share(start))
            start = end
        }
        return sum
    }
    static let laneChange = 20.0

    /// 0 on a road, 1 on a path, rising within the path so that a road has its full cut up to its end.
    public func pathShare(at distance: Double) -> Double {
        guard isPath(at: distance) else { return 0 }
        guard let index = runs.firstIndex(where: { $0.end > distance }) ?? runs.indices.last else { return 1 }
        // How far it is to the next road on both sides (the stretches between the runs have the fallback).
        var nearest = Self.blend
        var low = max(min(distance, length), 0), high = low
        if runs[index].start <= low {
            (low, high) = (runs[index].start, runs[index].end)
            var i = index
            while i > 0, distance - low < Self.blend, runs[i - 1].surface.isPath, runs[i - 1].end >= low - 0.01 { i -= 1; low = runs[i].start }
            i = index
            while i + 1 < runs.count, high - distance < Self.blend, runs[i + 1].surface.isPath, runs[i + 1].start <= high + 0.01 { i += 1; high = runs[i].end }
            // Beyond a run lies the fallback, or the end of the course.
            if low > 0.01, !isPath(at: low - 0.01) { nearest = min(nearest, distance - low) }
            if high < length - 0.01, !isPath(at: high + 0.01) { nearest = min(nearest, high - distance) }
        } else {
            // Between the runs, where the fallback is a path.
            if index > 0, !runs[index - 1].surface.isPath { nearest = min(nearest, distance - runs[index - 1].end) }
            if !runs[index].surface.isPath { nearest = min(nearest, runs[index].start - distance) }
        }
        return smoothstep(0, Self.blend, max(nearest, 0))
    }

    /// Metres that the ribbon and everything on it lie above the ground heights.
    public func lift(at distance: Double) -> Double {
        let road = Double(SceneryChunk.roadLift)
        return road + (Self.pathLift - road) * pathShare(at: distance)
    }

    /// Metres that the fine terrain is lowered under the way.
    public func cut(at distance: Double) -> Double { Self.roadCut + (Self.pathCut - Self.roadCut) * pathShare(at: distance) }

    /// How far (m) the fine terrain lies lower at a place (`SceneryRules.roadTrench` along the route, less along paths). Where several legs of the
    /// route pass close by, the deepest cut counts.
    public func trench(route: LocalRoute, east: Double, north: Double) -> Double {
        guard runs.contains(where: { $0.surface.isPath }) || fallback.isPath else {
            return SceneryRules.roadTrench(distance: route.distanceToRoute(east: east, north: north))
        }
        // (`cut` of the nearest points only: legs that are not hairpins give the same value again and again.)
        return route.largest(east: east, north: north) { distance, along in
            SceneryRules.roadTrench(distance: distance) * cut(at: along) / Self.roadCut
        }
    }

    /// The parts of the route (metres) where the cut in the terrain differs from another profile's: the terrain there has to be built again.
    public func changes(from other: RouteSurfaces, length: Double, step: Double = 25) -> [ClosedRange<Double>] {
        var ranges: [ClosedRange<Double>] = []
        var d = 0.0
        while d <= length {
            if abs(cut(at: d) - other.cut(at: d)) > 0.02 {
                if let last = ranges.last, d - last.upperBound <= step * 1.5 { ranges[ranges.count - 1] = last.lowerBound...d } else { ranges.append(d...d) }
            }
            d += step
        }
        return ranges
    }

    /// Whether anything of the way (surface, width) differs from another profile between two distances.
    public func differs(from other: RouteSurfaces, from start: Double, to end: Double) -> Bool {
        var d = start - Self.blend
        while d <= end + Self.blend {
            if surface(at: d) != other.surface(at: d) || abs(plainWidth(at: d) - other.plainWidth(at: d)) > 0.05 { return true }
            d += Self.sampleSpacing
        }
        return false
    }
}

public enum RideWayMatcher {
    /// The way of the map that the route follows at every `RouteSurfaces.sampleSpacing` metres of `indices`: the nearest one that runs in the same
    /// direction. `pathPenalty` is what a path beside a road has to be nearer to win (a cycleway runs along many roads, and a course routed on the
    /// road can lie some metres beside it). An earthen path in a forest gets the forest floor.
    public static func samples(route: LocalRoute, indices: Range<Int>, ways: [RideWay], pathPenalty: Double, maxDistance: Double = 12,
                               landClass: (SIMD2<Double>) -> LandClass = { _ in .unknown }) -> [RouteSurfaces.Sample?] {
        struct Segment { var a: SIMD2<Double>; var b: SIMD2<Double>; var way: Int }
        struct Cell: Hashable { var x: Int, y: Int }
        // The segments in a grid of 50 m, each one in every cell its box (with the margin) touches.
        let size = 50.0
        var grid: [Cell: [Segment]] = [:]
        let places = indices.map { route.point(at: (Double($0) + 0.5) * RouteSurfaces.sampleSpacing) }
        guard let first = places.first else { return [] }
        var low = first, high = first
        for p in places { low = simd_min(low, p); high = simd_max(high, p) }
        for (index, way) in ways.enumerated() where way.points.count >= 2 {
            for i in 0..<(way.points.count - 1) {
                let a = way.points[i], b = way.points[i + 1]
                let from = simd_max(simd_min(a, b), low) - maxDistance, to = simd_min(simd_max(a, b), high) + maxDistance
                guard from.x <= to.x, from.y <= to.y else { continue }
                for x in Int((from.x / size).rounded(.down))...Int((to.x / size).rounded(.down)) {
                    for y in Int((from.y / size).rounded(.down))...Int((to.y / size).rounded(.down)) {
                        grid[Cell(x: x, y: y), default: []].append(Segment(a: a, b: b, way: index))
                    }
                }
            }
        }
        return zip(indices, places).map { index, p in
            let tangent = route.tangent(at: (Double(index) + 0.5) * RouteSurfaces.sampleSpacing)
            var best = maxDistance
            var found: Int?
            for segment in grid[Cell(x: Int((p.x / size).rounded(.down)), y: Int((p.y / size).rounded(.down)))] ?? [] {
                let d = segment.b - segment.a
                let length = simd_length(d)
                guard length > 1e-6, abs(simd_dot(d / length, tangent)) > 0.75 else { continue }
                let t = min(max(simd_dot(p - segment.a, d) / (length * length), 0), 1)
                let distance = simd_length(p - (segment.a + d * t)) + (ways[segment.way].isPath ? pathPenalty : 0)
                if distance < best { best = distance; found = segment.way }
            }
            guard let found else { return nil }
            let way = ways[found]
            var surface = way.surface
            // No bare earth and no meadow under trees.
            if way.surface == .trail || way.surface == .meadow, landClass(p) == .forest {
                surface = way.surface == .trail || way.width ?? 3 < 2 ? .forestTrail : .track
            }
            return RouteSurfaces.Sample(surface: surface, isPath: way.isPath, width: way.width)
        }
    }
}
