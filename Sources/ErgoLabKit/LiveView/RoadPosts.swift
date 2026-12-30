// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// What stands in rows beside the ride's road: where the marker posts of `SceneryChunk` are (for the shine of their reflectors), and the tall
/// poles that show the edge of the road when snow lies.
public enum RoadPosts {
    public struct Post: Sendable, Equatable {
        /// Metres along the ride, and the side: -1 left, 1 right.
        public var along: Double, side: Double
        /// Where it comes out of the ground.
        public var foot: SIMD3<Float>
    }

    // MARK: Marker posts

    /// Metres between two of them, and how far from the edge of the road they stand (as `SceneryChunk` has it).
    static let spacing = 24.0, beside = 0.7
    /// The middle of the reflector over the foot.
    public static let reflector: Float = 0.875

    /// Beside a drop runs a guard rail, on a bridge its parapet: nothing else stands there.
    static func hasRail(at d: Double, side: Double, route: LocalRoute, surfaces: RouteSurfaces, levels: RoadLevels, heightAt: (_ east: Double, _ north: Double) -> Double?) -> Bool? {
        let p = route.point(at: d), t = route.tangent(at: d), out = p + SIMD2(t.y, -t.x) * side * (surfaces.width(at: d) / 2 + 4)
        guard let ground = heightAt(p.x, p.y) else { return nil }
        switch levels.resolve(at: d, ground: ground).mode {
        case .bridge: return true
        case .tunnel: return false
        case .ground: return ground - (heightAt(out.x, out.y) ?? ground) > 3.5
        }
    }

    /// The marker posts between two distances that stand in the open (over a tunnel some stand on the hill: no lamp gets there).
    /// `heightAt`: the ground without what is dug for the road.
    public static func markers(route: LocalRoute, from start: Double, to end: Double, surfaces: RouteSurfaces, levels: RoadLevels, heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Post] {
        var found: [Post] = []
        var n = Int((max(start, 0) / spacing).rounded(.up))
        while Double(n) * spacing < min(end, route.totalMeters) {
            let d = Double(n) * spacing
            n += 1
            guard !surfaces.isPath(at: d), levels.resolve(at: d, ground: 0).mode == .ground else { continue }
            for side in [-1.0, 1] where hasRail(at: d, side: side, route: route, surfaces: surfaces, levels: levels, heightAt: heightAt) == false {
                let p = place(at: d, side: side * (surfaces.width(at: d) / 2 + beside), route: route)
                guard let h = heightAt(p.x, p.y) else { continue }
                found.append(Post(along: d, side: side, foot: SIMD3(Float(p.x), Float(h - 0.05 - surfaces.trench(route: route, east: p.x, north: p.y)), Float(-p.y))))
            }
        }
        return found
    }

    private static func place(at d: Double, side: Double, route: LocalRoute) -> SIMD2<Double> { let t = route.tangent(at: d); return route.point(at: d) + SIMD2(t.y, -t.x) * side }

    // MARK: Shine of the reflectors

    /// How far the light of the bike and of a car wakes a reflector (m), and how much a car does (it throws most of the light back to itself).
    public static let bikeReach: Float = 115, carReach: Float = 60
    /// By how far the reflector is from the rider.
    public static func carShare(away: Float) -> Float { 0.5 * smoothstep(250, 170, away) }
    /// The most that shine at once.
    public static let shines = 14

    /// 0 ... 1: how much of the light of a lamp comes back. Most from some distance in the middle of the beam; nothing beside or behind the lamp.
    public static func shine(at place: SIMD3<Float>, lamp: SIMD3<Float>, forward: SIMD3<Float>, reach: Float) -> Float {
        let to = place - lamp, away = simd_length(to)
        guard away > 0.5, away < reach else { return 0 }
        let angle = acos(min(max(simd_dot(to / away, simd_normalize(forward)), -1), 1)) * 180 / .pi
        return smoothstep(34, 9, angle) * smoothstep(reach, reach * 0.6, away) * smoothstep(5, 17, away)
    }
    /// The width of the shine (m): from far away it stays a point that can be seen.
    public static func size(away: Float) -> Float { 0.42 + 0.011 * min(away, bikeReach) }

    public static let glowSize = 64
    /// The shine of a reflector: a disc as large as the reflector, with a soft light around it (RGBA).
    public static func glow() -> [UInt8] {
        (0..<glowSize * glowSize).flatMap { k -> [UInt8] in
            let x = (Float(k % glowSize) + 0.5) / Float(glowSize) * 2 - 1, y = (Float(k / glowSize) + 0.5) / Float(glowSize) * 2 - 1, r = (x * x + y * y).squareRoot()
            return [255, 255, 255, UInt8(min(0.92 * smoothstep(0.32, 0.2, r) + 0.5 * exp(-r * r / 0.13) * max(1 - r, 0), 1) * 255)]
        }
    }
    /// The colour table (`ObjectPalette.shadedRGBA`) with reflectors that are dark by themselves: what shines comes from the lamps that meet them.
    public static func darken(table: [UInt8]) -> [UInt8] {
        var table = table
        for row in 0..<ObjectPalette.shadeRows {
            let from = (row * ObjectPalette.count + ObjectPalette.Index.postRed) * 4, to = (row * ObjectPalette.count + ObjectPalette.Index.reflector) * 4
            for k in 0..<4 { table[to + k] = table[from + k] }
        }
        return table
    }

    // MARK: Snow poles

    static let poleSpacing = 48.0, poleBeside = 1.15
    public static let poleHeight: Float = 2.3
    static let poleBands = 6

