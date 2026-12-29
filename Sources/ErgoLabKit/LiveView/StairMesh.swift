// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A flight of stairs from the map (`highway=steps`), in the open air and above the ground.
public struct OSMStairs: Sendable, Equatable {
    public enum Material: Sendable, Equatable { case stone, concrete, wood, metal, earth }

    public var points: [SIMD2<Double>]
    /// `nil`: no surface mapped.
    public var material: Material?
    public var count: Int?
    public var width: Double?
    /// Handrails, seen in the direction of the way.
    public var railLeft: Bool
    public var railRight: Bool

    public init(points: [SIMD2<Double>], material: Material? = nil, count: Int? = nil, width: Double? = nil, railLeft: Bool = false, railRight: Bool = false) {
        self.points = points
        self.material = material
        self.count = count
        self.width = width
        self.railLeft = railLeft
        self.railRight = railRight
    }

    /// `nil` for anything else than stairs, and for stairs in a building, in a tunnel or below the ground (an underpass, a station).
    public static func make(tags: [String: String], points: [SIMD2<Double>]) -> OSMStairs? {
        guard tags["highway"] == "steps", points.count >= 2 else { return nil }
        if let indoor = tags["indoor"], indoor != "no" { return nil }
        if let tunnel = tags["tunnel"], tunnel != "no" { return nil }
        if tags["location"] == "underground" || (tags["layer"] ?? "").hasPrefix("-") { return nil }
        if (tags["level"] ?? "").split(separator: ";").contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("-") }) { return nil }
        var material: Material?
        switch tags["surface"] ?? "" {
        case "wood": material = .wood
        case "metal", "metal_grid": material = .metal
        case "concrete", "asphalt", "paved", "paving_stones", "concrete:plates": material = .concrete
        case "sett", "stone", "cobblestone", "unhewn_cobblestone", "rock", "bare_rock": material = .stone
        case "dirt", "ground", "earth", "gravel", "fine_gravel", "compacted", "unpaved", "grass", "pebblestone", "woodchips": material = .earth
        default: break
        }
        // Steps on a hiking path are logs or stones with earth between them.
        if material == nil, tags["sac_scale"] != nil { material = .earth }
        func yes(_ key: String) -> Bool { tags[key].map { $0 != "no" } ?? false }
        let width = tags["width"].flatMap { Double($0.replacingOccurrences(of: "m", with: "").trimmingCharacters(in: .whitespaces)) }
        let sided = tags["handrail:left"] != nil || tags["handrail:right"] != nil || yes("handrail:both")
        return OSMStairs(points: points, material: material, count: tags["step_count"].flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil },
                         width: width.map { min(max($0, 0.8), 8) },
                         railLeft: yes("handrail:left") || yes("handrail:both"), railRight: yes("handrail:right") || yes("handrail:both") || (!sided && yes("handrail")))
    }
}

/// The pieces in which a course asks for its stairs. There are few of them (0 to 15 along the first courses), so 20 km go into one small question.
public enum OSMStairWindows {
    public static let length = 20_000.0
    /// How far from the route (m) stairs are drawn.
    public static let reach = 120.0

    public static func count(route: LocalRoute) -> Int { max(Int((route.totalMeters / length).rounded(.up)), 1) }

    public static func index(atDistance meters: Double, route: LocalRoute) -> Int { min(max(Int(meters / length), 0), count(route: route) - 1) }

    public static func indices(route: LocalRoute, from start: Double, to end: Double) -> [Int] {
        guard !route.isEmpty else { return [] }
        let first = index(atDistance: start, route: route), last = index(atDistance: end, route: route)
        return first <= last ? Array(first...last) : []
    }

    /// Points along the piece, close enough together that the circles around them leave no gap in a hairpin.
    public static func corridor(route: LocalRoute, index: Int, frame: LocalFrame, spacing: Double = 60) -> [GeoPoint] {
        let start = Double(index) * length, end = min(start + length, route.totalMeters)
        return (0...max(Int(((end - start) / spacing).rounded(.up)), 1)).map { i in
            let p = route.point(at: min(start + Double(i) * spacing, end))
            let geo = frame.geo(east: p.x, north: p.y)
            return GeoPoint(latitude: geo.latitude, longitude: geo.longitude)
        }
    }

