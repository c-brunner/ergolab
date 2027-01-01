// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd
import Testing
@testable import ErgoLabKit

/// Dark ground on a shaded slope is not black by day (`SunLight.lifted`).
struct ShadeFloorTests {
    @Test func onlyWhatIsNearlyBlackGetsLighter() {
        let floor = SunLight.shadeFloor(elevation: 10)
        let forest = SIMD3<Float>(0.064, 0.087, 0.071), snow = SIMD3<Float>(0.3, 0.33, 0.37), sunny = SIMD3<Float>(0.55, 0.6, 0.4)
        #expect(SunLight.lifted(forest, floor: floor).max() > forest.max() * 1.8)
        #expect(SunLight.lifted(snow, floor: floor).max() < snow.max() * 1.09)
        #expect(SunLight.lifted(sunny, floor: floor).max() < sunny.max() * 1.035)
        // The hue stays.
        let lifted = SunLight.lifted(forest, floor: floor)
        #expect(abs(lifted.x / lifted.y - forest.x / forest.y) < 0.001)
        #expect(abs(lifted.z / lifted.y - forest.z / forest.y) < 0.001)
    }

    @Test func lighterGroundStaysLighter() {
        let floor = SunLight.shadeFloor(elevation: 30)
        var last: Float = 0
        for i in 1...100 {
            let now = SunLight.lifted(SIMD3(repeating: Float(i) / 100), floor: floor).x
            #expect(now > last)
            last = now
        }
        #expect(SunLight.lifted(.zero, floor: floor) == .zero)
    }

    @Test func theNightStaysAsItIs() {
        #expect(SunLight.shadeFloor(elevation: -4) == 0)
        #expect(SunLight.shadeFloor(elevation: -12) == 0)
        let dark = SIMD3<Float>(0.02, 0.03, 0.02)
        #expect(SunLight.lifted(dark, floor: 0) == dark)
        // No jump when the sun rises.
        for tenth in -60..<200 { #expect(abs(SunLight.shadeFloor(elevation: Double(tenth + 1) / 10) - SunLight.shadeFloor(elevation: Double(tenth) / 10)) < 0.002) }
    }

    /// A slope of 30 degrees that looks away from a low winter sun, in the forest.
    @Test func aShadedForestSlopeIsNotBlackInTheBakedPicture() {
        let size = 32, step: Float = 10
        // The sun is in the south, the ground rises to the south.
        let heights = (0..<size * size).map { 800 + Float($0 / size) * step * 0.577 }
        func brightest(_ elevation: Double) -> Int {
            var env = LiveEnvironment(setting: .winter, time: .noon, customHour: 12, latitude: 47)
            (env.sunElevation, env.sunAzimuth) = (elevation, 180)
            var land = LandCoverMap(minEast: -100, minNorth: -500, maxEast: 500, maxNorth: 100, cell: 10)
            land.paint(OSMPolygon(landClass: .forest, ring: [SIMD2(-100, -500), SIMD2(500, -500), SIMD2(500, 100), SIMD2(-100, 100), SIMD2(-100, -500)]))
            let settings = GroundBakeSettings(environment: env, metersPerPixel: Double(step), noiseOriginX: 0, noiseOriginY: 0, noiseStep: Double(step), haze: 0, landCover: land,
                                              pixelEast: SIMD2(Double(step), 0), pixelSouth: SIMD2(0, -Double(step)))
            let pixels = GroundBaker.bake(heights: heights, size: size, settings: settings)
            let middle = (size / 2 * size + size / 2) * 4
            return Int(pixels[middle..<middle + 3].max() ?? 0)
        }
        #expect(brightest(12) >= 38)
        #expect(brightest(-10) < 20)
    }

    /// `SnowGlow` tells by the brightness how much sun there is on snow, so it has to know the snow of the baked picture.
    @Test func theSnowRuleKnowsTheSnowOfTheBakedPicture() {
        var env = LiveEnvironment(setting: .winter, time: .noon, customHour: 12, latitude: 47)
        (env.sunElevation, env.sunAzimuth) = (10, 180)
        let size = 32
        let heights = (0..<size * size).map { 2600 + Float($0 / size) * 10 * 0.577 }
        let settings = GroundBakeSettings(environment: env, metersPerPixel: 10, noiseOriginX: 0, noiseOriginY: 0, noiseStep: 10, haze: 0)
        let pixels = GroundBaker.bake(heights: heights, size: size, settings: settings), middle = (size / 2 * size + size / 2) * 4
        // (The noise makes the picture up to 8 % lighter or darker.)
        #expect(abs(Float(pixels[middle + 2]) / 255 / SnowGlow.levels(env).shade.z - 1) < 0.1)
    }
}
