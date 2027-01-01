// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The rows of vineyards and orchards near the route. The rows run along the longest side of the field: in a vineyard a row of vines every
/// 2.2 m (`VineMesh`), in an orchard a small tree every 6 m along rows 6 m apart. Only the parts within `reach` metres of the route
/// are built, rows stay off the ride's road, and the counts are capped.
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

    public static func build(fields: [OSMPolygon], heightAt: (_ east: Double, _ north: Double) -> Double?, avoiding route: LocalRoute,
                             season: LiveSeason = .summer, reach: Double = 150, maxPieces: Int = 2500, maxTrees: Int = 250) -> Result {
        var result = Result()
        var pieces = 0, trees = 0
        for field in fields {
            guard let crop = field.crop, pieces < maxPieces, trees < maxTrees else { continue }
            // Near enough to the route: a point of the outline (cut into pieces of 40 m) within `reach`.
            var near = false
            for p in BarrierMesh.resample(field.ring, step: 40) where route.distanceToRoute(east: p.x, north: p.y, limit: reach + 1) < reach {
                near = true
                break
            }
            guard near else { continue }
            let spacing = crop == .vineyard ? vineSpacing : orchardSpacing
            var built = false
            for row in rows(of: field, spacing: spacing) {
                guard pieces < maxPieces, trees < maxTrees else { break }
                let near = row.filter { route.distanceToRoute(east: $0.x, north: $0.y, limit: reach + 1) < reach }
                guard near.count >= 2 else { continue }
                for run in BarrierMesh.runs(row, heightAt: heightAt, route: route, clearance: 5, skipped: &result.skipped) {
                    built = true
                    switch crop {
                    case .vineyard:
                        pieces += run.points.count
                        VineMesh.add(run.points, run.heights, season: season, isNear: { route.distanceToRoute(east: $0.x, north: $0.y, limit: VineMesh.nearby + 1) < VineMesh.nearby }, into: &result.mesh)
                    case .orchard:
                        // A tree about every 6 m along the row (the points are 3 m apart or more).
                        var i = 0
                        while i < run.points.count, trees < maxTrees {
                            let p = run.points[i], h = run.heights[i]
                            let seed = UInt64(truncatingIfNeeded: Int(p.x * 10) &* 31 &+ Int(p.y * 10))
                            let base = SIMD3<Float>(Float(p.x), Float(h) - 0.05, Float(-p.y))
                            result.mesh.addPost(base: base, height: 1.5, halfWidth: 0.1, paletteIndex: ObjectPalette.Index.trunk)
                            result.mesh.addRock(center: base + SIMD3(0, 2.6, 0), scale: SIMD3(1.5, 1.3, 1.5), seed: seed,
                                                paletteA: ObjectPalette.Index.leaf, paletteB: ObjectPalette.Index.leafLight)
                            trees += 1
                            i += max(1, Int((orchardSpacing / 3).rounded()))
                        }
                    }
                }
            }
            if built { result.count += 1 }
        }
        return result
    }
}
