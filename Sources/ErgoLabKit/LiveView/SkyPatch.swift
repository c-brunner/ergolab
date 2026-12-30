// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A piece of the inside of the sky for soft things that are wide: between two directions of the compass and two heights, with a picture on it.
/// It is curved like the sky, so nothing bends or shifts at its sides.
public struct SkyPatch: Sendable, Equatable {
    /// The middle (degrees clockwise from north), how far it reaches to each side, and from which height to which (degrees).
    public var azimuth: Double, halfWidth: Double, low: Double, high: Double

    /// Distance from the eye (m): in front of the stars, the moon and the clouds' dome, which is drawn later all the same (`ModelSortGroup`).
    public static let radius: Float = 118_000

    /// Unit vector (x east, y up, z south) of a direction in degrees.
    public static func direction(azimuth: Double, elevation: Double) -> SIMD3<Float> {
        let a = azimuth * .pi / 180, e = elevation * .pi / 180
        return SIMD3(Float(sin(a) * cos(e)), Float(sin(e)), Float(-cos(a) * cos(e)))
    }

    /// The way from one direction of the compass to another (-180 ... 180 degrees).
    public static func turn(from: Double, to: Double) -> Double {
        let d = (to - from).truncatingRemainder(dividingBy: 360)
        return d > 180 ? d - 360 : d < -180 ? d + 360 : d
    }

    /// The direction of its middle at a height (degrees).
    public func middle(elevation: Double) -> SIMD3<Float> { Self.direction(azimuth: azimuth, elevation: elevation) }

    /// uv: x from left to right, y from below to above.
    public func mesh(columns: Int = 40, rows: Int = 12) -> MeshData {
        var mesh = MeshData()
        for j in 0...rows {
            for i in 0...columns {
                let u = Double(i) / Double(columns), v = Double(j) / Double(rows), d = Self.direction(azimuth: azimuth + (2 * u - 1) * halfWidth, elevation: low + (high - low) * v)
                mesh.positions.append(d * Self.radius); mesh.normals.append(-d); mesh.uvs.append(SIMD2(Float(u), Float(v)))
            }
        }
        let wide = UInt32(columns + 1)
        for j in 0..<UInt32(rows) { for i in 0..<UInt32(columns) { let a = j * wide + i; mesh.indices += [a, a + 1, a + wide + 1, a, a + wide + 1, a + wide] } }
        return mesh
    }

    /// RGBA pixels, the highest row first. `look`: colour (sRGB numbers) and cover for a turn from the middle (degrees) and a height (degrees).
    /// A little grain is put into the cover, or faint slopes show steps on a dark sky.
    public func pixels(width: Int, height: Int, look: (_ aside: Double, _ elevation: Double) -> (colour: SIMD3<Float>, cover: Float)) -> [UInt8] {
        var pixels: [UInt8] = [], random = DeterministicRandom(seed: 4_711)
        pixels.reserveCapacity(width * height * 4)
        for row in 0..<height {
            let e = high - (high - low) * (Double(row) + 0.5) / Double(height)
            for column in 0..<width {
                let one = look(((Double(column) + 0.5) / Double(width) * 2 - 1) * halfWidth, e), edge = row == 0 || row == height - 1 || column == 0 || column == width - 1
                pixels += bytes(simd_clamp(one.colour, .zero, SIMD3(repeating: 1))).prefix(3)
                let cover = min(max(one.cover, 0), 1) * 255
                pixels.append(edge || cover < 0.02 ? 0 : UInt8(min(cover + Float(random.unit()), 255)))
            }
        }
        return pixels
    }
}
