// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A bridge from the map: a road or path way tagged `bridge` (not a tunnel).
public struct OSMBridge: Sendable, Equatable {
    public var kind: StreetKind
    public var points: [SIMD2<Double>]
    public init(kind: StreetKind, points: [SIMD2<Double>]) {
        self.kind = kind
        self.points = points
    }
}

/// Bridges: the stretches of the ride's route that run over a mapped bridge (the road is levelled there and gets a slab and piers), and
/// the decks of the other bridges near the route.
public enum BridgeMesh {
    /// The thickness of the slab under the deck, and the pier size.
    static let slab: Float = 0.9
    static let pierSpacing = 24.0

    /// Whether a point with a direction of travel lies on a way: within `maxDistance` of it and running about the same way (the cosine of
    /// the angle at least 0.8), so a road that crosses under or over the bridge does not count.
    static func follows(_ p: SIMD2<Double>, direction t: SIMD2<Double>, points: [SIMD2<Double>], maxDistance: Double = 7) -> Bool {
        guard points.count >= 2 else { return false }
        var best = Double.infinity
        var along = SIMD2<Double>(0, 0)
        for i in 0..<(points.count - 1) {
            let a = points[i], ab = points[i + 1] - a
            let length2 = simd_dot(ab, ab)
            guard length2 > 1e-9 else { continue }
            let u = min(max(simd_dot(p - a, ab) / length2, 0), 1)
            let distance = simd_distance(p, a + ab * u)
            if distance < best { best = distance; along = ab / length2.squareRoot() }
        }
        let length = simd_length(t)
        guard best <= maxDistance, length > 1e-9 else { return false }
        return abs(simd_dot(along, t / length)) >= 0.8
    }

    /// The stretches (distances along the route) where the route runs on a bridge, found within `from ... to` (a bridge that is cut by the
    /// ends of that range is left out, because its levelling would then differ between two neighbouring road chunks). Each stretch is
    /// widened by 3 m at both ends and is at least 6 m long.
    public static func routeIntervals(route: LocalRoute, bridges: [OSMBridge], from: Double, to: Double) -> [ClosedRange<Double>] {
        guard !route.isEmpty, !bridges.isEmpty else { return [] }
        let lower = max(from, 0), upper = min(to, route.totalMeters)
        guard upper > lower else { return [] }
        let boxes = bridges.map { bridge -> (low: SIMD2<Double>, high: SIMD2<Double>) in
            var low = bridge.points.first ?? .zero, high = low
            for point in bridge.points { low = simd_min(low, point); high = simd_max(high, point) }
            return (low - SIMD2(8, 8), high + SIMD2(8, 8))
        }
        var marks: [Double] = []
        // (On a fixed grid, so that the road, the ground and the rider find the same ends whatever range they ask for.)
        var d = (lower / 3).rounded(.up) * 3
        while d <= upper {
            let p = route.point(at: d), t = route.tangent(at: d)
            for (index, bridge) in bridges.enumerated() {
                let box = boxes[index]
                guard p.x >= box.low.x, p.x <= box.high.x, p.y >= box.low.y, p.y <= box.high.y else { continue }
                if follows(p, direction: t, points: bridge.points) { marks.append(d); break }
            }
            d += 3
        }
        var groups: [(Double, Double)] = []
        var current: (Double, Double)?
        for mark in marks {
            if let c = current, mark - c.1 <= 9 { current = (c.0, mark) } else { if let c = current { groups.append(c) }; current = (mark, mark) }
        }
        if let c = current { groups.append(c) }
        var result: [ClosedRange<Double>] = []
        for (first, last) in groups {
            if from > 0, first <= lower + 3 { continue }
            if to < route.totalMeters, last >= upper - 3 { continue }
            let range = max(first - 3, 0)...min(last + 3, route.totalMeters)
            if range.upperBound - range.lowerBound >= 6 { result.append(range) }
        }
        return result
    }

    /// Whether the route runs along this bridge anywhere (its deck is then built with the road, not here).
    static func routeRunsAlong(_ bridge: OSMBridge, route: LocalRoute) -> Bool {
        var d = 0.0
        while d <= route.totalMeters {
            let p = route.point(at: d)
            if follows(p, direction: route.tangent(at: d), points: bridge.points) { return true }
            d += 25
        }
        return false
    }

    /// The deck of a bridge that is not the ride's road: a flat or evenly sloping surface between the ground heights at its two ends (5 m
    /// pieces), a concrete slab under it, parapets along both sides and piers every 24 m where the ground lies more than 2 m below.
    /// `false` when terrain heights are missing.
    @discardableResult
    public static func addDeck(_ bridge: OSMBridge, width: Double, palette: Int, lift: Double, heightAt: (Double, Double) -> Double?,
                               into mesh: inout MeshData) -> Bool {
        var none = MeshData()
        return addDeck(bridge, width: width, palette: palette, lift: lift, look: nil, snowLine: .infinity, heightAt: heightAt, into: &mesh, surface: &none)
    }

