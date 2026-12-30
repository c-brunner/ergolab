// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// What is seen on a frozen lake in winter: blown snow in patches, cracks, and a ragged rim of snow along the shore. A see-through picture that repeats, on a
/// layer a little above the water like `WaterShine`, which rests in winter.
public enum LakeIce {
    /// Pixels and metres of the picture, and the part of it (rows at its lower edge) that holds the rim of the shore.
    public static let size = 512, metres: Float = 64
    public static let rimSize = 128, rimLength: Float = 24

    /// The ice of a piece of water.
    public static func layer(_ water: MeshData) -> MeshData {
        var mesh = MeshData()
        mesh.positions = water.positions.map { $0 + SIMD3(0, WaterShine.lift, 0) }
        mesh.normals = [SIMD3<Float>](repeating: SIMD3(0, 1, 0), count: mesh.positions.count)
        mesh.uvs = water.positions.map { SIMD2($0.x, $0.z) / metres }
        mesh.indices = water.indices
        return mesh
    }

    /// The rim: the foam strip of the shore (`WaterMesh.Result.shore`, quads of two triangles) with coordinates that run along it.
    public static func rim(_ shore: MeshData) -> MeshData {
        var mesh = shore, along: Float = 0
        mesh.positions = shore.positions.map { $0 + SIMD3(0, WaterShine.lift + WaterShine.foamLift, 0) }
        for quad in stride(from: 0, to: shore.positions.count - 5, by: 6) {
            // (All corners at the first end get `along`, those at the other end the length more: the outer edge is the longer or shorter one, no matter.)
            let edge = (quad..<quad + 6).filter { shore.uvs[$0].y > 0.5 }
            guard let first = edge.first, let other = edge.max(by: { simd_distance(shore.positions[$0], shore.positions[first]) < simd_distance(shore.positions[$1], shore.positions[first]) }) else { continue }
            let from = shore.positions[first], way = shore.positions[other] - from, length = simd_length(way)
            guard length > 0.001 else { continue }
            for k in quad..<quad + 6 {
                let share = min(max(simd_dot(shore.positions[k] - from, way) / (length * length), 0), 1)
                mesh.uvs[k] = SIMD2((along + length * share.rounded()) / rimLength, shore.uvs[k].y)
            }
            along += length
        }
        return mesh
    }

    /// Smooth noise that repeats after `cells` across and `rows` down (the same when not given).
    private static func noise(_ x: Double, _ y: Double, cells: Int, rows: Int? = nil, seed: UInt64) -> Double {
        let down = rows ?? cells, a = Int(x.rounded(.down)), b = Int(y.rounded(.down)), u = x - Double(a), v = y - Double(b), s = u * u * (3 - 2 * u), t = v * v * (3 - 2 * v)
        func at(_ i: Int, _ j: Int) -> Double {
            var random = DeterministicRandom(seed: DeterministicRandom.seed(((i % cells) + cells) % cells, ((j % down) + down) % down, seed))
            return random.unit()
        }
        return (at(a, b) * (1 - s) + at(a + 1, b) * s) * (1 - t) + (at(a, b + 1) * (1 - s) + at(a + 1, b + 1) * s) * t
    }

    /// RGBA: snow and cracks in white, dark clear ice in blue, the rest see-through. Repeats in both directions.
    public static func pixels() -> [UInt8] {
        // Plates of ice with cracks between them: the border between the two nearest of a few random points.
        let plates = 5
        var points: [SIMD2<Double>] = []
        for i in 0..<plates { for j in 0..<plates {
            var random = DeterministicRandom(seed: DeterministicRandom.seed(i, j, 6_121))
            points.append(SIMD2(Double(i) + random.range(0.05, 0.95), Double(j) + random.range(0.05, 0.95)))
        } }
        var out = [UInt8](repeating: 0, count: size * size * 4)
        // (The noise at the corners of a coarser grid is enough for the warp; everything else is per pixel.)
        out.withUnsafeMutableBufferPointer { buffer in
            for row in 0..<size {
                for column in 0..<size {
                    let x = (Double(column) + 0.5) / Double(size), y = (Double(row) + 0.5) / Double(size)
                    let wind = noise(x * 4, y * 8, cells: 4, rows: 8, seed: 71) * 0.6 + noise(x * 16, y * 32, cells: 16, rows: 32, seed: 72) * 0.28 + noise(x * 64, y * 64, cells: 64, seed: 73) * 0.12
                    let bend = SIMD2(noise(x * 16, y * 16, cells: 16, seed: 74), noise(x * 16, y * 16, cells: 16, seed: 75)) * 0.35
                    let p = SIMD2(x, y) * Double(plates) + bend, ci = Int(p.x.rounded(.down)), cj = Int(p.y.rounded(.down))
                    var one = Double.infinity, two = Double.infinity
                    for di in -1...1 { for dj in -1...1 {
                        let i = ((ci + di) % plates + plates) % plates, j = ((cj + dj) % plates + plates) % plates
                        let q = points[i * plates + j] + SIMD2(Double(ci + di - i), Double(cj + dj - j)), d = simd_distance(p, q)
                        if d < one { two = one; one = d } else if d < two { two = d }
                    } }
                    // A crack of about 15 cm that opens and closes on its way.
                    let open = noise(x * 8, y * 8, cells: 8, seed: 76), crack = smoothstep(0.02, 0.004, two - one) * smoothstep(0.3, 0.55, open) * 0.75
                    let snow = smoothstep(0.5, 0.68, wind) * 0.85, clear = smoothstep(0.42, 0.28, wind) * 0.35
                    let white = max(snow, crack), alpha = max(white, clear), share = alpha > 0 ? white / alpha : 1, k = (row * size + column) * 4
                    let colour = SIMD3(96, 132, 158) * (1 - share) + SIMD3(240, 245, 250) * share
                    buffer[k] = UInt8(colour.x); buffer[k + 1] = UInt8(colour.y); buffer[k + 2] = UInt8(colour.z); buffer[k + 3] = UInt8(alpha * 255)
                }
            }
        }
        return out
    }

    /// RGBA of the rim: snow, thick at the shore (the first row, `uv.y` = 1) and torn towards the lake. Repeats along the shore.
    public static func rimPixels() -> [UInt8] {
        (0..<rimSize * rimSize).flatMap { k -> [UInt8] in
            let x = (Double(k % rimSize) + 0.5) / Double(rimSize), across = 1 - (Double(k / rimSize) + 0.5) / Double(rimSize)
            let torn = noise(x * 6, across * 2, cells: 6, rows: 4, seed: 81) * 0.6 + noise(x * 24, across * 6, cells: 24, rows: 8, seed: 82) * 0.4
            return [240, 245, 250, UInt8(255 * 0.95 * smoothstep(0.42, 0.6, across * 0.75 + torn * 0.45 - 0.05) * smoothstep(0, 0.08, across))]
        }
    }
}
