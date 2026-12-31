// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
import simd
@testable import ErgoLabKit

@Suite struct SkyLightMapTests {
    private func environment(_ hour: Double, _ weather: WeatherChoice = .clear, _ season: LiveSeasonSetting = .summer) -> LiveEnvironment {
        LiveEnvironment(setting: season, time: .custom, customHour: hour, latitude: 47, weather: weather)
    }
    private func map(_ env: LiveEnvironment, altitude: Double = 500) -> [SIMD3<Float>] {
        light(SkyLightMap(environment: env, ground: SkyLightMap.ground(altitude: altitude, environment: env), share: SunLight.shadowShare(environment: env), width: 64))
    }
    private func light(_ map: SkyLightMap) -> [SIMD3<Float>] {
        (0..<map.width * map.height).map { SIMD3(Float(map.pixels[$0 * 4]), Float(map.pixels[$0 * 4 + 1]), Float(map.pixels[$0 * 4 + 2])) }
    }
    private func on(_ normal: SIMD3<Float>, _ map: [SIMD3<Float>]) -> SIMD3<Float> { SkyLightMap.arriving(map, width: 64, on: normal) }

    @Test func northIsInTheMiddleAndEastOnItsRight() {
        #expect(simd_distance(SkyLightMap.direction(x: 32, y: 16, width: 64), SIMD3(0, 0, -1)) < 0.1)
        #expect(simd_distance(SkyLightMap.direction(x: 48, y: 16, width: 64), SIMD3(1, 0, 0)) < 0.1)
        #expect(SkyLightMap.direction(x: 5, y: 0, width: 64).y > 0.99)
    }

    @Test func brightestAndWarmTowardsALowSun() throws {
        let env = environment(18.5), map = map(env)
        let brightest = try #require(map.indices.max { SkyLightMap.luminance(map[$0]) < SkyLightMap.luminance(map[$1]) })
        #expect(simd_dot(SkyLightMap.direction(x: brightest % 64, y: brightest / 64, width: 64), env.sunDirection) > 0.97)
        // Brighter than white, and still no disc: that would be thousands of times as bright as the sky.
        #expect(map[brightest].x > 2 && map[brightest].x < 60)
        let flat = simd_normalize(env.sunDirection * SIMD3(1, 0, 1)), sunny = on(flat, map), shady = on(-flat, map)
        // (The whole horizon is orange at that hour, also away from the sun.)
        #expect(sunny.x / sunny.z > 1.25 * shady.x / shady.z)
    }

    @Test func shadeIsBlueUnderAClearSky() {
        let shade = on(SIMD3(0, 0.6, -0.8), map(environment(12)))
        #expect(shade.z > shade.x * 1.1)
    }

    @Test func groundThrowsItsColourBack() {
        let below = SIMD3<Float>(0, -1, 0), meadow = on(below, map(environment(12))), snow = on(below, map(environment(12, .clear, .winter), altitude: 1500))
        #expect(meadow.y > meadow.x && meadow.y > meadow.z * 1.3)
        #expect(SkyLightMap.luminance(snow) > 2 * SkyLightMap.luminance(meadow))
        #expect(abs(snow.x / snow.z - 1) < 0.35)
    }

    /// A breath of green, no more: white walls turned mint once.
    @Test(arguments: [9, 12, 17.5]) func wallsByAMeadowStayNearlyWhite(hour: Double) {
        let map = map(environment(hour)), sun = environment(hour).sunDirection, wall = on(-simd_normalize(sun * SIMD3(1, 0, 1)), map)
        #expect(wall.y < 1.1 * (wall.x + wall.z) / 2)
        #expect(wall.y > 0.98 * (wall.x + wall.z) / 2)
    }

    @Test func cloudsMakeTheLightWhiter() {
        func colourful(_ weather: WeatherChoice) -> Float { let c = on(SIMD3(0, 1, 0), map(environment(12, weather))); return c.z / c.x }
        #expect(colourful(.showers) < colourful(.clear))
    }

    /// With the sun the sides of things are as bright on average as they are without light, at every hour and in every weather that has lit surfaces.
    @Test(arguments: [6.5, 9, 12, 15, 17.5, 18.8], [WeatherChoice.clear, .partlyCloudy, .showers])
    func asBrightAsWithoutLight(hour: Double, weather: WeatherChoice) {
        for season in [LiveSeasonSetting.summer, .winter] {
            let env = environment(hour, weather, season), share = SunLight.shadowShare(environment: env)
            guard share > 0 else { continue }
            let map = map(env, altitude: 1200)
            #expect(map.allSatisfy { $0.min() >= 0 && $0.max().isFinite })
            var sum: Float = 0, weights: Float = 0, darkest = Float.infinity
            for face in SkyLightMap.faces {
                let value = SkyLightMap.luminance(on(face.normal, map)) / SkyLightMap.whiteValue
                darkest = min(darkest, value)
                sum += (value + share * SkyLightMap.sunLeft * max(simd_dot(face.normal, env.sunDirection), 0)) * face.weight
                weights += face.weight
            }
            #expect(abs(sum / weights - SkyLightMap.brightness) < 0.03)
            #expect(darkest > 0.35, "\(hour) \(weather) \(season): \(darkest)")
        }
    }
}
