// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Shooting stars in a clear night: now and then a thin streak that runs over the sky ahead of the rider for less than a second.
public enum ShootingStars {
    /// Seconds between two chances for one, and how often there is one.
    static let slot = 38.0, share = 0.7
    /// Distance from the eye (m), inside the stars.
    public static let radius: Float = 119_000

    public struct Streak: Sendable, Equatable {
        /// Its head and its end as directions from the eye, and how bright it is (0 ... 1).
        public var head: SIMD3<Float>, tail: SIMD3<Float>, light: Float
    }

    public static func fall(sunElevation: Double, sky: SkyConditions) -> Bool {
        NightSky.stars(sunElevation: sunElevation) > 0.4 && !sky.hasObjectHaze && sky.cloudCover < 0.7
    }

    /// The number of the slot at a time: the app keeps the direction of the ride from its beginning.
    public static func number(time: Double) -> Int { Int((time / slot).rounded(.down)) }

    /// The streak at a time, if there is one. `ahead`: the direction that the ride looks in (radians, clockwise from north).
    public static func streak(time: Double, ahead: Double) -> Streak? {
        let k = number(time: time)
        var random = DeterministicRandom(seed: DeterministicRandom.seed(k, 3, 1409))
        guard random.unit() < share else { return nil }
        let start = random.range(2, slot - 4), life = random.range(0.55, 1.0), t = (time - Double(k) * slot - start) / life
        guard t > 0, t < 1 else { return nil }
        // It begins 19 to 36 degrees up and up to 11 degrees to the side of the way, and falls at a slant.
        let from = direction(ahead + random.range(-0.2, 0.2), random.range(0.36, 0.6))
        let side = random.unit() < 0.5 ? -1.0 : 1.0, length = random.range(0.18, 0.3)
        let across = simd_normalize(simd_cross(from, SIMD3(0, 1, 0))), down = simd_normalize(simd_cross(from, across)), fall = down.y < 0 ? down : -down
        let slant = random.range(0.25, 1.1), way = across * Float(side * sin(slant)) + fall * Float(cos(slant))
        func at(_ a: Double) -> SIMD3<Float> { from * Float(cos(a)) + way * Float(sin(a)) }
        return Streak(head: at(length * t), tail: at(length * max(t - 0.6, 0)), light: smoothstep(0, 0.15, Float(t)) * smoothstep(1, 0.55, Float(t)))
    }

    private static func direction(_ azimuth: Double, _ up: Double) -> SIMD3<Float> {
        SIMD3(Float(sin(azimuth) * cos(up)), Float(sin(up)), Float(-cos(azimuth) * cos(up)))
    }

    /// Width of a streak at its head as an angle.
    static let width: Float = 0.0036

    /// Where the flat square of 1 x 1 (`mesh`, x along the streak, the head at +0.5) has to lie, seen from the eye.
    public static func place(_ streak: Streak) -> (position: SIMD3<Float>, orientation: simd_quatf, scale: SIMD3<Float>) {
        let head = streak.head * radius, tail = streak.tail * radius, way = head - tail, length = max(simd_length(way), 1), middle = (head + tail) / 2
        let back = simd_normalize(-middle), x = way / length, along = simd_normalize(x - back * simd_dot(x, back))
        return (middle, simd_quatf(simd_float3x3(along, simd_cross(back, along), back)), SIMD3(length, width * radius, 1))
    }

    public static func mesh() -> MeshData {
        var mesh = MeshData()
        mesh.positions = [SIMD3(-0.5, -0.5, 0), SIMD3(0.5, -0.5, 0), SIMD3(0.5, 0.5, 0), SIMD3(-0.5, 0.5, 0)]
        mesh.normals = Array(repeating: SIMD3(0, 0, 1), count: 4)
        mesh.uvs = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)]
        mesh.indices = [0, 1, 2, 0, 2, 3]
        return mesh
    }

    public static let columns = 64, rows = 16
    /// RGBA pixels: bright and wide at the head (the last column), thin and faint at the end.
    public static func pixels() -> [UInt8] {
        var pixels: [UInt8] = []
        for row in 0..<rows {
            let y = abs((Float(row) + 0.5) / Float(rows) * 2 - 1)
            for column in 0..<columns {
                let x = (Float(column) + 0.5) / Float(columns), wide = 0.25 + 0.75 * x
                let alpha = smoothstep(wide, wide * 0.15, y) * x * x * smoothstep(1, 0.96, x)
                pixels += [235, 243, 255, UInt8(min(max(alpha, 0), 1) * 255 + 0.5)]
            }
        }
        return pixels
    }
}
