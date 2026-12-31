// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Pictures of a relief, made from heights that repeat without a seam. Every level of the picture is baked here: a smaller one holds the average direction of
/// the surface under its pixels, so a relief that is too fine to be seen becomes flat instead of flickering.
public struct NormalMap: Sendable {
    /// Pixels across the largest level; bytes of a pixel (two for each relief in it); the levels, the largest first.
    public let size: Int, channels: Int, levels: [[UInt8]]

    /// The steepest slope that a slope map can hold.
    static let steepest: Float = 1.5

    /// How much the height rises per metre along the row and down the rows. `length`: metres that the pattern covers.
    static func slopes(_ heights: [Float], size: Int, length: Float) -> [SIMD2<Float>] {
        let scale = Float(size) / (2 * length)
        var result = [SIMD2<Float>](repeating: .zero, count: size * size)
        for y in 0..<size {
            let up = (y + size - 1) % size * size, down = (y + 1) % size * size, row = y * size
            for x in 0..<size {
                result[row + x] = SIMD2(heights[row + (x + 1) % size] - heights[row + (x + size - 1) % size], heights[down + x] - heights[up + x]) * scale
            }
        }
        return result
    }

    /// For the shader nodes of the ground and the road: the slopes themselves, two reliefs in one picture at most. (0 is the byte 128, `steepest` is 255.)
    static func slopeMap(_ reliefs: [[SIMD2<Float>]], size: Int) -> NormalMap {
        let limit = SIMD2<Float>(repeating: steepest)
        return NormalMap(reliefs.map { $0.map { simd_clamp($0, -limit, limit) / steepest } }, size: size)
    }

    /// For `PhysicallyBasedMaterial.normal`: x and y of the unit normal (x along the row, y up the picture, against the rows).
    static func tangentMap(_ slopes: [SIMD2<Float>], size: Int) -> NormalMap {
        NormalMap([slopes.map { s in SIMD2(-s.x, s.y) / (1 + simd_length_squared(s)).squareRoot() }], size: size)
    }

    /// `layers`: pairs of numbers from -1 to 1.
    private init(_ layers: [[SIMD2<Float>]], size: Int) {
        var layers = layers, width = size, levels: [[UInt8]] = []
        while true {
            var bytes = [UInt8](repeating: 128, count: width * width * layers.count * 2)
            for (n, layer) in layers.enumerated() {
                for (index, value) in layer.enumerated() {
                    bytes[(index * layers.count + n) * 2] = UInt8((128 + 127 * value.x).rounded())
                    bytes[(index * layers.count + n) * 2 + 1] = UInt8((128 + 127 * value.y).rounded())
                }
            }
            levels.append(bytes)
            guard width > 1 else { break }
            width /= 2
            layers = layers.map { Self.half($0, width: width) }
        }
        (self.size, channels, self.levels) = (size, layers.count * 2, levels)
    }

    /// The average of every four pixels. `width`: of the result.
    static func half(_ values: [SIMD2<Float>], width: Int) -> [SIMD2<Float>] {
        (0..<width * width).map { index in
            let at = (index / width) * 4 * width + (index % width) * 2, below = at + 2 * width
            return (values[at] + values[at + 1] + values[below] + values[below + 1]) / 4
        }
    }
}

/// The relief of walls and roofs, made of the same bricks, stones, boards and tiles as `WallTexture`.
public enum WallRelief {
    public static let size = 512
    /// Pixels of the colours that go with the relief: finer than the plain ones, so that the joints are seen.
    public static let colourSize = 256

    /// What the app needs of all walls and roofs, baked once on another thread.
    public struct Baked: Sendable {
        /// For lit surfaces: the relief of each pattern, and the colours (by the index in the palette) as they are.
        public let maps: [WallPattern: NormalMap], colours: [Int: [UInt8]]
        /// For all others: the colours with the light from above on the relief.
        public let shaded: [Int: [UInt8]]
    }

    public static func bake() -> Baked {
        var maps: [WallPattern: NormalMap] = [:], colours: [Int: [UInt8]] = [:], shaded = colours
        var light: [WallPattern: [Float]] = [:]
        for pattern in WallPattern.allCases {
            guard let slopes = slopes(pattern) else { continue }
            maps[pattern] = .tangentMap(slopes, size: size)
            light[pattern] = lightFromAbove(slopes)
        }
        for index in BuildingColours.walls + BuildingColours.roofs {
            let pattern = WallPattern.pattern(forPalette: index)
            guard let light = light[pattern] else { continue }
            let plain = WallTexture.bake(palette: index, size: colourSize)
            colours[index] = plain
            // (The painted tiles of the roofs have their shadows already, and boards that stand upright have no upper edges.)
            if !pattern.isRoof, pattern != .wood { shaded[index] = shade(plain, light) }
        }
        return Baked(maps: maps, colours: colours, shaded: shaded)
    }

    static func slopes(_ pattern: WallPattern) -> [SIMD2<Float>]? {
        guard pattern != .glass else { return nil }
        var heights = [Float](repeating: 0, count: size * size)
        for row in 0..<size {
            for column in 0..<size { heights[row * size + column] = Float(height(pattern, u: (Double(column) + 0.5) / Double(size), v: (Double(row) + 0.5) / Double(size))) }
        }
        return NormalMap.slopes(heights, size: size, length: WallTexture.tileMetres)
    }

    /// Walls that are drawn without light stand in every direction, but the sky is above all of them: upper edges are a little brighter and lower ones
    /// darker. A factor for each pixel of the colours, 1 on average.
    static func lightFromAbove(_ slopes: [SIMD2<Float>]) -> [Float] {
        NormalMap.half(slopes, width: colourSize).map { min(max(1 + 0.45 * $0.y, 0.7), 1.3) }
    }

