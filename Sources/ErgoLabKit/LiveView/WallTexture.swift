// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// What the surface of a wall is made of.
public enum WallPattern: Sendable, CaseIterable {
    case plaster, brick, stone, wood, concrete, glass

    /// The pattern that goes with a wall colour of the object palette (the plaster colours share one).
    public static func pattern(forPalette index: Int) -> WallPattern {
        typealias Index = ObjectPalette.Index
        switch index {
        case Index.wallBrick: return .brick
        case Index.wallStone: return .stone
        case Index.wallWood: return .wood
        case Index.wallConcrete: return .concrete
        case Index.wallGlass: return .glass
        default: return .plaster
        }
    }
}

/// Tileable textures for walls: roughcast plaster, brick courses, rubble stone, boards, concrete panels and curtain walls. The flat colour of
/// the object palette showed no structure at all; a wall carries one of these instead (one texture per wall colour, repeating every
/// `tileMetres` along and up the wall). The detail is a few percent of brightness around the palette colour, so the colours stay what they were.
public enum WallTexture {
    /// How many metres of wall one repeat of the texture covers.
    public static let tileMetres: Float = 4
    public static let size = 128

    /// RGBA bytes (row 0 on top) of the texture for a wall colour of the palette.
    public static func bake(palette index: Int, size: Int = WallTexture.size) -> [UInt8] {
        let base = ObjectPalette.colors(season: .summer)[min(max(index, 0), ObjectPalette.count - 1)]
        let pattern = WallPattern.pattern(forPalette: index)
        var pixels = [UInt8](repeating: 255, count: size * size * 4)
        for row in 0..<size {
            for column in 0..<size {
                let u = (Double(column) + 0.5) / Double(size), v = (Double(row) + 0.5) / Double(size)
                let colour = shade(pattern, base: base, u: u, v: v)
                let offset = (row * size + column) * 4
                pixels[offset] = byte(colour.x)
                pixels[offset + 1] = byte(colour.y)
                pixels[offset + 2] = byte(colour.z)
            }
        }
        return pixels
    }

    static func byte(_ value: Float) -> UInt8 { UInt8(min(max(value, 0), 1) * 255 + 0.5) }

    // MARK: Noise that repeats with the tile

    static func hash(_ x: Int, _ y: Int, _ seed: Int) -> Double {
        var h = UInt64(truncatingIfNeeded: x) &* 0x9E37_79B9_7F4A_7C15
        h ^= UInt64(truncatingIfNeeded: y) &* 0xC2B2_AE3D_27D4_EB4F
        h ^= UInt64(truncatingIfNeeded: seed) &* 0x1656_67B1_9E37_79F9
        h ^= h >> 29
        h = h &* 0xBF58_476D_1CE4_E5B9
        h ^= h >> 32
        return Double(h & 0xFFFFF) / Double(0xFFFFF)
    }

    /// Value noise (0 ... 1) on a lattice of `cellsX` x `cellsY` that wraps around the tile.
    static func noise(_ u: Double, _ v: Double, cellsX: Int, cellsY: Int, seed: Int) -> Double {
        let x = u * Double(cellsX), y = v * Double(cellsY)
        let x0 = Int(x.rounded(.down)), y0 = Int(y.rounded(.down))
        let fx = x - Double(x0), fy = y - Double(y0)
        let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
        func at(_ i: Int, _ j: Int) -> Double { hash(((i % cellsX) + cellsX) % cellsX, ((j % cellsY) + cellsY) % cellsY, seed) }
        let top = at(x0, y0) * (1 - sx) + at(x0 + 1, y0) * sx
        let bottom = at(x0, y0 + 1) * (1 - sx) + at(x0 + 1, y0 + 1) * sx
        return top * (1 - sy) + bottom * sy
    }

    static func fraction(_ value: Double) -> Double { value - value.rounded(.down) }

    // MARK: Patterns

    static func shade(_ pattern: WallPattern, base: SIMD3<Float>, u: Double, v: Double) -> SIMD3<Float> {
        switch pattern {
        case .plaster: return plaster(base, u, v)
        case .brick: return brick(base, u, v)
        case .stone: return stone(base, u, v)
        case .wood: return wood(base, u, v)
        case .concrete: return concrete(base, u, v)
        case .glass: return glass(base, u, v)
        }
    }

    /// Roughcast: fine speckle, soft clouds and a few dark pits.
    static func plaster(_ base: SIMD3<Float>, _ u: Double, _ v: Double) -> SIMD3<Float> {
        let fine = noise(u, v, cellsX: 48, cellsY: 48, seed: 1)
        let medium = noise(u, v, cellsX: 12, cellsY: 12, seed: 2)
        let clouds = noise(u, v, cellsX: 4, cellsY: 4, seed: 3)
        var factor = 0.92 + 0.11 * fine + 0.06 * (medium - 0.5) + 0.07 * (clouds - 0.5)
        if fine > 0.9 { factor *= 0.86 }
        return base * Float(factor)
    }

