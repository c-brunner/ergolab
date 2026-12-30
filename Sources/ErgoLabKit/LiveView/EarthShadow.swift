// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The shadow of the earth in the air, opposite the sun just before it rises and after it has set: a dull blue-grey band that climbs from the horizon,
/// and above it a pink one, where the air still has the last sunlight (the Belt of Venus).
public enum EarthShadow {
    /// From a sun just above the horizon until it is 7 degrees below.
    static func hour(sunElevation: Double) -> Float { smoothstep(1.5, -0.8, Float(sunElevation)) * smoothstep(-7, -4.4, Float(sunElevation)) }

    /// 0: none now ... 1. Clouds and thick air take it away.
    public static func strength(environment env: LiveEnvironment, precipitation: PrecipitationKind) -> Float {
        guard precipitation == .none, env.sky.cloudCover < 0.3, !env.sky.hasObjectHaze else { return 0 }
        return hour(sunElevation: env.sunElevation) * (1 - Float(env.sky.cloudCover))
    }

    /// Height of the upper edge of the shadow opposite the sun (degrees): it climbs faster than the sun sinks.
    static func edge(sunElevation: Double) -> Double { max(0.6 - sunElevation * 1.9, 0) }

    public static func patch(environment env: LiveEnvironment) -> SkyPatch { SkyPatch(azimuth: env.sunAzimuth + 180, halfWidth: 110, low: -7, high: 36) }

    public static let width = 256, height = 256
    public static func pixels(environment env: LiveEnvironment, strength: Float) -> [UInt8] {
        let horizon = SkyBaker.horizonColor(sunElevation: env.sunElevation, sky: env.sky), light = (horizon.x + horizon.y + horizon.z) / 3
        let dull = SIMD3<Float>(0.70, 0.83, 1.12) * (light * 0.86), pink = SIMD3<Float>(1.34, 0.93, 1.05) * (light * 1.12), edge = edge(sunElevation: env.sunElevation)
        return patch(environment: env).pixels(width: width, height: height) { aside, e in
            // Both bands bend down to the horizon at the sides.
            let bend = max(cos(aside * .pi / 180), 0), shadowTop = Float(edge * bend), sides = smoothstep(104, 40, Float(abs(aside))), h = Float(e)
            let shadow = smoothstep(shadowTop + 2.6, shadowTop - 1.6, h), belt = smoothstep(shadowTop - 1.5, shadowTop + 4, h) * smoothstep(shadowTop + 17, shadowTop + 5, h)
            let a = shadow * 0.64, b = belt * 0.62 * (1 - shadow), all = a + b
            // (Below the horizon, seen from high roads, it fades out.)
            return (all > 0.001 ? (dull * a + pink * b) / all : pink, all * sides * strength * smoothstep(-6.5, -2, h))
        }
    }
}
