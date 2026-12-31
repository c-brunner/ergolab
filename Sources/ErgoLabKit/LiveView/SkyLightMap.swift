// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The light that comes to a thing from all around, for lit surfaces: the sky of `SkyBaker` above and what the ground throws back below, as a full equirectangular
/// picture in linear light with values far above 1 (half floats). The disc of the sun is not in it: the directional light is the sun already.
public struct SkyLightMap: Sendable {
    public let width: Int, height: Int
    /// RGBA, linear, the zenith in the first row. RealityKit looks north in the middle of the picture: the columns run from south over west, north and east.
    public let pixels: [Float16]

    /// The faces of houses and trees that a rider sees, and how much each of them counts: walls and slopes to eight sides, and what is level.
    static let faces: [(normal: SIMD3<Float>, weight: Float)] = (0..<8).flatMap { k -> [(normal: SIMD3<Float>, weight: Float)] in
        let a = Float(k) * .pi / 4, side = SIMD3<Float>(sin(a), 0, -cos(a))
        return [(side, 1), (simd_normalize(side + SIMD3(0, 1, 0)), 0.6)]
    } + [(SIMD3(0, 1, 0), 0.6)]

    /// How bright these faces are on average, with the sun: 1 = as bright as without light (`UnlitMaterial`). (A little less: what is in the sun catches the eye;
    /// measured on pictures with and without it.)
    static let brightness: Float = 0.92
    /// RealityKit shows a white surface under an even picture of this value as bright as the sun of the live view (`PlaygroundScene.shadowSunLux`) does (measured).
    static let whiteValue: Float = 1.5
    /// Things throw shadows on themselves and on each other: the part of the sun that is left.
    static let sunLeft: Float = 0.85
    /// How far the colour of all the light together is taken out, as an eye does; the differences between the sides stay.
    static let adaption: Float = 0.55
    /// Haze takes a part of the colours out.
    static let greyShare: Float = 0.2
    /// Ways, houses and trees lie between the meadows: the part of the colour of the land that they take out. (All of it made white walls mint green.)
    static let mixedLand: Float = 0.65

    /// `ground`: the colour of the land around (sRGB numbers, `ground(altitude:environment:)`). `share`: the part of the light of a sunny face that the sun gives
    /// (`SunLight.shadowShare`); the picture is made as bright as it takes for the rest.
    public init(environment env: LiveEnvironment, ground: SIMD3<Float>, share: Float, width: Int = 128) {
        self.width = width
        height = width / 2
        let look = Look(environment: env, ground: ground)
        var light = [SIMD3<Float>]()
        light.reserveCapacity(width * height)
        for y in 0..<height { for x in 0..<width { light.append(look.light(Self.direction(x: x, y: y, width: width))) } }

        // As bright as the things are without it, on average over all sides.
        var sky = SIMD3<Float>.zero, sun: Float = 0, weights: Float = 0
        for face in Self.faces {
            sky += Self.arriving(light, width: width, on: face.normal) * face.weight
            sun += max(simd_dot(face.normal, env.sunDirection), 0) * face.weight
            weights += face.weight
        }
        sky = simd_max(sky / weights, SIMD3(repeating: 1e-4))
        sun *= share * Self.sunLeft / weights
        let level = Self.luminance(sky), wanted = max(Self.brightness - sun, 0.2) * Self.whiteValue
        var gain = SIMD3<Float>(pow(level / sky.x, Self.adaption), pow(level / sky.y, Self.adaption), pow(level / sky.z, Self.adaption))
        gain *= wanted / Self.luminance(sky * gain)
        pixels = light.flatMap { c -> [Float16] in let v = c * gain; return [Float16(v.x), Float16(v.y), Float16(v.z), 1] }
    }

