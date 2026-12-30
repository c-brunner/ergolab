// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Testing
import simd
@testable import ErgoLabKit

@Suite struct CloudDetailTests {
    private func direction(_ azimuth: Float, _ elevation: Float) -> SIMD3<Float> {
        let a = azimuth * .pi / 180, e = elevation * .pi / 180
        return SIMD3(sin(a) * cos(e), sin(e), -cos(a) * cos(e))
    }
    private func environment(_ weather: WeatherChoice, hour: Double = 12) -> LiveEnvironment {
        LiveEnvironment(setting: .summer, time: .custom, customHour: hour, latitude: 47, weather: weather)
    }

    @Test func thePatternIsNeutralOnAverageAndHasNoSeam() {
        let size = CloudDetail.size, pattern = CloudDetail.pattern
        func value(_ x: Int, _ y: Int, _ channel: Int) -> Int { Int(pattern[(y * size + x) * 4 + channel]) }
        for channel in 0..<2 {
            var sum = 0, seam = 0, inside = 0
            for y in 0..<size { for x in 0..<size { sum += value(x, y, channel) } }
            #expect(abs(Double(sum) / Double(size * size) - 128) < 3, "channel \(channel)")
            for i in 0..<size {
                seam += abs(value(size - 1, i, channel) - value(0, i, channel)) + abs(value(i, size - 1, channel) - value(i, 0, channel))
                inside += abs(value(200, i, channel) - value(201, i, channel)) + abs(value(i, 300, channel) - value(i, 301, channel))
            }
            #expect(Double(seam) < Double(inside) * 1.8, "channel \(channel): \(seam) against \(inside)")
        }
    }

    @Test func theLimitFallsWithTheCoverAndAClosedCoverHasNoGap() {
        let covers = [0.0, 0.2, 0.4, 0.6, 0.8, 1.0], limits = covers.map(CloudDetail.limit)
        #expect(zip(limits, limits.dropFirst()).allSatisfy { $0 > $1 })
        for azimuth in stride(from: Float(0), to: 360, by: 7) {
            for elevation in stride(from: Float(10), to: 88, by: 6) {
                #expect(SkyBaker.cloudDensity(direction: direction(azimuth, elevation), cover: 1) == 1)
            }
        }
    }

    @Test func cloudsAreBrightInTheSunAndTheirShadeIsGrey() {
        for weather in [WeatherChoice.fewClouds, .partlyCloudy, .overcast] {
            let look = CloudLook(environment: environment(weather))
            #expect(look.lit.min() > look.shade.max())
            #expect(look.shade.max() - look.shade.min() < 0.15, "blue shade looks like a hole")
        }
        // Low sun: warm. Night: dark. A closed cover has less contrast than single clouds.
        let evening = CloudLook(environment: environment(.partlyCloudy, hour: 19)), night = CloudLook(environment: environment(.partlyCloudy, hour: 0))
        #expect(evening.lit.x > evening.lit.z + 0.15 && night.lit.max() < 0.35)
        let single = CloudLook(environment: environment(.partlyCloudy)), closed = CloudLook(environment: environment(.overcast))
        #expect(closed.lit.x - closed.shade.x < (single.lit.x - single.shade.x) * 0.8)
    }

    @Test func aCloudStaysInItsRangeAndFadesAtTheHorizon() {
        let look = CloudLook(environment: environment(.overcast))
        for azimuth in stride(from: Float(0), to: 360, by: 11) {
            for elevation in stride(from: Float(-10), to: 90, by: 4) {
                let cloud = look.cloud(direction(azimuth, elevation))
                #expect(cloud.alpha >= 0 && cloud.alpha <= 1 && cloud.colour.min() >= 0 && cloud.colour.max() <= 1)
                if elevation <= 0 { #expect(cloud.alpha == 0) }
            }
            #expect(look.cloud(direction(azimuth, 2)).alpha < look.cloud(direction(azimuth, 20)).alpha)
        }
    }

    @Test func everyConnectionOfTheGraphLeadsSomewhere() {
        let text = CloudGraph.usda()
        var defined: Set<String> = [], node = ""
        for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("def Shader") { node = "/" + line.split(separator: "\"")[1] }
            if line.contains(".connect") { continue }
            let words = line.split(separator: " ")
            if words.count >= 2, words[1].hasPrefix("outputs:") || (node.isEmpty && words[1].hasPrefix("inputs:")) { defined.insert(CloudGraph.materialPath + node + "." + words[1]) }
        }
        let targets = text.components(separatedBy: ".connect = <").dropFirst().map { String($0.prefix { $0 != ">" }) }
        #expect(targets.count > 50 && targets.allSatisfy(defined.contains))
        for input in CloudGraph.Input.allCases { #expect(targets.contains("\(CloudGraph.materialPath).inputs:\(input.rawValue)")) }
        // One picture for each look into the layer: this is what the clouds cost.
        #expect(text.components(separatedBy: "ND_RealityKitTexture2D_color4").count - 1 == 5)
    }
}
