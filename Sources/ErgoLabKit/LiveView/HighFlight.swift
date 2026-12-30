// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Airliners high above the land that draw a condensation trail. The flights are made up; the aircraft carry no names or colours of an airline.
public enum HighFlight {
    /// Metres above the eye, metres a second, seconds between two flights, metres flown in sight, seconds
    /// in which one appears and vanishes.
    public static let height: Float = 9800, speed = 235.0, spacing = 170.0, length = 100_000.0, fading = 45.0
    /// Metres of the trail, and its width at the aircraft and at its end.
    public static let trail: Float = 17_000, narrow: Float = 28, wide: Float = 210

    public struct Flight: Sendable, Equatable {
        public var number: Int
        /// Where it is, seen from the eye, and which way it flies (a turn about the upright axis; the meshes fly along -z).
        public var position: SIMD3<Float>, turn: Float
        /// 0 ... 1: it comes out of the haze and goes into it again.
        public var clear: Float
    }

    public static func flies(sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Bool {
        sunElevation > -5 && sky.cloudCover < 0.85 && !sky.hasObjectHaze
    }

    /// The flights in sight at a time.
    public static func flights(time: Double) -> [Flight] {
        let last = Int((time / spacing).rounded(.down)), seconds = length / speed
        return (last - Int(seconds / spacing) - 1 ... last).compactMap { k in
            let age = time - Double(k) * spacing
            guard age >= 0, age < seconds else { return nil }
            var random = DeterministicRandom(seed: DeterministicRandom.seed(k, 7, 977))
            let turn = Float(random.range(0, 2 * .pi)), aside = Float(random.range(-14_000, 14_000)), along = Float(age * speed - length / 2)
            let way = SIMD3<Float>(-sin(turn), 0, -cos(turn)), right = SIMD3<Float>(cos(turn), 0, -sin(turn))
            return Flight(number: k, position: way * along + right * aside + SIMD3(0, height + Float(random.range(-900, 900)), 0), turn: turn,
                          clear: smoothstep(0, Float(fading), Float(age)) * smoothstep(0, Float(fading), Float(seconds - age)))
        }
    }

    /// The trail behind an aircraft at the origin, flat in the air. uv: across, and along (1 at the aircraft).
    public static func trailMesh() -> MeshData {
        var mesh = MeshData()
        let steps = 24
        for i in 0...steps {
            let t = Float(i) / Float(steps), half = (narrow + (wide - narrow) * t.squareRoot()) / 2, z = 90 + trail * t
            for x in [Float(-1), 1] {
                mesh.positions.append(SIMD3(x * half, 0, z)); mesh.normals.append(SIMD3(0, -1, 0)); mesh.uvs.append(SIMD2(x * 0.47 + 0.5, 0.98 - 0.96 * t))
            }
        }
        for i in 0..<UInt32(steps) { mesh.indices += [2 * i, 2 * i + 1, 2 * i + 2, 2 * i + 2, 2 * i + 1, 2 * i + 3] }
        return mesh
    }

    /// An airliner from below: body, wings that point back, tail.
    public static func aircraftMesh() -> MeshData {
        var mesh = MeshData()
        let uv = SIMD2<Float>(0.5, 0.5), above = SIMD3<Float>(0, 50, 0)
        mesh.addFlatQuad(SIMD3(-3, 0, -28), SIMD3(3, 0, -28), SIMD3(3, 0, 26), SIMD3(-3, 0, 26), uv: uv, awayFrom: above)
        mesh.addFlatTriangle(SIMD3(-3, 0, -28), SIMD3(3, 0, -28), SIMD3(0, 0, -36), uv: uv, awayFrom: above)
        for x in [Float(-1), 1] {
            mesh.addFlatQuad(SIMD3(3 * x, 0, -8), SIMD3(31 * x, 0, 12), SIMD3(31 * x, 0, 16), SIMD3(3 * x, 0, 6), uv: uv, awayFrom: above)
            mesh.addFlatQuad(SIMD3(2 * x, 0, 20), SIMD3(11 * x, 0, 27), SIMD3(11 * x, 0, 30), SIMD3(2 * x, 0, 27), uv: uv, awayFrom: above)
        }
        return mesh
    }

    public static let width = 32, rows = 64
    /// RGBA pixels of the trail in a colour (sRGB numbers): two lines that run into one, thinner towards the end.
    public static func pixels(colour: SIMD3<Float>) -> [UInt8] {
        var pixels: [UInt8] = []
        for row in 0..<rows {
            let t = Float(row) / Float(rows - 1), two = smoothstep(0.12, 0.03, t)          // (row 0: v = 1, at the aircraft)
            for column in 0..<width {
                let x = abs(Float(column) / Float(width - 1) * 2 - 1), one = smoothstep(1, 0.1, x), pair = smoothstep(0.4, 0.12, abs(x - 0.5))
                let alpha = (one + (pair - one) * two) * smoothstep(1, 0.35, t) * 0.85
                for v in [colour.x, colour.y, colour.z, alpha] { pixels.append(UInt8(min(max(v, 0), 1) * 255 + 0.5)) }
            }
        }
        return pixels
    }
}