    static func luminance(_ c: SIMD3<Float>) -> Float { simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722)) }
    static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> { SIMD3(SunLight.linear(max(c.x, 0)), SunLight.linear(max(c.y, 0)), SunLight.linear(max(c.z, 0))) }

    /// Where a pixel looks in the scene (x east, y up, z south).
    static func direction(x: Int, y: Int, width: Int) -> SIMD3<Float> {
        let azimuth = (0.5 + (Float(x) + 0.5) / Float(width)) * 2 * .pi, up = (0.5 - (Float(y) + 0.5) / Float(width / 2)) * .pi
        return SIMD3(sin(azimuth) * cos(up), sin(up), -cos(azimuth) * cos(up))
    }

    /// The mean light that a dull face gets from all sides (every second pixel is enough).
    static func arriving(_ light: [SIMD3<Float>], width: Int, on normal: SIMD3<Float>) -> SIMD3<Float> {
        var sum = SIMD3<Float>.zero, weights: Float = 0
        for y in stride(from: 0, to: width / 2, by: 2) {
            let area = cos((0.5 - (Float(y) + 0.5) / Float(width / 2)) * .pi)
            for x in stride(from: 0, to: width, by: 2) {
                let share = max(simd_dot(direction(x: x, y: y, width: width), normal), 0) * area
                sum += light[y * width + x] * share
                weights += share
            }
        }
        return sum / max(weights, 1e-6)
    }

    /// The colour of open land at a height, as `GroundBaker` draws it: grass, higher up stones, snow above the snow line.
    public static func ground(altitude: Double, environment env: LiveEnvironment) -> SIMD3<Float> {
        GroundClassifier.sample(altitude: Float(altitude), slopeDegrees: 5, noiseLarge: 0.5, noiseMedium: 0.5, noiseFine: 0.5, season: env.season, latitude: env.latitude, land: .meadow).albedo
    }

    /// The sky and the ground in linear light, before they are brought to the right level.
    private struct Look {
        let zenith: SIMD3<Float>, horizon: SIMD3<Float>, sun: SIMD3<Float>, glow: SIMD3<Float>, ground: SIMD3<Float>, high: Float, highColour: SIMD3<Float>
        let clouds: CloudLook?, wide: Float, day: Float

        init(environment env: LiveEnvironment, ground: SIMD3<Float>) {
            let sky = env.sky, colour = SunLight.color(elevation: env.sunElevation)
            let base = SkyBaker.colours(sunElevation: env.sunElevation, sky: sky), layer = sky.cloudCover > 0.001 ? CloudLook(environment: env) : nil
            (zenith, horizon) = base
            sun = env.sunDirection
            // (The numbers of `SkyBaker.bake`, without its limit at white.)
            wide = 1 - 0.8 * smoothstep(10, 32, Float(env.sunElevation))
            glow = colour * (env.sunElevation > -6 ? (1 - 0.7 * Float(sky.fog)) * SunLight.strength(elevation: env.sunElevation + 6) : 0)
            clouds = layer
            high = HighClouds.share(sky)
            highColour = layer.map { mix($0.lit, base.zenith, 0.12) } ?? .zero
            day = smoothstep(-4, 12, Float(env.sunElevation)) * sky.sunVisibility
            // The land as it is on the screen, with the warmth of the sun on it.
            let lit = linear(ground * SunLight.unlitFactor(elevation: env.sunElevation))
            self.ground = mix(lit, SIMD3(repeating: luminance(lit)), mixedLand) * mix(SIMD3(repeating: 1), colour, 0.6 * day)
        }

        func light(_ direction: SIMD3<Float>) -> SIMD3<Float> {
            var result = above(SIMD3(direction.x, max(direction.y, 0), direction.z))
            // The distance is hazy; close to the thing its own shade lies on the ground.
            if direction.y < 0 {
                let far = 1 - smoothstep(0, 0.2, -direction.y)
                result = mix(ground * (1 - 0.3 * smoothstep(0.7, 1, -direction.y)), mix(ground, result, 0.5), far)
            }
            return mix(result, SIMD3(repeating: luminance(result)), greyShare)
        }

        private func above(_ direction: SIMD3<Float>) -> SIMD3<Float> {
            let up = asin(min(direction.y, 1)) / (.pi / 2), angle = acos(min(max(simd_dot(simd_normalize(direction), sun), -1), 1))
            var colour = mix(horizon, zenith, pow(up, 0.55))
            if high > 0 { colour = mix(colour, highColour, HighClouds.alpha(direction) * high) }
            colour += glow * ((0.55 * exp(-pow(angle / 0.45, 2)) + 0.25 * exp(-pow(angle / 1.1, 2))) * wide)
            var result = linear(colour)
            // Sunny cloud is far brighter than blue sky; in the picture of the sky both end at white.
            if let cloud = clouds?.cloud(direction), cloud.alpha > 0 { result = mix(result, linear(cloud.colour) * (1 + 0.8 * day), cloud.alpha) }
            // The bright air right around the sun (not its disc).
            return result + linear(glow) * (3 * exp(-pow(angle / 0.14, 2)))
        }
    }
}
