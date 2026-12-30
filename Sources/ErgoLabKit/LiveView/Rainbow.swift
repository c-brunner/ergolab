// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A rainbow opposite the sun while it rains and the sun shines ("Showers"): the bright bow 42 degrees around the point opposite the sun, red outside, and
/// a faint second one around it with the colours the other way round. It stands `distance` metres from the eye and moves with it, as a real one does, so
/// near hills hide it.
public enum Rainbow {
    public static let distance: Float = 2500
    /// The inner and the outer edge of the two bows (degrees from the point opposite the sun).
    static let bows: [(inner: Float, outer: Float, strength: Float)] = [(39.6, 43.2, 1), (49.8, 54.6, 0.32)]

    /// 0 ... 1: none without rain or sun, none when the sun is so high that the bow lies below the horizon.
    public static func strength(sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Float {
        guard precipitation == .rain, sky.sunVisibility > 0.5, !sky.hasObjectHaze else { return 0 }
        return smoothstep(0, 4, Float(sunElevation)) * smoothstep(41, 36, Float(sunElevation))
    }

    /// The two bows around the eye. uv: across the bow (0 inside, 1 outside), and how strong it is there (0 below the horizon).
    public static func mesh(sun: SIMD3<Float>) -> MeshData {
        let away = -simd_normalize(sun), side = simd_normalize(simd_cross(away, SIMD3<Float>(0, 1, 0))), up = simd_cross(side, away), steps = 120
        var mesh = MeshData()
        for (number, bow) in bows.enumerated() {
            let base = UInt32(mesh.positions.count)
            for i in 0...steps {
                let around = Float(i) / Float(steps) * 2 * .pi, out = side * cos(around) + up * sin(around)
                for edge in 0...1 {
                    let angle = (edge == 0 ? bow.inner : bow.outer) * .pi / 180, d = away * cos(angle) + out * sin(angle)
                    mesh.positions.append(d * distance)
                    mesh.normals.append(-d)
                    mesh.uvs.append(SIMD2(Float(number == 0 ? edge : 1 - edge), smoothstep(-0.035, 0.05, d.y) * bow.strength * 0.96 + 0.02))
                }
            }
            for i in 0..<UInt32(steps) {
                let a = base + 2 * i
                mesh.indices += [a, a + 1, a + 2, a + 2, a + 1, a + 3]
            }
        }
        return mesh
    }

    public static let width = 64, height = 16
    /// RGBA pixels: the colours across the bow, stronger towards the last row (which the materials take for v = 0, so the rows are written from the top).
    public static func pixels(strength: Float) -> [UInt8] {
        let colours: [SIMD3<Float>] = [SIMD3(0.52, 0.3, 0.85), SIMD3(0.25, 0.4, 0.95), SIMD3(0.2, 0.75, 0.6), SIMD3(0.45, 0.88, 0.3), SIMD3(1, 0.92, 0.3), SIMD3(1, 0.6, 0.22), SIMD3(0.98, 0.26, 0.2)]
        var pixels: [UInt8] = []
        for row in 0..<height {
            let share = 1 - Float(row) / Float(height - 1)
            for column in 0..<width {
                let u = Float(column) / Float(width - 1), place = min(max((u - 0.14) / 0.72, 0), 1) * Float(colours.count - 1), k = min(Int(place), colours.count - 2)
                let colour = colours[k] + (colours[k + 1] - colours[k]) * (place - Float(k)), soft = smoothstep(0, 0.32, u) * smoothstep(1, 0.8, u)
                for v in [colour.x, colour.y, colour.z, soft * share * strength * 0.5] { pixels.append(UInt8(min(max(v, 0), 1) * 255 + 0.5)) }
            }
        }
        return pixels
    }
}
