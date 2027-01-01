// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// One row of vines: a narrow, uneven wall of leaves on thin stems between wooden posts. In winter the leaves are gone: posts, stems, the bent cane and its shoots.
/// The leaves get their pattern from `GreeneryTexture`.
public enum VineMesh {
    /// The leaves begin and end at these heights (m), and how far they reach to each side.
    static let low: Float = 0.5, high: Float = 1.75, wide: Float = 0.3
    /// Metres between two stems and between two posts, and between two cuts through the leaves near the way.
    static let stemSpacing = 1.2, postSpacing = 6.0, fine = 1.0
    /// How near the way (m) a row has its stems and the fine shape.
    public static let nearby = 16.0
    static let postHeight: Float = 1.9, caneHeight: Float = 0.75

    /// `isNear`: whether a place lies within `nearby` of the way.
    static func add(_ points: [SIMD2<Double>], _ heights: [Double], season: LiveSeason, isNear: (SIMD2<Double>) -> Bool, into mesh: inout MeshData) {
        guard points.count >= 2, points.count == heights.count else { return }
        typealias Index = ObjectPalette.Index
        let isBare = season == .winter, leaves = ObjectPalette.uv(Index.leaf), deep = ObjectPalette.uv(Index.bush), bare = ObjectPalette.uv(Index.bare)
        /// A number of 0 to 1 that belongs to a place, so that neighbouring pieces meet.
        func roll(_ p: SIMD2<Double>, _ salt: Int) -> Float {
            var random = DeterministicRandom(seed: DeterministicRandom.seed(Int((p.x * 20).rounded()), Int((p.y * 20).rounded()), UInt64(salt)))
            return Float(random.unit())
        }
        func scene(_ p: SIMD2<Double>, _ h: Double, _ lift: Float) -> SIMD3<Float> { SIMD3(Float(p.x), Float(h) + lift, Float(-p.y)) }
        /// The outline of the leaves: up one side, down the other.
        func ring(_ p: SIMD2<Double>, _ h: Double, _ side: SIMD3<Float>) -> [SIMD3<Float>] {
            let foot = scene(p, h, 0), left = wide * (0.7 + 0.6 * roll(p, 1)), right = wide * (0.7 + 0.6 * roll(p, 2))
            let bottom = low + 0.2 * (roll(p, 3) - 0.5), top = high + 0.35 * (roll(p, 4) - 0.7), belly = (bottom + top) / 2 + 0.3 * (roll(p, 5) - 0.5)
            func at(_ out: Float, _ up: Float) -> SIMD3<Float> { foot + side * out + SIMD3(0, up, 0) }
            return [at(-0.5 * left, bottom), at(-left, belly), at(-0.45 * left, top), at(0.45 * right, top - 0.08), at(right, belly), at(0.5 * right, bottom)]
        }
        /// A pole with three sides and no lid.
        func pole(_ p: SIMD2<Double>, _ h: Double, _ height: Float, _ half: Float, _ side: SIMD3<Float>, _ along: SIMD2<Double>) {
            let foot = scene(p, h, -0.05), head = scene(p, h, height), turn = side * half, ahead = SIMD3<Float>(Float(along.x), 0, Float(-along.y)) * half
            let corners = [turn, ahead - turn * 0.5, -ahead - turn * 0.5], uv = ObjectPalette.uv(Index.trunk)
            for n in 0..<3 { let c = corners[n], d = corners[(n + 1) % 3]; mesh.addFlatQuad(foot + c, foot + d, head + d * 0.7, head + c * 0.7, uv: uv, awayFrom: (foot + head) / 2) }
        }
        let nears = (0..<(points.count - 1)).map { isNear((points[$0] + points[$0 + 1]) / 2) }
        var untilStem = 0.0, untilPost = 0.0
        for i in 0..<(points.count - 1) {
            let a = points[i], b = points[i + 1], length = simd_distance(a, b)
            guard length > 1e-6 else { continue }
            let along = (b - a) / length, side = SIMD3<Float>(Float(-along.y), 0, Float(-along.x)), near = nears[i]
            func place(_ t: Double) -> (SIMD2<Double>, Double) { (a + (b - a) * t, heights[i] + (heights[i + 1] - heights[i]) * t) }
            let parts = near ? max(Int((length / fine).rounded(.up)), 1) : 1
            for k in 0..<parts {
                let from = place(Double(k) / Double(parts)), to = place(Double(k + 1) / Double(parts))
                if isBare {
                    // The cane along the wire, to be seen from both sides.
                    let u = scene(from.0, from.1, caneHeight + 0.1 * (roll(from.0, 6) - 0.5)), v = scene(to.0, to.1, caneHeight + 0.1 * (roll(to.0, 6) - 0.5))
                    let thick = SIMD3<Float>(0, near ? 0.03 : 0.07, 0), middle = (u + v) / 2
                    for way in [side, -side] { mesh.addFlatQuad(u - thick, v - thick, v + thick, u + thick, uv: bare, awayFrom: middle - way) }
                    guard near else { continue }
                    for (share, salt) in [(0.25, 7), (0.75, 8)] {
                        let p = place((Double(k) + share) / Double(parts)), foot = scene(p.0, p.1, caneHeight), lean = along * Double(roll(p.0, salt) - 0.5) * 0.5
                        let tip = foot + SIMD3(Float(lean.x), 0.45 + 0.35 * roll(p.0, salt + 2), Float(-lean.y)), half = SIMD3<Float>(Float(along.x), 0, Float(-along.y)) * 0.012
                        for way in [side, -side] { mesh.addFlatTriangle(foot - half, foot + half, tip, uv: bare, awayFrom: foot - way) }
                    }
                    continue
                }
                var one = ring(from.0, from.1, side), two = ring(to.0, to.1, side)
                if !near {
                    // Further away two sides and a top are enough.
                    func simple(_ r: [SIMD3<Float>]) -> [SIMD3<Float>] { [SIMD3(r[1].x, r[0].y, r[1].z), r[2], r[3], SIMD3(r[4].x, r[5].y, r[4].z)] }
                    (one, two) = (simple(one), simple(two))
                }
                let inside = (one.reduce(.zero, +) + two.reduce(.zero, +)) / Float(one.count * 2)
                for n in 0..<(one.count - 1) { mesh.addFlatQuad(one[n], two[n], two[n + 1], one[n + 1], uv: near && (n == 0 || n == 4) ? deep : leaves, awayFrom: inside) }
                // (The ends of a row are closed, also where it changes its shape.)
                for (end, isEnd) in [(one, k == 0 && (i == 0 || nears[i - 1] != near)), (two, k == parts - 1 && (i == points.count - 2 || nears[i + 1] != near))] where isEnd {
                    for n in 1..<(end.count - 1) { mesh.addFlatTriangle(end[0], end[n], end[n + 1], uv: deep, awayFrom: inside) }
                }
            }
            while untilPost < length {
                let p = place(untilPost / length)
                if near { mesh.addPost(base: scene(p.0, p.1, -0.05), height: postHeight + 0.05, halfWidth: 0.04, paletteIndex: Index.trunk) } else { pole(p.0, p.1, postHeight, 0.05, side, along) }
                untilPost += postSpacing
            }
            untilPost -= length
            while untilStem < length {
                let p = place(untilStem / length)
                if near { pole(p.0, p.1, caneHeight, 0.03, side, along) }
                untilStem += stemSpacing
            }
            untilStem -= length
        }
    }
}
