// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Night-shining clouds: ice at 82 km, so high that the sun still reaches it when it is far below the horizon. On clear summer nights they stand
/// low in the direction in which the sun is hidden: fine ripples and veils in silvery blue.
public enum NightShiningClouds {
    /// How bright they are for a height of the sun: seen from 6 to 16 degrees below the horizon.
    static func hour(sunElevation: Double) -> Float { smoothstep(5.5, 8, Float(-sunElevation)) * smoothstep(16.5, 13.5, Float(-sunElevation)) }

    /// 0: none now ... 1. Only between 43 and 70 degrees of latitude (in the north as in the south): nearer to the equator they are not seen, further away the nights are too bright.
    public static func strength(environment env: LiveEnvironment, precipitation: PrecipitationKind) -> Float {
        guard env.season == .summer, precipitation == .none, env.sky.cloudCover < 0.3, !env.sky.hasObjectHaze, (43...70).contains(abs(env.latitude)) else { return 0 }
        return hour(sunElevation: env.sunElevation)
    }

    /// Where they stand: around north (in the southern hemisphere south), drawn towards the hidden sun.
    public static func patch(environment env: LiveEnvironment) -> SkyPatch {
        let pole = env.latitude < 0 ? 180.0 : 0, aside = SkyPatch.turn(from: pole, to: env.sunAzimuth)
        return SkyPatch(azimuth: pole + min(max(aside * 0.7, -40), 40), halfWidth: 72, low: -3, high: 34)
    }

    /// Veils, and the ripples in front of them: two pictures that drift with different speeds, so the pattern never stands still.
    public enum Layer: Int, CaseIterable, Sendable { case veil, ripples }

    /// How far a layer has drifted (a turn about the upright axis, radians). It goes to and fro within a few degrees, or they would walk out of the north during a long ride.
    public static func drift(_ layer: Layer, time: Double) -> Float {
        Float(layer == .veil ? 0.07 * sin(time * 2 * .pi / 2900) : 0.11 * sin(time * 2 * .pi / 3700 + 0.6))
    }

    /// The height (degrees) up to which the sun lights them: it sinks with the sun.
    static func top(sunElevation: Double) -> Double { min(max(30 - 2.3 * (-sunElevation - 6), 9), 28) }

    public static let width = 1536, height = 384
    public static func pixels(_ layer: Layer, environment env: LiveEnvironment, strength: Float) -> [UInt8] {
        let patch = patch(environment: env), top = top(sunElevation: env.sunElevation)
        return patch.pixels(width: width, height: height) { aside, e in
            let blue = SIMD3<Float>(0.5, 0.72, 0.95)
            guard e > 0, e < top + 6 else { return (blue, 0) }
            // The place in the layer up there: far away and narrow at the horizon.
            let a = aside * .pi / 180, far = 1 / (sin(e * .pi / 180) + 0.09), x = sin(a) * far, y = cos(a) * far
            let ragged = 5 * (ValueNoise.fbm(x * 0.8, y * 0.5, octaves: 3, seed: 81) - 0.5)
            var edge = smoothstep(0.5, 10, Float(e)) * smoothstep(Float(top + ragged), Float(top + ragged) - 9, Float(e)) * smoothstep(70, 38, Float(abs(aside)))
            guard edge > 0.003 else { return (blue, 0) }
            edge *= strength * 0.9
            let bent = 0.5 * ValueNoise.fbm(x * 0.9 + 7, y * 0.9, octaves: 3, seed: 82), patches = Float(ValueNoise.fbm(x * 0.5 + 20, y * 0.42 + 3, octaves: 3, seed: 83))
            var light: Float
            switch layer {
            case .veil:
                // Long streaks, and wide waves across them.
                let streak = Float(ValueNoise.fbm(x * 0.55 + bent * 2, (y + 0.35 * x) * 2.6, octaves: 4, seed: 84)), wave = 0.5 + 0.5 * Float(sin((y * 0.8 + x * 0.6 + bent * 2.2) * 2 * .pi / 1.5))
                light = smoothstep(0.32, 0.72, patches * 0.45 + streak * 0.55) * (0.45 + 0.55 * wave) * 0.62
            case .ripples:
                // Fine billows, close together, in some places only.
                let wave = 0.5 + 0.5 * Float(sin((y * 0.55 - x * 0.83 + bent) * 2 * .pi / 0.27)), cross = Float(ValueNoise.fbm(x * 2.2, y * 2.2, octaves: 2, seed: 85))
                light = pow(wave, 1.6) * smoothstep(0.38, 0.56, patches) * (0.4 + 0.8 * cross) * 0.7
            }
            light *= edge
            // Whiter where it is dense, a touch of gold near the horizon.
            let colour = mix(blue, SIMD3(0.88, 0.95, 1), min(light * 1.6, 1))
            return (mix(SIMD3(0.92, 0.86, 0.74), colour, 0.55 + 0.45 * smoothstep(2, 9, Float(e))), light)
        }
    }
}