    static func shade(_ pixels: [UInt8], _ light: [Float]) -> [UInt8] {
        var result = pixels
        for (index, factor) in light.enumerated() {
            for channel in 0..<3 { result[index * 4 + channel] = UInt8(min(Float(pixels[index * 4 + channel]) * factor + 0.5, 255)) }
        }
        return result
    }

    /// How far the surface stands out (m). The joints lie where `WallTexture` paints them (`v` from the top).
    static func height(_ pattern: WallPattern, u: Double, v: Double) -> Double {
        typealias W = WallTexture
        /// From the joint (0) to the surface (1) within `width`; `away`: from the nearest joint.
        func rise(_ away: Double, _ width: Double) -> Double { smoothstep(0, width, away) }
        let metres = Double(W.tileMetres)
        switch pattern {
        case .glass: return 0
        case .plaster:
            return 0.005 * W.noise(u, v, cellsX: 48, cellsY: 48, seed: 1) + 0.0025 * W.noise(u, v, cellsX: 170, cellsY: 170, seed: 31)
        case .brick:
            let y = v * 28 + 0.4, row = Int(y.rounded(.down)) % 28, x = u * 10 + 0.3 + (row % 2 == 0 ? 0 : 0.5), fx = W.fraction(x), fy = W.fraction(y)
            let away = min(min(fy - 0.14, 1 - fy) * metres / 28, min(fx - 0.05, 1 - fx) * metres / 10)
            return 0.009 * rise(away, 0.014) + 0.002 * W.noise(u, v, cellsX: 90, cellsY: 90, seed: 32)
        case .stone:
            let y = v * 8 + 0.3, row = Int(y.rounded(.down)) % 8, fy = W.fraction(y), along = W.fraction(u + W.hash(row, 99, 17))
            let edges = W.stoneEdges(row: row), start = edges.last { $0 <= along } ?? 0, end = edges.first { $0 > along } ?? 1
            let away = min(min(fy - 0.08, 1 - fy) * metres / 8, min(along - start - 0.007, end - along) * metres)
            return 0.014 * rise(away, 0.035) + 0.012 * W.noise(u, v, cellsX: 40, cellsY: 40, seed: 8)
        case .wood:
            let fx = W.fraction(u * 20 + 0.45)
            return 0.012 * rise(min(fx - 0.08, 1 - fx) * metres / 20, 0.016) + 0.0025 * W.noise(u, v, cellsX: 80, cellsY: 3, seed: 12)
        case .concrete:
            let fx = W.fraction(u * 2 + 0.3), fy = W.fraction(v * 3 + 0.3), away = min(min(fx - 0.03, 1 - fx) * metres / 2, min(fy - 0.025, 1 - fy) * metres / 3)
            return 0.012 * rise(away, 0.02) + 0.003 * W.noise(u, v, cellsX: 48, cellsY: 48, seed: 14)
        case .tiles:
            // (The lower rim of a course lies on the next one.)
            let fx = W.fraction(u * 16 + 0.25), fy = W.fraction(v * 12 + 0.4)
            return 0.045 * sin(fx * .pi) + 0.03 * fy * rise(1 - fy, 0.14)
        case .slate:
            let y = v * 14 + 0.4, course = Int(y.rounded(.down)) % 14, fx = W.fraction(u * 12 + 0.25 + (course % 2 == 0 ? 0 : 0.5)), fy = W.fraction(y)
            return 0.015 * fy * rise(1 - fy, 0.13) + 0.006 * rise(min(fx - 0.06, 1 - fx) * metres / 12, 0.016) + 0.002 * W.noise(u, v, cellsX: 60, cellsY: 60, seed: 25)
        case .sheet:
            let fx = W.fraction(u * 8 + 0.3)
            return 0.025 * rise(0.06 - abs(fx - 0.06), 0.05)
        }
    }

    /// The direction of the picture on each corner of a mesh of triangles that share no corners (`addTexturedTriangle`): along its rows, and up. `flipV` does not
    /// matter: the texture coordinates of walls grow upwards.
    public static func tangents(_ mesh: MeshData) -> (along: [SIMD3<Float>], up: [SIMD3<Float>]) {
        var along = [SIMD3<Float>](repeating: SIMD3(1, 0, 0), count: mesh.positions.count), up = [SIMD3<Float>](repeating: SIMD3(0, 1, 0), count: mesh.positions.count)
        guard mesh.uvs.count == mesh.positions.count, mesh.normals.count == mesh.positions.count else { return (along, up) }
        for start in stride(from: 0, to: mesh.indices.count - mesh.indices.count % 3, by: 3) {
            let i = (0..<3).map { Int(mesh.indices[start + $0]) }
            let p = mesh.positions[i[1]] - mesh.positions[i[0]], q = mesh.positions[i[2]] - mesh.positions[i[0]]
            let s = mesh.uvs[i[1]] - mesh.uvs[i[0]], t = mesh.uvs[i[2]] - mesh.uvs[i[0]], area = s.x * t.y - t.x * s.y
            guard abs(area) > 1e-9 else { continue }
            let a = (p * t.y - q * s.y) / area, b = (q * s.x - p * t.x) / area
            guard simd_length_squared(a) > 1e-12, simd_length_squared(b) > 1e-12 else { continue }
            for corner in i { along[corner] = simd_normalize(a); up[corner] = simd_normalize(b) }
        }
        return (along, up)
    }
}
