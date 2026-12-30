// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Sheet lightning: on warm summer nights a storm far away lights up its clouds from within, without thunder and without a flash on the land.
/// Every glow swells and fades; there is no flicker.
public enum SheetLightning {
    /// Seconds between two chances for a glow, and how often there is one: at most three a minute.
    static let slot = 23.0, share = 0.75

    /// High up the nights are not warm: 1 in the valleys, 0 above 2,100 m (height of the rider).
    public static func warmth(altitude: Double) -> Float { smoothstep(2100, 1600, Float(altitude)) }

    /// 0: none now ... 1, before the height counts.
    public static func strength(environment env: LiveEnvironment, precipitation: PrecipitationKind) -> Float {
        guard env.season == .summer, precipitation == .none, env.sky.cloudCover < 0.85, !env.sky.hasObjectHaze else { return 0 }
        return smoothstep(5, 9, Float(-env.sunElevation))
    }

    /// The glow at a time: how strong (0 ... 1) and in which part of the clouds (0 or 1).
    public static func glow(time: Double) -> (light: Float, part: Int) {
        let k = Int((time / slot).rounded(.down))
        var random = DeterministicRandom(seed: DeterministicRandom.seed(k, 9, 733))
        guard random.unit() < share else { return (0, 0) }
        let start = Double(k) * slot + random.range(3, 11), part = random.unit() < 0.5 ? 0 : 1, high = random.range(0.55, 1), echo = random.unit() < 0.4
        func swell(_ t: Double) -> Double { t <= 0 ? 0 : t < 0.2 ? smoothstep(0, 0.2, t) : 1 - smoothstep(0.2, 1.0, t) }
        return (Float(high * max(swell(time - start), echo ? 0.45 * swell(time - start - 0.8) : 0)), part)
    }

    /// The height of the horizon in a direction, seen from a place (degrees); `nil` while the land there is not known.
    public static func horizon(azimuth: Double, east: Double, north: Double, eye: Double, heightAt: (Double, Double) -> Double?) -> Double? {
        let a = azimuth * .pi / 180
        var highest = -1.0
        for far in [600.0, 1200, 2000, 3000, 4500, 6500, 9000, 12_000, 16_000, 20_000] {
            guard let h = heightAt(east + sin(a) * far, north + cos(a) * far) else { return nil }
            highest = max(highest, atan2(h - eye, far) * 180 / .pi)
        }
        return highest
    }

    /// Where the storm stands: ahead of the rider, where the horizon is low, and not below the night-shining clouds (`avoid`).
    public static func place(ahead: Double, avoid: Double?, horizon: (Double) -> Double?) -> (azimuth: Double, horizon: Double)? {
        var best: (azimuth: Double, horizon: Double, cost: Double)?
        for step in -6...6 {
            let azimuth = ahead + Double(step) * 20
            var worst = -1.0
            for side in [-16.0, 0, 16] { guard let h = horizon(azimuth + side) else { return nil }; worst = max(worst, h) }
            let cost = worst + abs(Double(step)) * 1.2 + (avoid.map { abs(SkyPatch.turn(from: $0, to: azimuth)) < 85 } == true ? 100 : 0)
            if cost < best?.cost ?? .infinity { best = (azimuth, worst, cost) }
        }
        return best.map { ($0.azimuth, $0.horizon) }
    }

    /// `horizon`: the storm is drawn so high that its towers look over the hills (in a deep valley only its glow does).
    public static func patch(azimuth: Double, horizon: Double) -> SkyPatch {
        SkyPatch(azimuth: azimuth, halfWidth: 38, low: -4, high: min(max(horizon, 1), 9) + 19)
    }

    /// The upper edge of the bank (degrees) at a turn from its middle: towers with round heads, low at the sides.
    static func top(aside: Double, horizon: Double) -> Double {
        let towers = smoothstep(0.35, 0.7, ValueNoise.fbm(aside * 0.075 + 40, 2.5, octaves: 2, seed: 92)), heads = abs(ValueNoise.fbm(aside * 0.34 + 9, 7.5, octaves: 2, seed: 93) - 0.5)
        return (min(max(horizon, 1), 9) + 1.6 + 4.4 * towers - 2.4 * heads) * smoothstep(38, 17, abs(aside))
    }

    public static let width = 512, height = 256
    /// How much cloud there is at a place of the bank (0 ... 1).
    static func cloud(aside: Double, elevation e: Double, horizon: Double) -> Float {
        let lumps = 1.5 * (ValueNoise.fbm(aside * 0.45, e * 0.8, octaves: 3, seed: 91) - 0.5), top = top(aside: aside, horizon: horizon) + lumps
        return smoothstep(Float(top) + 0.25, Float(top) - 0.7, Float(e)) * smoothstep(37, 25, Float(abs(aside))) * smoothstep(-3.8, -1.5, Float(e))
    }

    /// The dark bank that stands there all the time.
    public static func bankPixels(environment env: LiveEnvironment, patch: SkyPatch, horizon: Double, strength: Float) -> [UInt8] {
        let sky = SkyBaker.horizonColor(sunElevation: env.sunElevation, sky: env.sky), grey = (sky.x + sky.y + sky.z) / 3, colour = mix(sky, SIMD3(repeating: grey), 0.35) * 0.62
        return patch.pixels(width: width, height: height) { aside, e in (colour, 0.92 * strength * cloud(aside: aside, elevation: e, horizon: horizon)) }
    }

    /// The light in one part of the clouds: brightest within, the towers in front of it stay darker; a breath of it in the air above.
    public static func glowPixels(part: Int, patch: SkyPatch, horizon: Double, strength: Float) -> [UInt8] {
        let middle = part == 0 ? -9.0 : 8.0, base = min(max(horizon, 1), 9)
        return patch.pixels(width: width, height: height) { aside, e in
            let x = (aside - middle) / 11, y = (e - base - 2) / 4.5, near = Float(exp(-(x * x + y * y))), wide = Float(exp(-(x * x + y * y) / 3.2))
            let cloud = cloud(aside: aside, elevation: e, horizon: horizon), folds = Float(ValueNoise.fbm(aside * 0.3 + 60, e * 0.5, octaves: 4, seed: 94))
            let sides = smoothstep(37, 26, Float(abs(aside))) * smoothstep(Float(patch.high), Float(patch.high) - 5, Float(e)) * smoothstep(-3.8, -1.5, Float(e))
            let light = cloud * (near * (0.22 + 1.0 * smoothstep(0.3, 0.74, folds)) + 0.12 * wide) + (1 - cloud) * 0.13 * wide
            return (mix(SIMD3(0.66, 0.64, 0.95), SIMD3(0.98, 0.9, 0.88), min(near * cloud, 1) * smoothstep(0.4, 0.75, folds)), light * sides * strength * 0.68)
        }
    }
}