    /// Set up for the winter where snow lies or comes often: from 300 m under the snow line on.
    public static func hasPoles(season: LiveSeason, altitude: Double, snowLine: Double) -> Bool { season == .winter && altitude > snowLine - 300 }

    /// What must be known about the land beside the road.
    public struct Land {
        public var landClass: (_ place: SIMD2<Double>) -> LandClass, houses: [[SIMD2<Double>]], streets: [OSMStreet], barriers: [[SIMD2<Double>]]
        /// The ground without what is dug for the road; `nil`: not loaded yet.
        public var heightAt: (_ east: Double, _ north: Double) -> Double?
        public init(landClass: @escaping (_ place: SIMD2<Double>) -> LandClass, houses: [[SIMD2<Double>]] = [], streets: [OSMStreet] = [], barriers: [[SIMD2<Double>]] = [], heightAt: @escaping (_ east: Double, _ north: Double) -> Double?) {
            self.landClass = landClass; self.houses = houses; self.streets = streets; self.barriers = barriers; self.heightAt = heightAt
        }
    }

    /// The nearest point of a line and the direction of the line there.
    static func nearest(on line: [SIMD2<Double>], to p: SIMD2<Double>) -> (point: SIMD2<Double>, direction: SIMD2<Double>, distance: Double)? {
        var best: (point: SIMD2<Double>, direction: SIMD2<Double>, distance: Double)?
        for (a, b) in zip(line, line.dropFirst()) {
            let d = b - a, length = simd_length_squared(d)
            guard length > 1e-6 else { continue }
            let q = a + d * min(max(simd_dot(p - a, d) / length, 0), 1), away = simd_distance(p, q)
            if away < best?.distance ?? .infinity { best = (q, d / length.squareRoot(), away) }
        }
        return best
    }

    /// The poles between two distances: every 48 m on both sides, in the middle between two marker posts. Not in villages, on bridges, in tunnels, on paths,
    /// where a guard rail or a wall runs, and not in the mouth of a side road.
    public static func poles(route: LocalRoute, from start: Double, to end: Double, season: LiveSeason, snowLine: Double, surfaces: RouteSurfaces, levels: RoadLevels, on land: Land) -> [Post] {
        guard season == .winter else { return [] }
        var found: [Post] = []
        var n = Int(((max(start, 0) - spacing / 2) / poleSpacing).rounded(.up))
        while Double(n) * poleSpacing + spacing / 2 < min(end, route.totalMeters - 15) {
            let d = Double(n) * poleSpacing + spacing / 2
            n += 1
            // (Nor right before the portal of a tunnel or the end of a bridge.)
            guard d > 15, !surfaces.isPath(at: d), [-9.0, 0, 9].allSatisfy({ levels.resolve(at: d + $0, ground: 0).mode == .ground }) else { continue }
            let t = route.tangent(at: d), half = surfaces.width(at: d) / 2
            for side in [-1.0, 1] {
                let p = place(at: d, side: side * (half + poleBeside), route: route), kind = land.landClass(p)
                guard kind != .urban, kind != .water, route.distanceToRoute(east: p.x, north: p.y) > half + poleBeside - 0.25, !land.houses.contains(where: { WaterBirds.isNear($0, p, 14) }),
                      !land.barriers.contains(where: { nearest(on: $0, to: p).map { $0.distance < 1.2 } ?? false }) else { continue }
                // (The map has the ride's own road too: it runs along the ride and lies on it.)
                guard !land.streets.contains(where: { street in
                    guard let near = nearest(on: street.points, to: p), near.distance < street.kind.width / 2 + 1.3 else { return false }
                    return abs(simd_dot(near.direction, t)) < 0.8 || route.distanceToRoute(east: near.point.x, north: near.point.y) > 6
                }) else { continue }
                guard let h = land.heightAt(p.x, p.y), hasPoles(season: season, altitude: h, snowLine: snowLine),
                      hasRail(at: d, side: side, route: route, surfaces: surfaces, levels: levels, heightAt: land.heightAt) == false else { continue }
                found.append(Post(along: d, side: side, foot: SIMD3(Float(p.x), Float(h - surfaces.trench(route: route, east: p.x, north: p.y)), Float(-p.y))))
            }
        }
        return found
    }

    /// Thin square poles with bands of orange-red and white; the ends of the bands lie inside.
    public static func mesh(poles: [Post]) -> MeshData {
        var mesh = MeshData()
        let half: Float = 0.032, colours = [ObjectPalette.Index.jersey, ObjectPalette.Index.postWhite], corners = [SIMD2<Float>(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1)]
        for pole in poles {
            func at(_ k: Int, _ y: Float) -> SIMD3<Float> { pole.foot + SIMD3(corners[k % 4].x * half, y, corners[k % 4].y * half) }
            for band in 0..<poleBands {
                let low = band == 0 ? Float(-0.25) : Float(band) / Float(poleBands) * poleHeight, high = Float(band + 1) / Float(poleBands) * poleHeight
                // (The top one is red.)
                let uv = ObjectPalette.uv(colours[(poleBands - 1 - band) % 2]), middle = pole.foot + SIMD3(0, (low + high) / 2, 0)
                for k in 0..<4 { mesh.addFlatQuad(at(k, low), at(k + 1, low), at(k + 1, high), at(k, high), uv: uv, awayFrom: middle) }
            }
            mesh.addFlatQuad(at(0, poleHeight), at(1, poleHeight), at(2, poleHeight), at(3, poleHeight), uv: ObjectPalette.uv(colours[0]), awayFrom: pole.foot)
        }
        return mesh
    }
}
