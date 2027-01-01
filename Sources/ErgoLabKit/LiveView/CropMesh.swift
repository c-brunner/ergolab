// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The rows of vineyards and orchards near the route. The rows run along the longest side of the field: in a vineyard a row of vines every
/// 2.2 m (`VineMesh`), in an orchard a small tree every 6 m along rows 6 m apart. Only the parts within `reach` metres of the route
/// are built, the nearest first, rows stay off the ride's road, and the counts are capped.
public enum CropMesh {
    public struct Result: Sendable {
        /// In colours of the palette; `GreeneryTexture` gives it leaves.
        public var mesh = MeshData()
        /// Fields left out (or in part) because the terrain heights there are not loaded yet.
        public var skipped = 0
        public var count = 0
    }

    public static let vineSpacing: Double = 2.2
    public static let orchardSpacing: Double = 6

    /// Rows (lists of points 3 m apart or more) that run along the longest side of the field and lie inside it.
    static func rows(of polygon: OSMPolygon, spacing: Double) -> [[SIMD2<Double>]] {
        let ring = polygon.ring
        guard ring.count >= 4 else { return [] }
        var longest = 0.0
        var along = SIMD2<Double>(1, 0)
        for i in 0..<(ring.count - 1) {
            let d = ring[i + 1] - ring[i]
            let length = hypot(d.x, d.y)
            if length > longest { longest = length; along = d / length }
        }
        guard longest > 1 else { return [] }
        let across = SIMD2<Double>(-along.y, along.x)
        var sLow = Double.infinity, sHigh = -Double.infinity, tLow = Double.infinity, tHigh = -Double.infinity
        for p in ring {
            let s = simd_dot(p, along), t = simd_dot(p, across)
            sLow = min(sLow, s); sHigh = max(sHigh, s); tLow = min(tLow, t); tHigh = max(tHigh, t)
        }
        let rowStep = max(spacing, (tHigh - tLow) / 300)
        let pointStep = max(3, (sHigh - sLow) / 300)
        var out: [[SIMD2<Double>]] = []
        var t = tLow + rowStep / 2
        while t < tHigh {
            var run: [SIMD2<Double>] = []
            var s = sLow
            while s <= sHigh {
                let p = along * s + across * t
                if polygon.contains(p) {
                    run.append(p)
                } else {
                    if run.count >= 2 { out.append(run) }
                    run = []
                }
                s += pointStep
            }
            if run.count >= 2 { out.append(run) }
            t += rowStep
        }
        return out
    }

    /// Rows nearest to the route come first, so where a cap is reached it is the far ones that are missing. Vines and trees have a cap each.
    public static func build(fields: [OSMPolygon], heightAt: (_ east: Double, _ north: Double) -> Double?, avoiding route: LocalRoute,
                             season: LiveSeason = .summer, reach: Double = 150, maxPieces: Int = 6000, maxTrees: Int = 900) -> Result {
        var result = Result()
        var found: [(distance: Double, field: Int, crop: CropKind, points: [SIMD2<Double>])] = []
        for (number, field) in fields.enumerated() {
            guard let crop = field.crop else { continue }
            // Near enough to the route: a point of the outline (cut into pieces of 40 m) within `reach`.
            guard BarrierMesh.resample(field.ring, step: 40).contains(where: { route.distanceToRoute(east: $0.x, north: $0.y, limit: reach + 1) < reach }) else { continue }
            for row in rows(of: field, spacing: crop == .vineyard ? vineSpacing : orchardSpacing) {
                // Only the stretches within `reach`.
                var stretch: [SIMD2<Double>] = [], nearest = reach
                func close() {
                    if stretch.count >= 2 { found.append((nearest, number, crop, stretch)) }
                    (stretch, nearest) = ([], reach)
                }
                for p in row {
                    let distance = route.distanceToRoute(east: p.x, north: p.y, limit: reach + 1)
                    if distance < reach { stretch.append(p); nearest = min(nearest, distance) } else { close() }
                }
                close()
            }
        }
        let order = found.indices.sorted { (found[$0].distance, $0) < (found[$1].distance, $1) }
        var pieces = 0, trees = 0, built = Set<Int>()
        for row in order.map({ found[$0] }) {
            guard row.crop == .vineyard ? pieces < maxPieces : trees < maxTrees else { continue }
            for run in BarrierMesh.runs(row.points, heightAt: heightAt, route: route, clearance: 5, skipped: &result.skipped) {
                built.insert(row.field)
                switch row.crop {
                case .vineyard:
                    pieces += run.points.count
                    VineMesh.add(run.points, run.heights, season: season, isNear: { route.distanceToRoute(east: $0.x, north: $0.y, limit: VineMesh.nearby + 1) < VineMesh.nearby }, into: &result.mesh)
                case .orchard:
                    // A tree about every 6 m along the row (the points are 3 m apart or more).
                    for i in stride(from: 0, to: run.points.count, by: max(1, Int((orchardSpacing / 3).rounded()))) where trees < maxTrees {
                        addTree(at: run.points[i], height: run.heights[i], season: season, into: &result.mesh)
                        trees += 1
                    }
                }
            }
        }
        result.count = built.count
        return result
    }

    /// A small fruit tree: a stem with a round crown, in winter with bare branches.
    static func addTree(at p: SIMD2<Double>, height: Double, season: LiveSeason, into mesh: inout MeshData) {
        let seed = UInt64(truncatingIfNeeded: Int(p.x * 10) &* 31 &+ Int(p.y * 10)), base = SIMD3<Float>(Float(p.x), Float(height) - 0.05, Float(-p.y))
        mesh.addPost(base: base, height: 1.5, halfWidth: 0.1, paletteIndex: ObjectPalette.Index.trunk)
        guard season == .winter else {
            mesh.addRock(center: base + SIMD3(0, 2.6, 0), scale: SIMD3(1.5, 1.3, 1.5), seed: seed, paletteA: ObjectPalette.Index.leaf, paletteB: ObjectPalette.Index.leafLight)
            return
        }
        /// A branch with three sides that ends in a point.
        func branch(_ from: SIMD3<Float>, _ to: SIMD3<Float>, _ half: Float) {
            let way = simd_normalize(to - from), side = simd_normalize(simd_cross(way, abs(way.y) > 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0))) * half, up = simd_cross(way, side)
            let corners = [side, up * 0.87 - side * 0.5, -up * 0.87 - side * 0.5]
            for n in 0..<3 { mesh.addFlatTriangle(from + corners[n], from + corners[(n + 1) % 3], to, uv: ObjectPalette.uv(ObjectPalette.Index.trunk), awayFrom: (from + to) / 2) }
        }
        var random = DeterministicRandom(seed: seed)
        func roll(_ low: Float, _ high: Float) -> Float { low + (high - low) * Float(random.unit()) }
        let turn = roll(0, 6.28), fork = base + SIMD3(0, 1.4, 0)
        for n in 0..<6 {
            let angle = turn + Float(n) * 1.047 + roll(-0.3, 0.3), out = roll(0.8, 1.35), tip = fork + SIMD3(cos(angle) * out, roll(1.2, 2.2), sin(angle) * out)
            branch(fork, tip, 0.06)
            for share in [Float(0.4), 0.65] {
                let bend = angle + roll(0.5, 1.1) * (share < 0.5 ? 1 : -1), long = roll(0.4, 0.75)
                branch(fork + (tip - fork) * share, fork + (tip - fork) * share + SIMD3(cos(bend) * long, roll(0.3, 0.7), sin(bend) * long), 0.03)
            }
        }
    }
}
