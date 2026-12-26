// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Falling rain or snow. The scene draws it as a small block of streaks or flakes that repeats in all directions (a tile), so a few
/// copies around the rider fill the air without any particle system.
public enum PrecipitationKind: String, Sendable, CaseIterable {
    case none, rain, snow

    /// Fall speed in metres per second.
    public var fallSpeed: Float {
        switch self {
        case .none: return 0
        case .rain: return 9
        case .snow: return 1.3
        }
    }

    /// How many streaks or flakes one tile holds.
    public var particleCount: Int {
        switch self {
        case .none: return 0
        case .rain: return 650
        case .snow: return 1000
        }
    }

    /// Width and height of one streak or flake in metres.
    public var particleSize: SIMD2<Float> {
        switch self {
        case .none: return SIMD2(0, 0)
        case .rain: return SIMD2(0.012, 0.5)
        case .snow: return SIMD2(0.032, 0.032)
        }
    }

    /// Colour (0 ... 1) and opacity of the particles.
    public var colour: SIMD3<Float> { self == .snow ? SIMD3(1, 1, 1) : SIMD3(0.78, 0.82, 0.9) }
    public var opacity: Float {
        switch self {
        case .none: return 0
        case .rain: return 0.4
        case .snow: return 0.8
        }
    }

    /// How the road looks: wet asphalt is darker and bluer, snowfall whitens it. `amount` is the share of the colour mixed in.
    public var roadTint: (colour: SIMD3<Float>, amount: Float) {
        switch self {
        case .none: return (SIMD3(0, 0, 0), 0)
        case .rain: return (SIMD3(0.10, 0.11, 0.14), 0.35)
        case .snow: return (SIMD3(0.93, 0.95, 0.98), 0.3)
        }
    }

    /// Sideways sway of snow in metres (flakes drift; rain falls straight).
    public var sway: Float { self == .snow ? 0.4 : 0 }
}

public enum PrecipitationMesh {
    /// The tile is a block of `tileSize` x `tileHeight` x `tileSize` metres; the pattern repeats with these periods.
    public static let tileSize: Float = 16
    public static let tileHeight: Float = 10

    /// All streaks or flakes of one tile: each is two crossed upright quads (visible from every side), inside the block
    /// (x and z in 0 ... tileSize, y in 0 ... tileHeight). Positions come from the seed only, so a tile always looks the same.
    public static func build(kind: PrecipitationKind, seed: UInt64 = 11) -> MeshData {
        var mesh = MeshData()
        guard kind != .none else { return mesh }
        var random = DeterministicRandom(seed: seed)
        let size = kind.particleSize
        let halfWidth = size.x / 2
        for _ in 0..<kind.particleCount {
            let x = Float(random.unit()) * tileSize
            let z = Float(random.unit()) * tileSize
            let y = Float(random.unit()) * max(tileHeight - size.y, 0)
            for turn in 0..<2 {
                let dx: Float = turn == 0 ? halfWidth : 0
                let dz: Float = turn == 0 ? 0 : halfWidth
                let base = UInt32(mesh.positions.count)
                mesh.positions += [
                    SIMD3(x - dx, y, z - dz), SIMD3(x + dx, y, z + dz),
                    SIMD3(x + dx, y + size.y, z + dz), SIMD3(x - dx, y + size.y, z - dz)
                ]
                mesh.uvs += [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)]
                mesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
            }
        }
        return mesh
    }

    /// Where the tiles go. The tiles lie on a world grid (so that they stand still while the rider passes) and the whole block of
    /// 2 x 3 x 2 tiles (32 x 30 x 32 m) is shifted down with time, which makes the particles fall. Returns the corner of each tile in scene coordinates.
    /// The rider is always at least half a tile from the edge of the block.
    public static func tileOrigins(camera: SIMD3<Float>, time: Double, fallSpeed: Float, sway: Float = 0) -> [SIMD3<Float>] {
        let size = tileSize, height = tileHeight
        let fall = Float((Double(fallSpeed) * time).truncatingRemainder(dividingBy: Double(height)))
        let swayX = sway * Float(sin(time * 0.7)), swayZ = sway * Float(cos(time * 0.5))
        let firstX = floor((camera.x - size / 2) / size) * size
        let firstZ = floor((camera.z - size / 2) / size) * size
        let firstY = floor((camera.y - height / 2) / height) * height - fall
        var origins: [SIMD3<Float>] = []
        for ix in 0..<2 {
            for iy in 0..<3 {
                for iz in 0..<2 {
                    origins.append(SIMD3(firstX + Float(ix) * size + swayX, firstY + Float(iy) * height, firstZ + Float(iz) * size + swayZ))
                }
            }
        }
        return origins
    }
}
