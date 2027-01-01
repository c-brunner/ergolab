// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Fences, hedges and walls from the map: a fence is posts with two rails (or a closed panel when it is mapped higher than 1.6 m), a hedge a
/// green prism 0.9 m wide, a wall a stone prism 0.4 m wide with a light top. They follow the terrain at points 3 m apart. Pieces that would
/// stand on the ride's road are left out.
public enum BarrierMesh {
    public struct Result: Sendable {
        public var mesh = MeshData()
        /// The hedges, in colours of the palette; `GreeneryTexture` gives them leaves.
        public var hedges = MeshData()
        /// Barriers (or parts) left out because the terrain heights there are not loaded yet.
        public var skipped = 0
        public var count = 0
    }

    public static let spacing: Double = 3
    public static let fenceHeight: Float = 1.1
    public static let hedgeHalfWidth: Float = 0.45
    public static let wallHalfWidth: Float = 0.2

    /// The line cut into pieces of at most `step` metres (the corners stay).
    static func resample(_ points: [SIMD2<Double>], step: Double) -> [SIMD2<Double>] {
        guard let first = points.first else { return [] }
        var out = [first]
        for i in 1..<max(points.count, 1) {
            let a = points[i - 1], b = points[i]
            let length = hypot(b.x - a.x, b.y - a.y)
            guard length > 0.05 else { continue }
            let pieces = max(1, Int((length / step).rounded(.up)))
            for k in 1...pieces { out.append(a + (b - a) * (Double(k) / Double(pieces))) }
        }
        return out
    }

    /// Runs of points that have a terrain height and do not lie on the ride's road.
    static func runs(_ points: [SIMD2<Double>], heightAt: (Double, Double) -> Double?, route: LocalRoute?, clearance: Double,
                     skipped: inout Int) -> [(points: [SIMD2<Double>], heights: [Double])] {
        var out: [(points: [SIMD2<Double>], heights: [Double])] = []
        var current: (points: [SIMD2<Double>], heights: [Double]) = ([], [])
        var missing = false
        func close() {
            if current.points.count >= 2 { out.append(current) }
            current = ([], [])
        }
        for point in points {
            if let route, !route.isEmpty, route.distanceToRoute(east: point.x, north: point.y, limit: clearance + 1) < clearance { close(); continue }
            guard let h = heightAt(point.x, point.y) else { missing = true; close(); continue }
            current.points.append(point)
            current.heights.append(h)
        }
        close()
        if missing { skipped += 1 }
        return out
    }

    /// Unit normals (to the left of the direction of the line) at the points, the corners averaged.
    static func normals(_ points: [SIMD2<Double>]) -> [SIMD2<Double>] {
        func segment(_ i: Int) -> SIMD2<Double> {
            let d = points[i + 1] - points[i]
            let length = hypot(d.x, d.y)
            return length > 1e-9 ? SIMD2(-d.y, d.x) / length : SIMD2(0, 1)
        }
        var out: [SIMD2<Double>] = []
        for i in 0..<points.count {
            var n = SIMD2<Double>(0, 0)
            if i > 0 { n += segment(i - 1) }
            if i + 1 < points.count { n += segment(i) }
            let length = hypot(n.x, n.y)
            out.append(length > 1e-9 ? n / length : SIMD2(0, 1))
        }
        return out
    }

    public static func build(barriers: [OSMBarrier], heightAt: (_ east: Double, _ north: Double) -> Double?, avoiding route: LocalRoute? = nil,
                             roadClearance: Double = 3.6, limit: Int = 3000) -> Result {
        var result = Result()
        var pieces = 0
        for barrier in barriers {
            guard pieces < limit, barrier.points.count >= 2 else { continue }
            let found = runs(resample(barrier.points, step: spacing), heightAt: heightAt, route: route, clearance: roadClearance, skipped: &result.skipped)
            for run in found {
                pieces += run.points.count
                if barrier.kind == .hedge { add(run.points, run.heights, barrier, into: &result.hedges) } else { add(run.points, run.heights, barrier, into: &result.mesh) }
            }
            if !found.isEmpty { result.count += 1 }
        }
        return result
    }

