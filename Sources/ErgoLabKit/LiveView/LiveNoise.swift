// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// A small deterministic random generator (SplitMix64): the same seed always gives the same numbers, so a place always
/// gets the same trees.
public struct DeterministicRandom: Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    /// A seed from two integers (grid cell, route position) and a base seed.
    public static func seed(_ a: Int, _ b: Int, _ base: UInt64) -> UInt64 {
        var h = base &* 0x9E37_79B9_7F4A_7C15
        h ^= UInt64(bitPattern: Int64(a)) &* 0xBF58_476D_1CE4_E5B9
        h = (h << 27) | (h >> 37)
        h ^= UInt64(bitPattern: Int64(b)) &* 0x94D0_49BB_1331_11EB
        return h
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A number in 0 ..< 1.
    public mutating func unit() -> Double { Double(next() >> 11) / 9_007_199_254_740_992.0 }

    public mutating func range(_ low: Double, _ high: Double) -> Double { low + (high - low) * unit() }
}

/// Smooth value noise in 0 ... 1.
public enum ValueNoise {
    private static func lattice(_ x: Int, _ y: Int, _ seed: UInt64) -> Double {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(x, y, seed))
        return random.unit()
    }

    public static func noise(_ x: Double, _ y: Double, seed: UInt64 = 1) -> Double {
        let ix = Int(x.rounded(.down)), iy = Int(y.rounded(.down))
        let fx = x - Double(ix), fy = y - Double(iy)
        let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
        let a = lattice(ix, iy, seed), b = lattice(ix + 1, iy, seed)
        let c = lattice(ix, iy + 1, seed), d = lattice(ix + 1, iy + 1, seed)
        return (a * (1 - sx) + b * sx) * (1 - sy) + (c * (1 - sx) + d * sx) * sy
    }

    /// Several layers of noise, each at twice the frequency and half the strength; the result stays in 0 ... 1.
    public static func fbm(_ x: Double, _ y: Double, octaves: Int = 3, seed: UInt64 = 1) -> Double {
        var sum = 0.0, amplitude = 0.5, total = 0.0, frequency = 1.0
        for octave in 0..<max(octaves, 1) {
            sum += amplitude * noise(x * frequency, y * frequency, seed: seed &+ UInt64(octave))
            total += amplitude
            amplitude /= 2
            frequency *= 2
        }
        return sum / total
    }
}

func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
    guard edge1 != edge0 else { return x < edge0 ? 0 : 1 }
    let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
    return t * t * (3 - 2 * t)
}

func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
    guard edge1 != edge0 else { return x < edge0 ? 0 : 1 }
    let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
    return t * t * (3 - 2 * t)
}