    /// The stairs of an answer by the 1 km detail piece they are drawn with. A flight that two answers know belongs to the piece nearest to it.
    public static func byPiece(_ stairs: [OSMStairs], route: LocalRoute, window: Int) -> [Int: [OSMStairs]] {
        var result: [Int: [OSMStairs]] = [:]
        for flight in stairs {
            let nearest = flight.points.compactMap { route.nearest(east: $0.x, north: $0.y, limit: reach) }.min { $0.distance < $1.distance }
            guard let nearest, index(atDistance: nearest.along, route: route) == window else { continue }
            result[OSMDetails.index(atDistance: nearest.along, route: route), default: []].append(flight)
        }
        return result
    }
}

/// Stairs as real steps: level treads with a darker front, on a body that reaches into the ground, and handrails where the map has them. The steps
/// take their rise from the terrain, because only then both ends meet the ground; the mapped number of steps counts where it fits that rise.
///
/// Stairs that the ride itself climbs lie on its path, as wide as the path. Their treads stand up to one riser above it, so the rider is raised by
/// half a riser there (`Climb`).
public enum StairMesh {
    /// A flight on the ride's own way: where it is and how much higher the feet are there.
    public struct Climb: Sendable, Equatable {
        public var range: ClosedRange<Double>
        public var lift: Double

        /// Metres to add to the height of the way, blended over a metre at both ends.
        public func lift(at distance: Double) -> Double {
            let outside = max(range.lowerBound - distance, distance - range.upperBound, 0)
            return lift * max(1 - outside, 0)
        }
    }

    public struct Result: Sendable {
        public var mesh = MeshData()
        public var skipped = 0
        public var count = 0
        public var treads = 0
        public var climbs: [Climb] = []
    }

    static let riser = 0.17, defaultWidth = 1.6, railHeight = 0.95
    static let treadLength = 0.27...1.0
    /// A new height is read from the terrain at least this often along a flight.
    static let knotSpacing = 6.0
    static let treadLimit = 4000

    /// The stretch of the route that a flight lies on, if the ride climbs it: every point close to the route, and as long along it as it is itself.
    static func rideRange(_ flight: OSMStairs, route: LocalRoute, surfaces: RouteSurfaces) -> ClosedRange<Double>? {
        var low = Double.infinity, high = -Double.infinity, length = 0.0
        for (i, p) in flight.points.enumerated() {
            guard let near = route.nearest(east: p.x, north: p.y, limit: 6), near.distance < 2.5 else { return nil }
            low = min(low, near.along)
            high = max(high, near.along)
            if i > 0 { length += simd_distance(flight.points[i - 1], p) }
        }
        guard high - low > 0.7 * length, high - low < 1.4 * length + 1, surfaces.isPath(at: (low + high) / 2) else { return nil }
        return low...high
    }

    /// Above `snowLine` trodden snow lies on the steps, as on the paths (`SceneryRules.isSnowy`), but not on a metal grating.
    public static func build(stairs: [OSMStairs], route: LocalRoute, surfaces: RouteSurfaces, snowLine: Double = .infinity,
                             heightAt: (_ east: Double, _ north: Double) -> Double?) -> Result {
        var result = Result()
        for flight in stairs where flight.points.count >= 2 && result.treads < treadLimit {
            if let range = rideRange(flight, route: route, surfaces: surfaces) {
                let middle = (range.lowerBound + range.upperBound) / 2
                let material = flight.material ?? (surfaces.surface(at: middle) == .pavedPath ? .stone : .earth)
                let lift = surfaces.lift(at: middle)
                // Exactly along the route, so that the steps lie on the ribbon.
                let forward = (route.nearest(east: flight.points[0].x, north: flight.points[0].y, limit: 6)?.along ?? range.lowerBound) <= middle
                let pieces = max(Int(((range.upperBound - range.lowerBound) / 3).rounded(.up)), 1)
                let line = (0...pieces).map { i -> SIMD2<Double> in
                    let share = Double(i) / Double(pieces)
                    return route.point(at: range.lowerBound + (range.upperBound - range.lowerBound) * (forward ? share : 1 - share))
                }
                let width = surfaces.width(at: middle)
                // The path leans with a slope, and the steps with it (level ones would vanish in it on the uphill side).
                let treads = add(line, flight, material: material, width: width, snowLine: snowLine, into: &result.mesh) { p, across in
                    guard let centre = heightAt(p.x, p.y) else { return nil }
                    func edge(_ q: SIMD2<Double>) -> Double { min(max(heightAt(q.x, q.y) ?? centre, centre - 0.6), centre + 0.6) + lift + 0.02 }
                    return (edge(p + across * (width / 2)), edge(p - across * (width / 2)))
                }
                guard let treads else { result.skipped += 1; continue }
                result.count += 1
                result.treads += treads.count
                result.climbs.append(Climb(range: range, lift: min(treads.riser, 0.3) / 2))
                continue
            }
            let width = flight.width ?? defaultWidth
            for line in clear(flight.points, route: route, surfaces: surfaces, half: width / 2) {
                // As high over the ground as the paths of the map that lead to it, and never under the uphill side of a slope.
                let treads = add(line, flight, material: flight.material ?? .stone, width: width, snowLine: snowLine, into: &result.mesh) { p, across in
                    guard let middle = heightAt(p.x, p.y) else { return nil }
                    let a = p + across * (width / 2), b = p - across * (width / 2)
                    let level = max(middle + StreetMesh.streetLift, max(heightAt(a.x, a.y) ?? middle, heightAt(b.x, b.y) ?? middle) + 0.05)
                    return (level, level)
                }
                guard let treads else { result.skipped += 1; continue }
                result.count += 1
                result.treads += treads.count
            }
        }
        return result
    }

