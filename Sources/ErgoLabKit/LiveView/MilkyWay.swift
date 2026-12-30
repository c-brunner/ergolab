// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The band of the Milky Way: a soft glow in the picture of the sky and many faint stars along it, with darker clouds in its middle. Made up like the
/// other stars: it stands steeply over the land, away from the moon.
public enum MilkyWay {
    /// The axis that the band runs round (x east, y up, z south).
    static let axis = simd_normalize(SIMD3<Float>(0.78, 0.36, -0.5))
    static let stars = 3800
    /// Half the width of the band (radians).
    static let width: Float = 0.13

    /// The light of the band in a direction, 0 ... 1. Brighter towards one side of the sky, with dark clouds along the middle.
    static func light(_ direction: SIMD3<Float>) -> Float {
        let off = asin(min(max(simd_dot(direction, axis), -1), 1))
        guard abs(off) < width * 3 else { return 0 }
        let (x, y) = place(direction)
        let clumps = Float(ValueNoise.fbm(Double(x) * 5, Double(y) * 9, octaves: 4, seed: 91)), dark = Float(ValueNoise.fbm(Double(x) * 4 + 7, Double(y) * 14, octaves: 4, seed: 92))
        let band = exp(-pow(off / width, 2)), rift = 1 - 0.75 * exp(-pow((off - 0.02) / (width * 0.4), 2)) * smoothstep(0.42, 0.62, dark)
        return band * rift * (0.45 + 0.75 * clumps) * (0.65 + 0.35 * cos(x - 0.6)) * smoothstep(0.02, 0.3, direction.y)
    }
    /// Along the band and across it (radians). (The place along it is a point on a circle in the noise, so that there is no seam.)
    private static func place(_ direction: SIMD3<Float>) -> (Float, Float) {
        let a = simd_normalize(simd_cross(axis, SIMD3(0, 1, 0))), b = simd_cross(axis, a)
        return (atan2(simd_dot(direction, b), simd_dot(direction, a)), asin(min(max(simd_dot(direction, axis), -1), 1)))
    }
    /// What it adds to the colour of the sky. `share`: how many of the stars are out.
    static func glow(_ direction: SIMD3<Float>, share: Float) -> SIMD3<Float> { SIMD3<Float>(0.29, 0.3, 0.35) * light(direction) * share }

    /// Directions of the faint stars along the band, above the horizon.
    static func places() -> [SIMD3<Float>] {
        var random = DeterministicRandom(seed: 9_106), found: [SIMD3<Float>] = []
        let a = simd_normalize(simd_cross(axis, SIMD3(0, 1, 0))), b = simd_cross(axis, a)
        while found.count < stars {
            let t = Float(random.unit()) * 2 * .pi, off = Float(random.unit() + random.unit() + random.unit() - 1.5) * width * 1.7, keep = Float(random.unit())
            let direction = (a * cos(t) + b * sin(t)) * cos(off) + axis * sin(off)
            if direction.y > 0.03, keep < light(direction) * 1.6 + 0.05 { found.append(direction) }
        }
        return found
    }
}
