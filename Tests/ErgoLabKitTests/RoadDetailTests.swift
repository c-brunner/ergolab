// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Testing
import simd
@testable import ErgoLabKit

/// What a graph of shader nodes connects, read from its text.
struct GraphText {
    let targets: [String], defined: Set<String>
    init(_ text: String, material: String) {
        var defined: Set<String> = [], node = ""
        for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("def Shader") { node = "/" + line.split(separator: "\"")[1] }
            if line.contains(".connect") { continue }
            let words = line.split(separator: " ")
            if words.count >= 2, words[1].hasPrefix("outputs:") || (node.isEmpty && words[1].hasPrefix("inputs:")) { defined.insert(material + node + "." + words[1]) }
        }
        self.defined = defined
        targets = text.components(separatedBy: ".connect = <").dropFirst().map { String($0.prefix { $0 != ">" }) }
    }
    var isWhole: Bool { targets.count > 50 && targets.allSatisfy(defined.contains) }
}

@Suite struct RoadDetailTests {
    @Test func thePatternIsNeutralOnAverageAndHasNoSeam() {
        let size = RoadDetail.size, pattern = RoadDetail.pattern()
        func value(_ x: Int, _ y: Int, _ channel: Int) -> Int { Int(pattern[(y * size + x) * 4 + channel]) }
        for channel in 0..<3 {
            var sum = 0, seam = 0, inside = 0
            for y in 0..<size { for x in 0..<size { sum += value(x, y, channel) } }
            #expect(abs(Double(sum) / Double(size * size) - 128) < 4, "channel \(channel)")
            for i in 0..<size {
                seam += abs(value(size - 1, i, channel) - value(0, i, channel)) + abs(value(i, size - 1, channel) - value(i, 0, channel))
                for k in [100, 200, 300, 400] { inside += abs(value(k, i, channel) - value(k + 1, i, channel)) + abs(value(i, k, channel) - value(i, k + 1, channel)) }
            }
            #expect(Double(seam) < Double(inside) / 4 * 2, "channel \(channel): \(seam) against \(inside / 4)")
        }
    }

    @Test func onlySurfacesWithoutSoftEdgesGetTheDetail() {
        for surface in RoadSurface.allCases where RoadDetail.suits(surface) { #expect(!surface.isNatural) }
        #expect(RoadDetail.suits(.asphalt) && RoadDetail.suits(.gravel) && !RoadDetail.suits(.trail))
        #expect(RoadDetail.shares(.asphalt).y > 0 && RoadDetail.shares(.gravel).y == 0 && RoadDetail.shares(.gravel).z > 0 && RoadDetail.shares(.boardwalk) == .zero)
    }

    @Test func aFinerPictureOfTheRoadShowsTheSame() {
        let coarse = RoadTextureBaker.bake(surface: .asphalt), fine = RoadTextureBaker.bake(surface: .asphalt, width: 512, height: 512)
        #expect(fine.count == 512 * 512 * 4)
        func average(_ p: [UInt8], _ width: Int, _ height: Int, _ u: ClosedRange<Float>, _ v: ClosedRange<Float>) -> Float {
            var sum: Float = 0, count: Float = 0
            for y in Int(v.lowerBound * Float(height))..<Int(v.upperBound * Float(height)) {
                for x in Int((u.lowerBound * Float(width - 1)).rounded(.up))...Int(u.upperBound * Float(width - 1)) { sum += Float(p[(y * width + x) * 4]); count += 1 }
            }
            return sum / count
        }
        for (u, v) in [(Float(0.055)...Float(0.07), Float(0)...Float(1)), (0.492...0.508, 0.02...0.3), (0.492...0.508, 0.4...0.9), (0.15...0.4, 0...1)] {
            #expect(abs(average(coarse, 128, 256, u, v) - average(fine, 512, 512, u, v)) < 12, "\(u) \(v)")
        }
    }

    @Test func everyConnectionOfTheGraphLeadsSomewhere() {
        for lit in [false, true] {
            let graph = GraphText(RoadGraph.usda(lit: lit), material: RoadGraph.materialPath)
            #expect(graph.isWhole)
            for input in RoadGraph.Input.allCases { #expect(graph.targets.contains("\(RoadGraph.materialPath).inputs:\(input.rawValue)") == (lit || input != .glow)) }
        }
        // A path with a ragged edge is cut out by the picture.
        let ragged = RoadGraph.usda(lit: false, ragged: true)
        #expect(GraphText(ragged, material: RoadGraph.materialPath).isWhole)
        #expect(ragged.contains("inputs:opacityThreshold = 0.5") && !RoadGraph.usda(lit: false).contains("opacityThreshold"))
    }

    @Test func farGroundHasAtLeastTheFogOfThingsAtItsDistance() {
        func edge(_ weather: WeatherChoice, from distance: Double?) -> [UInt8] {
            let environment = LiveEnvironment(setting: .summer, time: .noon, customHour: 12, latitude: 47, weather: weather)
            var settings = GroundBakeSettings(environment: environment, metersPerPixel: 26, noiseOriginX: 0, noiseOriginY: 0, noiseStep: 38, haze: 0.3)
            settings.hazeAt = { _ in 0 }
            if let distance { settings.seenFrom = { _ in distance } }
            return GroundBaker.bake(heights: [Float](repeating: 900, count: 32 * 32), size: 32, settings: settings)
        }
        // Without fog nothing changes; in fog the far ground is much closer to the colour of the sky.
        #expect(edge(.clear, from: 1400) == edge(.clear, from: nil))
        let sky = SkyBaker.horizonColor(sunElevation: LiveEnvironment(setting: .summer, time: .noon, customHour: 12, latitude: 47).sunElevation, sky: WeatherChoice.foggy.conditions)
        func difference(_ p: [UInt8]) -> Float { abs(Float(p[0]) / 255 - sky.x) }
        #expect(difference(edge(.foggy, from: 1400)) < difference(edge(.foggy, from: nil)) * 0.5)
    }
}