    /// The parts of a line beside the ride's way (stairs often start at it), without scraps shorter than a metre.
    static func clear(_ points: [SIMD2<Double>], route: LocalRoute, surfaces: RouteSurfaces, half: Double) -> [[SIMD2<Double>]] {
        var runs: [[SIMD2<Double>]] = [], current: [SIMD2<Double>] = []
        func close() {
            if zip(current, current.dropFirst()).reduce(0, { $0 + simd_distance($1.0, $1.1) }) >= 1 { runs.append(current) }
            current = []
        }
        for p in BarrierMesh.resample(points, step: 0.5) {
            if let near = route.nearest(east: p.x, north: p.y, limit: 16), near.distance < surfaces.width(at: near.along) / 2 + half + 0.2 { close() } else { current.append(p) }
        }
        close()
        return runs
    }

    /// One flight along a line. `level` is the height of the left and the right edge at a place (`across`: unit vector to the left). `nil` when a height is missing.
    private static func add(_ line: [SIMD2<Double>], _ flight: OSMStairs, material: OSMStairs.Material, width: Double, snowLine: Double,
                            into mesh: inout MeshData,
                            level: (_ p: SIMD2<Double>, _ across: SIMD2<Double>) -> (left: Double, right: Double)?) -> (count: Int, riser: Double)? {
        // Knots at the corners and every few metres; the steps between two knots are alike.
        let knots = thinned(line)
        guard knots.count >= 2 else { return (0, 0) }
        let normals = BarrierMesh.normals(knots)
        var heights: [Double] = [], tilts: [Double] = []          // the middle, and half the rise to the left edge
        for (p, n) in zip(knots, normals) {
            guard let h = level(p, n) else { return nil }
            heights.append((h.left + h.right) / 2)
            tilts.append((h.left - h.right) / 2)
        }
        let climb = zip(heights, heights.dropFirst()).reduce(0) { $0 + abs($1.1 - $1.0) }
        var target = riser
        if let count = flight.count, (0.1...0.25).contains(climb / Double(count)) { target = climb / Double(count) }
        let (tread, front) = colours(material)
        let isSnowy = material != .metal && (heights.max() ?? 0) > snowLine
        let treadUV = ObjectPalette.uv(isSnowy ? ObjectPalette.Index.snow : tread), frontUV = ObjectPalette.uv(front)
        func scene(_ p: SIMD2<Double>, _ n: SIMD2<Double>, _ side: Double, _ y: Double) -> SIMD3<Float> {
            let q = p + n * (side * width / 2)
            return SIMD3(Float(q.x), Float(y), Float(-q.y))
        }
        var total = 0
        var highest = 0.0
        for k in 0..<(knots.count - 1) {
            let length = simd_distance(knots[k], knots[k + 1]), rise = heights[k + 1] - heights[k]
            let most = max(Int(length / treadLength.lowerBound), 1), least = max(Int((length / treadLength.upperBound).rounded(.up)), 1)
            let count = min(max(Int((abs(rise) / target).rounded()), least), most)
            highest = max(highest, abs(rise) / Double(count))
            total += count
            for i in 0..<count {
                let s = Double(i) / Double(count), e = Double(i + 1) / Double(count)
                let a = knots[k] + (knots[k + 1] - knots[k]) * s, b = knots[k] + (knots[k + 1] - knots[k]) * e
                let na = normals[k] + (normals[k + 1] - normals[k]) * s, nb = normals[k] + (normals[k + 1] - normals[k]) * e
                let ha = heights[k] + rise * s, hb = heights[k] + rise * e
                let up = rise >= 0 ? e : s, tilt = tilts[k] + (tilts[k + 1] - tilts[k]) * up
                let top = max(ha, hb), foot = min(ha, hb) - 0.9 - abs(tilt)
                let inside = (scene(a, na, 0, top - 0.3) + scene(b, nb, 0, top - 0.3)) / 2
                mesh.addFlatQuad(scene(a, na, 1, top + tilt), scene(a, na, -1, top - tilt), scene(b, nb, -1, top - tilt), scene(b, nb, 1, top + tilt), uv: treadUV, awayFrom: inside)
                // The front of the step, on its lower end, and both ends of the flight down to the ground.
                let frontHeight = max(abs(hb - ha), 0.02)
                for (p, n, atEnd, isFront) in [(a, na, k == 0 && i == 0, rise >= 0), (b, nb, k == knots.count - 2 && i == count - 1, rise < 0)] where atEnd || isFront {
                    let bottom = atEnd ? foot : top - frontHeight - 0.02, lean = atEnd ? 0 : tilt
                    mesh.addFlatQuad(scene(p, n, 1, bottom + lean), scene(p, n, -1, bottom - lean), scene(p, n, -1, top - tilt), scene(p, n, 1, top + tilt), uv: frontUV, awayFrom: inside)
                }
                for side in [-1.0, 1.0] {
                    mesh.addFlatQuad(scene(a, na, side, foot), scene(b, nb, side, foot), scene(b, nb, side, top + side * tilt), scene(a, na, side, top + side * tilt), uv: frontUV, awayFrom: inside)
                }
            }
        }
        // (`normals` point to the left of the way.)
        for (wanted, side) in [(flight.railLeft, 1.0), (flight.railRight, -1.0)] where wanted {
            func rail(_ i: Int, _ up: Double) -> SIMD3<Float> { scene(knots[i], normals[i], side * (1 - 0.1 / width), heights[i] + side * tilts[i] + up) }
            for i in 0..<(knots.count - 1) {
                mesh.addBeam(from: rail(i, railHeight), to: rail(i + 1, railHeight), width: 0.05, height: 0.05, paletteIndex: ObjectPalette.Index.metal)
                let posts = max(Int((simd_distance(knots[i], knots[i + 1]) / 1.5).rounded(.up)), 1)
                for post in (i == 0 ? 0 : 1)...posts {
                    let share = Float(post) / Float(posts)
                    let base = rail(i, 0) + (rail(i + 1, 0) - rail(i, 0)) * share
                    mesh.addPost(base: base, height: Float(railHeight), halfWidth: 0.025, paletteIndex: ObjectPalette.Index.metal)
                }
            }
        }
        return (total, highest)
    }

    /// The corners of a line, its ends, and points between them at most `knotSpacing` apart.
    static func thinned(_ line: [SIMD2<Double>]) -> [SIMD2<Double>] {
        guard let first = line.first, let last = line.last else { return [] }
        var corners = [first]
        for i in line.indices.dropFirst().dropLast() {
            let before = line[i] - corners[corners.count - 1], after = line[i + 1] - line[i]
            let a = simd_length(before), b = simd_length(after)
            if a > 0.4, b > 1e-6, simd_dot(before / a, after / b) < 0.985 { corners.append(line[i]) }
        }
        corners.append(last)
        return BarrierMesh.resample(corners, step: knotSpacing)
    }

    private static func colours(_ material: OSMStairs.Material) -> (tread: Int, front: Int) {
        typealias Index = ObjectPalette.Index
        switch material {
        case .stone: return (Index.wallStone, Index.plinth)
        case .concrete: return (Index.wallConcrete, Index.rockDark)
        case .wood: return (Index.balconyWood, Index.shutterBrown)
        case .metal: return (Index.metal, Index.post)
        case .earth: return (Index.gravelRoad, Index.shutterBrown)
        }
    }
}