    static func add(_ points: [SIMD2<Double>], _ heights: [Double], _ barrier: OSMBarrier, into mesh: inout MeshData) {
        let n = normals(points)
        let up = SIMD3<Float>(0, 1, 0)
        func scene(_ i: Int, offset: Double, lift: Double) -> SIMD3<Float> {
            let p = points[i] + n[i] * offset
            return SIMD3(Float(p.x), Float(heights[i] + lift), Float(-p.y))
        }
        switch barrier.kind {
        case .fence:
            let tall = (barrier.height ?? 0) >= 1.6
            let height = tall ? Float(min(barrier.height ?? 1.8, 3)) : fenceHeight
            let wood = ObjectPalette.Index.wallWood
            let uv = ObjectPalette.uv(wood)
            for i in 0..<points.count {
                let d = i + 1 < points.count ? points[i + 1] - points[i] : points[i] - points[i - 1]
                let length = max(hypot(d.x, d.y), 1e-9)
                let along = SIMD3<Float>(Float(d.x / length), 0, Float(-d.y / length))
                let across = SIMD3<Float>(Float(n[i].x), 0, Float(-n[i].y))
                mesh.addOrientedBox(base: scene(i, offset: 0, lift: -0.05), right: across, forward: along, halfRight: 0.04, halfForward: 0.04,
                                    height: height + 0.05, paletteIndex: wood)
            }
            /// A flat strip between two heights above the ground, visible from both sides.
            func strip(_ i: Int, _ v0: Double, _ v1: Double) {
                let a0 = scene(i, offset: 0, lift: v0), b0 = scene(i + 1, offset: 0, lift: v0)
                let b1 = scene(i + 1, offset: 0, lift: v1), a1 = scene(i, offset: 0, lift: v1)
                let side = SIMD3<Float>(Float(n[i].x), 0, Float(-n[i].y))
                let middle = (a0 + b1) / 2
                mesh.addFlatQuad(a0, b0, b1, a1, uv: uv, awayFrom: middle - side)
                mesh.addFlatQuad(a0, b0, b1, a1, uv: uv, awayFrom: middle + side)
            }
            for i in 0..<(points.count - 1) {
                if tall {
                    strip(i, 0.1, Double(height))
                } else {
                    strip(i, 0.4, 0.5)
                    strip(i, 0.8, 0.9)
                }
            }
        case .hedge, .wall:
            let isHedge = barrier.kind == .hedge
            let half = Double(isHedge ? hedgeHalfWidth : wallHalfWidth)
            let height = isHedge ? min(max(barrier.height ?? 1.3, 0.6), 3) : min(max(barrier.height ?? 1.0, 0.4), 4)
            let sideIndex = isHedge ? ObjectPalette.Index.bush : ObjectPalette.Index.wallStone
            let topIndex = isHedge ? ObjectPalette.Index.bush : ObjectPalette.Index.trimLight
            let sideUV = ObjectPalette.uv(sideIndex), topUV = ObjectPalette.uv(topIndex)
            for i in 0..<(points.count - 1) {
                func corner(_ k: Int, _ offset: Double, _ lift: Double) -> SIMD3<Float> { scene(k, offset: offset, lift: lift) }
                let lowLeftA = corner(i, half, -0.1), lowLeftB = corner(i + 1, half, -0.1)
                let lowRightA = corner(i, -half, -0.1), lowRightB = corner(i + 1, -half, -0.1)
                let topLeftA = corner(i, half, height), topLeftB = corner(i + 1, half, height)
                let topRightA = corner(i, -half, height), topRightB = corner(i + 1, -half, height)
                let inside = (lowLeftA + topRightB) / 2
                mesh.addFlatQuad(lowLeftA, lowLeftB, topLeftB, topLeftA, uv: sideUV, awayFrom: inside)
                mesh.addFlatQuad(lowRightA, lowRightB, topRightB, topRightA, uv: sideUV, awayFrom: inside)
                mesh.addFlatQuad(topLeftA, topLeftB, topRightB, topRightA, uv: topUV, awayFrom: inside - up * 5)
                if i == 0 {
                    mesh.addFlatQuad(lowLeftA, lowRightA, topRightA, topLeftA, uv: sideUV, awayFrom: inside)
                }
                if i == points.count - 2 {
                    mesh.addFlatQuad(lowLeftB, lowRightB, topRightB, topLeftB, uv: sideUV, awayFrom: inside)
                }
            }
        }
    }
}