    /// With a `look` the surface of the deck goes into `surface`, with its place in `StreetTexture`.
    static func addDeck(_ bridge: OSMBridge, width: Double, palette: Int, lift: Double, look: StreetLook?, snowLine: Double, raise: Double = 0, over route: LocalRoute? = nil,
                        heightAt: (Double, Double) -> Double?, into mesh: inout MeshData, surface: inout MeshData) -> Bool {
        guard let first = bridge.points.first, let last = bridge.points.last, bridge.points.count >= 2,
              let startGround = heightAt(first.x, first.y), let endGround = heightAt(last.x, last.y) else { return false }
        // Resample every 5 m.
        var points: [SIMD2<Double>] = [first]
        var carried = 0.0
        for i in 0..<(bridge.points.count - 1) {
            let a = bridge.points[i], b = bridge.points[i + 1]
            let length = simd_distance(a, b)
            guard length > 1e-6 else { continue }
            var at = 5 - carried
            while at <= length {
                points.append(a + (b - a) * (at / length))
                at += 5
            }
            carried = length - (at - 5)
        }
        if let end = points.last, simd_distance(end, last) > 0.5 { points.append(last) }
        guard points.count >= 2 else { return false }
        var cumulative = [0.0]
        for i in 1..<points.count { cumulative.append(cumulative[i - 1] + simd_distance(points[i - 1], points[i])) }
        let total = cumulative[cumulative.count - 1]
        guard total >= 6, total <= 800 else { return true }
        func level(_ i: Int) -> Double { startGround + (endGround - startGround) * cumulative[i] / total + lift + raise }
        func tangent(_ i: Int) -> SIMD2<Double> {
            let a = points[max(i - 1, 0)], b = points[min(i + 1, points.count - 1)]
            let d = b - a
            let length = simd_length(d)
            return length > 1e-9 ? d / length : SIMD2(1, 0)
        }
        let uv = ObjectPalette.uv(palette)
        let up = SIMD3<Float>(0, 1, 0)
        let half = width / 2
        func scene(_ p: SIMD2<Double>, _ y: Double) -> SIMD3<Float> { SIMD3(Float(p.x), Float(y), Float(-p.y)) }
        func edge(_ i: Int, _ side: Double, _ offset: Double) -> SIMD2<Double> {
            let t = tangent(i)
            return points[i] + SIMD2(t.y, -t.x) * (side * (half + offset))
        }
        for i in 0..<(points.count - 1) {
            let yA = level(i), yB = level(i + 1)
            // Surface.
            let sa = scene(edge(i, -1, 0), yA), sb = scene(edge(i, 1, 0), yA), sc = scene(edge(i + 1, 1, 0), yB), sd = scene(edge(i + 1, -1, 0), yB)
            if let look {
                surface.addStreetQuad(sa, sb, sc, sd, look: yA > snowLine ? look.snowy : look, from: cumulative[i], to: cumulative[i + 1])
            } else {
                mesh.addFlatQuad(sa, sb, sc, sd, uv: uv, awayFrom: (sa + sc) / 2 - up)
            }
            // Slab under it.
            let from = scene(points[i], yA - 0.05 - Double(slab) / 2), to = scene(points[i + 1], yB - 0.05 - Double(slab) / 2)
            mesh.addBeam(from: from, to: to, width: Float(width) + 0.5, height: slab, paletteIndex: ObjectPalette.Index.wallConcrete)
            // Parapets (not on a footpath, which is too narrow for a second wall: the railing is one side wide enough).
            for side in [-1.0, 1.0] {
                let pa = scene(edge(i, side, 0.1), yA + 0.42), pb = scene(edge(i + 1, side, 0.1), yB + 0.42)
                mesh.addBeam(from: pa, to: pb, width: 0.2, height: 0.84, paletteIndex: ObjectPalette.Index.trimLight)
            }
        }
        // Piers where the ground is far below.
        var distance = pierSpacing / 2
        while distance < total - 6 {
            defer { distance += pierSpacing }
            guard let index = cumulative.firstIndex(where: { $0 >= distance }), let ground = heightAt(points[index].x, points[index].y) else { continue }
            let bottom = level(index) - 0.05 - Double(slab)
            guard bottom - ground > 2 else { continue }
            // (Not on the ride's road.)
            if let route, route.distanceToRoute(east: points[index].x, north: points[index].y, limit: 6) < 6 { continue }
            let t = tangent(index)
            let forward = SIMD3<Float>(Float(t.x), 0, Float(-t.y))
            let right = SIMD3<Float>(forward.z * -1, 0, forward.x)
            mesh.addOrientedBox(base: scene(points[index], ground - 0.3), right: right, forward: forward, halfRight: Float(half) * 0.8, halfForward: 0.55,
                                height: Float(bottom - ground + 0.3), paletteIndex: ObjectPalette.Index.wallConcrete)
        }
        // A raised deck stands on a wall at each end.
        if raise > 0 {
            for index in [0, points.count - 1] {
                guard let ground = heightAt(points[index].x, points[index].y) else { continue }
                let t = tangent(index), forward = SIMD3<Float>(Float(t.x), 0, Float(-t.y))
                mesh.addOrientedBox(base: scene(points[index], ground - 0.5), right: SIMD3(-forward.z, 0, forward.x), forward: forward, halfRight: Float(half) + 0.25,
                                    halfForward: 0.4, height: Float(level(index) - 0.05 - ground + 0.5), paletteIndex: ObjectPalette.Index.wallConcrete)
            }
        }
        return true
    }
}
