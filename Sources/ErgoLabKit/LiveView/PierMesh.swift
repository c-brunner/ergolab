// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A pier or jetty from the map (`man_made=pier`, an open way that runs from the shore out over the water).
public struct OSMPier: Sendable, Equatable {
    public var points: [SIMD2<Double>]
    /// `width` of the tag in metres, when it is mapped.
    public var width: Double?
    public init(points: [SIMD2<Double>], width: Double? = nil) {
        self.points = points
        self.width = width
    }
}

/// Piers: a wooden deck 0.4 m over the shore's height (never lower than the ground under it) on pairs of posts every 3 m, with a low rail on
/// both sides. The deck keeps the height of the shore end, so out over the water it is level.
public enum PierMesh {
    public struct Result: Sendable {
        public var mesh = MeshData()
        /// Piers left out because the terrain height there is not loaded yet.
        public var skipped = 0
        public var count = 0
    }

    public static let spacing: Double = 3
    public static let deckLift: Double = 0.4
    public static let defaultWidth: Double = 1.8
    public static let railHeight: Double = 0.9

    public static func build(piers: [OSMPier], heightAt: (_ east: Double, _ north: Double) -> Double?, limit: Int = 60) -> Result {
        var result = Result()
        for pier in piers {
            guard result.count < limit, pier.points.count >= 2 else { continue }
            let points = BarrierMesh.resample(pier.points, step: spacing)
            guard points.count >= 2, let first = points.first, let shore = heightAt(first.x, first.y) else {
                if pier.points.count >= 2 { result.skipped += 1 }
                continue
            }
            // A closed way is an area, not a pier.
            if let a = pier.points.first, let b = pier.points.last, hypot(a.x - b.x, a.y - b.y) < 0.5 { continue }
            var ground: [Double] = []
            var complete = true
            for p in points {
                if let h = heightAt(p.x, p.y) { ground.append(h) } else { complete = false; break }
            }
            guard complete else { result.skipped += 1; continue }
            add(points, ground: ground, shore: shore, width: min(max(pier.width ?? defaultWidth, 0.8), 6), into: &result.mesh)
            result.count += 1
        }
        return result
    }

    static func add(_ points: [SIMD2<Double>], ground: [Double], shore: Double, width: Double, into mesh: inout MeshData) {
        let wood = ObjectPalette.Index.wallWood
        let n = BarrierMesh.normals(points)
        let level = ground.map { max(shore, $0) + deckLift }
        func scene(_ i: Int, _ offset: Double, _ y: Double) -> SIMD3<Float> {
            let p = points[i] + n[i] * offset
            return SIMD3(Float(p.x), Float(y), Float(-p.y))
        }
        for i in 0..<(points.count - 1) {
            mesh.addBeam(from: scene(i, 0, level[i] - 0.06), to: scene(i + 1, 0, level[i + 1] - 0.06), width: Float(width), height: 0.12, paletteIndex: wood)
        }
        let half = width / 2
        for i in points.indices {
            let d = i + 1 < points.count ? points[i + 1] - points[i] : points[i] - points[i - 1]
            let length = max(hypot(d.x, d.y), 1e-9)
            let along = SIMD3<Float>(Float(d.x / length), 0, Float(-d.y / length))
            let across = SIMD3<Float>(Float(n[i].x), 0, Float(-n[i].y))
            for side in [-1.0, 1.0] {
                let bottom = min(ground[i] - 0.3, level[i] - 1.2)
                // The post runs from below the deck to the rail on top.
                mesh.addOrientedBox(base: scene(i, side * (half - 0.08), bottom), right: across, forward: along, halfRight: 0.07, halfForward: 0.07,
                                    height: Float(level[i] + railHeight - bottom), paletteIndex: wood)
            }
        }
        for side in [-1.0, 1.0] {
            for i in 0..<(points.count - 1) {
                mesh.addBeam(from: scene(i, side * (half - 0.08), level[i] + railHeight - 0.05), to: scene(i + 1, side * (half - 0.08), level[i + 1] + railHeight - 0.05),
                             width: 0.06, height: 0.06, paletteIndex: wood)
            }
        }
    }
}
