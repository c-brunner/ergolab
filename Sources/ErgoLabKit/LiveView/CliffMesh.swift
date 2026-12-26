// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Cliff edges and single rocks from the map. A cliff is a rock face under the edge line: pieces of 4 m, each a slanted quad from the edge down
/// 3.5 to 6.5 m (the depth comes from the position, so it is always the same) and 1.2 m out to the drop side (the right of the way's direction),
/// in two alternating rock colours. A rock is a boulder of 0.5 to 1.4 m.
public enum CliffMesh {
    public struct Result: Sendable {
        public var mesh = MeshData()
        /// Cliffs and rocks left out because the terrain height there is not loaded yet.
        public var skipped = 0
        public var count = 0
    }

    public static let step: Double = 4
    public static let lean: Double = 1.2

    /// A repeatable number from 0 to 1 for a place.
    static func hash(_ p: SIMD2<Double>) -> Double {
        let v = sin(p.x * 12.9898 + p.y * 78.233) * 43758.5453
        return v - v.rounded(.down)
    }

    /// How deep the face reaches below the edge at a place.
    public static func depth(at p: SIMD2<Double>) -> Double { 3.5 + 3.0 * hash(p) }

    public static func build(cliffs: [OSMCliff], boulders: [OSMBoulder], heightAt: (_ east: Double, _ north: Double) -> Double?,
                             avoiding route: LocalRoute? = nil, roadClearance: Double = 5, limit: Int = 300) -> Result {
        var result = Result()
        var pieces = 0
        let uvA = ObjectPalette.uv(ObjectPalette.Index.rock), uvB = ObjectPalette.uv(ObjectPalette.Index.rockDark)
        for cliff in cliffs {
            guard pieces < limit, cliff.points.count >= 2 else { continue }
            let found = BarrierMesh.runs(BarrierMesh.resample(cliff.points, step: step), heightAt: heightAt, route: route, clearance: roadClearance,
                                         skipped: &result.skipped)
            for run in found {
                let n = BarrierMesh.normals(run.points)
                pieces += run.points.count
                func top(_ i: Int) -> SIMD3<Float> { SIMD3(Float(run.points[i].x), Float(run.heights[i] + 0.3), Float(-run.points[i].y)) }
                func bottom(_ i: Int) -> SIMD3<Float> {
                    let p = run.points[i] - n[i] * lean
                    return SIMD3(Float(p.x), Float(run.heights[i] - depth(at: run.points[i])), Float(-p.y))
                }
                for i in 0..<(run.points.count - 1) {
                    let uphill = SIMD3<Float>(Float(n[i].x), 0, Float(-n[i].y)) * 3
                    let a = top(i), b = top(i + 1), c = bottom(i + 1), d = bottom(i)
                    result.mesh.addFlatQuad(a, b, c, d, uv: i % 2 == 0 ? uvA : uvB, awayFrom: (a + c) / 2 + uphill)
                }
            }
            if !found.isEmpty { result.count += 1 }
        }
        for boulder in boulders.prefix(limit) {
            let p = boulder.position
            if let route, !route.isEmpty, route.distanceToRoute(east: p.x, north: p.y, limit: 4) < 3 { continue }
            guard let h = heightAt(p.x, p.y) else { result.skipped += 1; continue }
            let size = Float(0.5 + 0.9 * hash(p))
            let seed = UInt64(truncatingIfNeeded: Int(p.x * 10) &* 31 &+ Int(p.y * 10))
            result.mesh.addRock(center: SIMD3(Float(p.x), Float(h) + size * 0.3, Float(-p.y)), scale: SIMD3(size, size * 0.7, size), seed: seed,
                                paletteA: ObjectPalette.Index.rock, paletteB: ObjectPalette.Index.rockDark)
            result.count += 1
        }
        return result
    }
}
