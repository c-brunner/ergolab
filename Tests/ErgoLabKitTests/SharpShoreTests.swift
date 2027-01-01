// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd
import Testing
@testable import ErgoLabKit

/// The ground picture shows water where the map has it, and not on the bank beside it.
struct SharpShoreTests {
    static let size = 64, metres = 6.5

    /// A picture of level ground with its north-western corner at (0, 0), and water inside `ring`.
    static func picture(_ ring: [SIMD2<Double>], sharp: Bool, factor: Int = 1, stride: Int = 1, season: LiveSeasonSetting = .summer) -> GroundPicture {
        let wide = Double(size) * metres
        var map = LandCoverMap(minEast: -100, minNorth: -wide - 100, maxEast: wide + 100, maxNorth: 100)
        map.paint(OSMPolygon(landClass: .water, ring: ring + [ring[0]]))
        let environment = LiveEnvironment(setting: season, time: .noon, customHour: 12, latitude: 47, weather: .clear)
        var settings = GroundBakeSettings(environment: environment, metersPerPixel: metres, noiseOriginX: 0, noiseOriginY: 0, noiseStep: 9.55, haze: 0, stride: stride, landCover: map,
                                          pixelOrigin: .zero, pixelEast: SIMD2(metres, 0), pixelSouth: SIMD2(0, -metres))
        settings.sharpShores = sharp
        let pixels = GroundBaker.bakeRefined(heights: [Float](repeating: 700, count: size * size), size: size, factor: factor, settings: settings)
        return GroundPicture(size: size * factor / stride, pixels: pixels)
    }

    /// How much bluer than green the picture is at a place (metres east and north of the corner).
    static func blue(_ picture: GroundPicture, _ p: SIMD2<Double>) -> Float {
        let c = picture.colour(p.x / (Double(size) * metres), -p.y / (Double(size) * metres))
        return c.z - c.y
    }

    static func lake(from east: Double) -> [SIMD2<Double>] { [SIMD2(east, 50), SIMD2(500, 50), SIMD2(500, -500), SIMD2(east, -500)] }

    @Test func noBlueOnTheBank() {
        for shift in stride(from: 0.0, to: 20, by: 2.3) {
            let shore = 200 + shift, picture = Self.picture(Self.lake(from: shore), sharp: true)
            for north in stride(from: -60.0, to: -360, by: -17) {
                // (The map knows a shore to 2.5 m.)
                for away in [2.5, 5, 9] { #expect(Self.blue(picture, SIMD2(shore - away, north)) < 0, "\(shift) \(away)") }
                for inside in [20.0, 40] { #expect(Self.blue(picture, SIMD2(shore + inside, north)) > 0.05, "\(shift) \(inside)") }
            }
        }
    }

    @Test func noBlueBesideASlantingShore() {
        let picture = Self.picture([SIMD2(50, 50), SIMD2(500, 50), SIMD2(500, -400)], sharp: true), out = SIMD2(-1, -1) / 2.0.squareRoot()
        for t in stride(from: 100.0, to: 350, by: 13) {
            let shore = SIMD2(50 + t, 50 - t)
            #expect(Self.blue(picture, shore + out * 3.5) < 0)
            #expect(Self.blue(picture, shore - out * 22) > 0.05)
        }
    }

    /// The colour of a place is worked out where it is drawn: the blur reaches as far over the western shore as over the eastern one.
    @Test func thePictureLiesWhereTheMapIs() {
        for (factor, stride) in [(1, 1), (2, 1), (1, 2)] {
            // (One lake snaps to the pixels and to the 20 m cells of the map; the mean of several does not.)
            var off = SIMD2<Double>.zero
            for shift in Swift.stride(from: 0.0, to: 20, by: 2.5) {
                let low = 120 + shift, high = low + 130
                let picture = Self.picture([SIMD2(low, -low), SIMD2(high, -low), SIMD2(high, -high), SIMD2(low, -high)], sharp: false, factor: factor, stride: stride)
                var sum = SIMD2<Double>.zero, count = 0.0
                for x in Swift.stride(from: 1.0, to: 416, by: 2) { for y in Swift.stride(from: 1.0, to: 416, by: 2) where Self.blue(picture, SIMD2(x, -y)) > 0 { sum += SIMD2(x, -y); count += 1 } }
                off += (sum / count - SIMD2(low + 65, -low - 65)) / 8
            }
            #expect(simd_length(off) < 1.5, "\(factor) \(stride) \(off)")
        }
    }

    @Test func aPondKeepsItsColour() {
        let picture = Self.picture([SIMD2(200, -200), SIMD2(214, -200), SIMD2(214, -214), SIMD2(200, -214)], sharp: true)
        #expect(Self.blue(picture, SIMD2(207, -207)) > 0.05)
    }

    @Test func theBankIsWhiteInSnow() {
        let snowy = GroundSample(albedo: SIMD3(0.9, 0.9, 0.95), snow: 1, rock: 0)
        #expect(GroundClassifier.bank(snowy) == snowy)
        #expect(GroundClassifier.bank(GroundSample(albedo: SIMD3(0.2, 0.5, 0.1), snow: 0, rock: 0)).detail.loose == 0.5)
    }
}
