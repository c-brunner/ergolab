// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The white water behind the boats of a lake: two lines that open behind the bow and a streak between them. It lies flat on the water and bends with
/// the circle that the boat goes round (`LakeBoats`), so it only has to be turned about the middle of that circle.
public enum BoatWake {
    /// Metres of it behind the boat, how far the lines are apart at the end (from the middle), and metres above the water. (The glitter lies 0.05 m
    /// above it: the wake is over it.)
    static func length(_ kind: LakeBoats.Kind) -> Float { kind == .sailing ? 34 : 12 }
    static func spread(_ kind: LakeBoats.Kind) -> Float { kind == .sailing ? 5.5 : 2.2 }
    public static let lift: Float = 0.09

    /// Seen from the middle of the circle, with the boat at angle 0 (+x). uv: across, and along (1 at the boat).
    public static func mesh(_ boat: LakeBoats.Boat) -> MeshData {
        var mesh = MeshData()
        let steps = 16, length = length(boat.kind), side: Float = boat.turn < 0 ? -1 : 1, bow: Float = boat.kind == .sailing ? 2.6 : 1.5
        for i in 0...steps {
            let t = Float(i) / Float(steps), angle = side * (bow - length * t) / boat.radius, half = 0.35 + (spread(boat.kind) - 0.35) * t
            for x in [Float(-1), 1] {
                let r = boat.radius + x * half
                mesh.positions.append(SIMD3(cos(angle) * r, 0, sin(angle) * r))
                mesh.normals.append(SIMD3(0, 1, 0))
                mesh.uvs.append(SIMD2(x * 0.48 + 0.5, 0.98 - 0.96 * t))
            }
        }
        for i in 0..<UInt32(steps) { mesh.indices += [2 * i, 2 * i + 1, 2 * i + 2, 2 * i + 2, 2 * i + 1, 2 * i + 3] }
        return mesh
    }

    /// The turn about the middle of the circle at a time: that of the boat (`LakeBoats.pose`).
    public static func turn(_ boat: LakeBoats.Boat, time: Double) -> simd_quatf {
        simd_quatf(angle: -(boat.start + boat.turn * Float(time.truncatingRemainder(dividingBy: 36_000))), axis: [0, 1, 0])
    }

    public static let columns = 64, rows = 64
    /// RGBA pixels, `light`: how bright white is at this hour (sRGB).
    public static func pixels(light: Float) -> [UInt8] {
        let white = UInt8(min(max(light * 0.96, 0), 1) * 255 + 0.5)
        var pixels: [UInt8] = []
        for row in 0..<rows {
            let t = Float(row) / Float(rows - 1)              // (row 0: v = 1, at the boat)
            for column in 0..<columns {
                let x = abs((Float(column) + 0.5) / Float(columns) * 2 - 1), rough = Float(ValueNoise.fbm(Double(column) / 5, Double(row) / 3, octaves: 3, seed: 91))
                let line = smoothstep(0.34, 0.06, abs(x - 0.8)), middle = smoothstep(0.42, 0.05, x) * smoothstep(0.75, 0.1, t) * 0.7
                let alpha = max(line, middle) * smoothstep(0.25, 0.65, rough + 0.2 * (1 - t)) * pow(1 - t, 1.3) * smoothstep(0, 0.05, t) * 0.75
                pixels += [white, white, white, UInt8(min(max(alpha, 0), 1) * 255 + 0.5)]
            }
        }
        return pixels
    }
}