    /// Courses of bricks (28 per tile, 10 bricks per course, every other course shifted by half a brick) with light mortar.
    static func brick(_ base: SIMD3<Float>, _ u: Double, _ v: Double) -> SIMD3<Float> {
        let courses = 28.0, perCourse = 10.0
        // The pattern is shifted a little so that no joint lies on the edge of the tile.
        let rowPosition = v * courses + 0.4
        let row = Int(rowPosition.rounded(.down)) % 28
        let fy = fraction(rowPosition)
        let x = u * perCourse + 0.3 + (row % 2 == 0 ? 0 : 0.5)
        let column = ((Int(x.rounded(.down)) % 10) + 10) % 10
        let fx = fraction(x)
        let mortar = SIMD3<Float>(0.80, 0.78, 0.74)
        if fy < 0.14 || fx < 0.05 { return (base * 0.25 + mortar * 0.75) * Float(0.94 + 0.08 * noise(u, v, cellsX: 40, cellsY: 40, seed: 4)) }
        let tone = 0.76 + 0.36 * hash(column, row, 5)
        var factor = tone * (0.95 + 0.09 * noise(u, v, cellsX: 64, cellsY: 64, seed: 6))
        if fy > 0.88 { factor *= 0.9 }                                    // the shadow under the next course
        return base * Float(factor)
    }

    /// Rubble: eight rows of five blocks of different width, each in its own tone, with dark joints.
    static func stone(_ base: SIMD3<Float>, _ u: Double, _ v: Double) -> SIMD3<Float> {
        let rows = 8.0, blocks = 5
        let rowPosition = v * rows + 0.3
        let row = Int(rowPosition.rounded(.down)) % 8
        let fy = fraction(rowPosition)
        // Every row starts at another place, so that no joint runs up the edge of the tile.
        let u = fraction(u + hash(row, 99, 17))
        // The block edges of the row (the first one is the start of the shifted row).
        var edges: [Double] = []
        for k in 0..<blocks { edges.append(k == 0 ? 0 : (Double(k) + (hash(row, k, 7) - 0.5) * 0.55) / Double(blocks)) }
        var block = 0
        var start = 0.0
        for k in 0..<blocks where edges[k] <= u { block = k; start = edges[k] }
        let joint = u - start < 0.007 || fy < 0.08
        let tone = 0.72 + 0.46 * hash(row, block, 9)
        var factor = tone * (0.93 + 0.12 * noise(u, v, cellsX: 40, cellsY: 40, seed: 8)) * (0.92 + 0.13 * fy)
        if joint { factor = 0.5 + 0.08 * noise(u, v, cellsX: 32, cellsY: 32, seed: 10) }
        return base * Float(factor)
    }

    /// Boards (20 per tile) with gaps, a tone for every board and the grain along it.
    static func wood(_ base: SIMD3<Float>, _ u: Double, _ v: Double) -> SIMD3<Float> {
        let boards = 20.0
        let position = u * boards + 0.45
        let board = Int(position.rounded(.down)) % 20
        let fx = fraction(position)
        let tone = 0.80 + 0.32 * hash(board, 0, 11)
        let grain = noise(u, v, cellsX: 80, cellsY: 3, seed: 12)
        var factor = tone * (0.90 + 0.16 * grain)
        if fx < 0.08 { factor *= 0.55 } else if fx < 0.16 { factor *= 0.9 }
        // A knot here and there.
        let knotCell = Int((v * 4).rounded(.down))
        if hash(board, knotCell, 13) > 0.93 {
            let cy = (Double(knotCell) + 0.5) / 4
            if hypot((fx - 0.5) * 0.05, v - cy) < 0.012 { factor *= 0.6 }
        }
        return base * Float(factor)
    }

    /// Panels of two by three per tile with dark joints, a fine surface and rain streaks.
    static func concrete(_ base: SIMD3<Float>, _ u: Double, _ v: Double) -> SIMD3<Float> {
        let fx = fraction(u * 2 + 0.3), fy = fraction(v * 3 + 0.3)
        let surface = noise(u, v, cellsX: 48, cellsY: 48, seed: 14)
        let streaks = noise(u, v, cellsX: 10, cellsY: 3, seed: 15)
        var factor = (0.94 + 0.10 * surface) * (1 - 0.14 * max(0, streaks - 0.55))
        if fx < 0.03 || fy < 0.025 { factor = 0.6 }
        // The holes of the formwork in the panel corners.
        if hypot(fx - 0.06, fy - 0.06) < 0.025 || hypot(fx - 0.94, fy - 0.06) < 0.025 { factor *= 0.7 }
        return base * Float(factor)
    }

    /// A curtain wall: four by three panes with dark frames, each pane with a different tone and a glint.
    static func glass(_ base: SIMD3<Float>, _ u: Double, _ v: Double) -> SIMD3<Float> {
        let fx = fraction(u * 4 + 0.3), fy = fraction(v * 3 + 0.4)
        if fx < 0.06 || fy < 0.07 { return SIMD3<Float>(0.30, 0.32, 0.36) }
        let column = Int((u * 4 + 0.3).rounded(.down)) % 4, row = Int((v * 3 + 0.4).rounded(.down)) % 3
        let tone = 0.82 + 0.30 * hash(column, row, 16)
        var colour = base * Float(tone * (0.80 + 0.35 * (1 - fy)))
        if abs((fx + fy) - 0.95) < 0.07 { colour += SIMD3<Float>(repeating: 0.12) }
        return colour
    }
}
