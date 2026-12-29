// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Testing
import simd
@testable import ErgoLabKit

@Suite struct GroundDetailTests {
    private static let pattern = GroundDetail.pattern()
    private func value(_ x: Int, _ y: Int, _ channel: Int) -> Int { Int(Self.pattern[(y * GroundDetail.size + x) * 4 + channel]) }

    @Test func thePatternIsNeutralOnAverageAndHasNoSeam() {
        let size = GroundDetail.size
        for channel in 0..<3 {
            var sum = 0, seam = 0, inside = 0
            for y in 0..<size { for x in 0..<size { sum += value(x, y, channel) } }
            #expect(abs(Double(sum) / Double(size * size) - 128) < 2)
            for i in 0..<size {
                seam += abs(value(size - 1, i, channel) - value(0, i, channel)) + abs(value(i, size - 1, channel) - value(i, 0, channel))
                inside += abs(value(200, i, channel) - value(201, i, channel)) + abs(value(i, 300, channel) - value(i, 301, channel))
            }
            #expect(Double(seam) < Double(inside) * 1.8, "channel \(channel): \(seam) against \(inside)")
        }
    }

    private func kinds(_ land: LandClass, altitude: Float = 900, slope: Float = 5, season: LiveSeason = .summer) -> GroundDetail.Kinds {
        GroundClassifier.sample(altitude: altitude, slopeDegrees: slope, noiseLarge: 0.5, noiseMedium: 0.5, noiseFine: 0.5, season: season, latitude: 47, land: land).detail
    }

    @Test func everyKindOfGroundGetsItsOwn() {
        #expect(kinds(.meadow) == GroundDetail.Kinds(grass: 1))
        #expect(kinds(.urban).grass > 0.4 && kinds(.urban).grass < 1)
        #expect(kinds(.meadow, slope: 55).rock > 0.95 && kinds(.meadow, slope: 55).grass < 0.05)
        #expect(kinds(.rock).rock > 0.8 && kinds(.scree).loose > 0.8)
        #expect(kinds(.water) == GroundDetail.Kinds() && kinds(.glacier) == GroundDetail.Kinds())
        #expect(kinds(.meadow, altitude: 2400, season: .winter).grass < 0.15)
        #expect(kinds(.unknown, altitude: 2600).loose > 0.5)
        #expect(kinds(.unknown, altitude: 3300).loose < 0.15)          // (under snow)
    }

    @Test func theMaskHoldsKindAndSide() {
        let flat = SIMD3<Float>(0, 0, 1)
        #expect(GroundDetail.maskPixel(.init(), normal: flat, clear: 1).0 == 128)
        #expect(GroundDetail.maskPixel(.init(grass: 1), normal: flat, clear: 1).0 == 255)
        #expect(GroundDetail.maskPixel(.init(loose: 1), normal: flat, clear: 1).0 <= 1)
        #expect(GroundDetail.maskPixel(.init(grass: 1), normal: flat, clear: 0).0 == 128)
        let east = GroundDetail.maskPixel(.init(rock: 1), normal: SIMD3(-0.8, 0.1, 0.5), clear: 1), north = GroundDetail.maskPixel(.init(rock: 1), normal: SIMD3(0.1, 0.8, 0.5), clear: 1)
        #expect(east.1 == 255 && east.2 == 0 && north.1 == 0 && north.2 == 255)
    }

    @Test func theMaskComesWithTheSamePicture() throws {
        let environment = LiveEnvironment(setting: .summer, time: .noon, customHour: 12, latitude: 47, weather: .clear)
        let size = 32, heights = (0..<size * size).map { Float($0 % size) * ($0 % size > 15 ? 14 : 0.2) + 900 }
        let settings = GroundBakeSettings(environment: environment, metersPerPixel: 6.5, noiseOriginX: 0, noiseOriginY: 0, noiseStep: 9.55, haze: 0, stride: 1, landCover: nil,
                                          pixelOrigin: .zero, pixelEast: SIMD2(6.5, 0), pixelSouth: SIMD2(0, -6.5))
        var mask: [UInt8]? = []
        let pixels = GroundBaker.bakeRefined(heights: heights, size: size, factor: 1, settings: settings, mask: &mask)
        #expect(pixels == GroundBaker.bake(heights: heights, size: size, settings: settings))
        let made = try #require(mask)
        #expect(made.count == pixels.count)
        // Grass on the flat side, rock that looks west on the steep one.
        let flat = (10 * size + 5) * 4, steep = (10 * size + 25) * 4
        #expect(made[flat] > 200 && made[flat + 1] < 10 && made[steep + 1] > 200 && made[steep + 2] < 10)
    }

    @Test func thePatternFitsATileAWholeNumberOfTimes() {
        let r = GroundDetail.repeats(tileMeters: 1668)
        #expect(r.flat == r.flat.rounded() && r.face == r.face.rounded())
        #expect(abs(1668 / Double(r.flat) - GroundDetail.flatLength) < 0.1 && abs(1668 / Double(r.face) - GroundDetail.faceLength) < 0.3)
    }

    @Test func everyConnectionOfTheGraphLeadsSomewhere() {
        for lit in [false, true] {
            let text = GroundGraph.usda(lit: lit)
            var defined: Set<String> = [], node = ""
            for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if line.hasPrefix("def Shader") { node = "/" + line.split(separator: "\"")[1] }
                if line.contains(".connect") { continue }
                let words = line.split(separator: " ")
                if words.count >= 2, words[1].hasPrefix("outputs:") || (node.isEmpty && words[1].hasPrefix("inputs:")) { defined.insert(GroundGraph.materialPath + node + "." + words[1]) }
            }
            let targets = text.components(separatedBy: ".connect = <").dropFirst().map { String($0.prefix { $0 != ">" }) }
            #expect(targets.count > 50 && targets.allSatisfy(defined.contains))
            for input in GroundGraph.Input.allCases where lit || input != .glow { #expect(targets.contains("\(GroundGraph.materialPath).inputs:\(input.rawValue)")) }
        }
    }
}
