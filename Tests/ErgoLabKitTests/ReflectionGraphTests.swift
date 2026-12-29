// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
import simd
@testable import ErgoLabKit

@Suite struct ReflectionGraphTests {
    @Test func everyConnectionLeadsSomewhere() throws {
        let text = ReflectionGraph.usda()
        var defined: Set<String> = [], node = ""
        for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("def Shader") { node = "/" + line.split(separator: "\"")[1] }
            if line.contains(".connect") { continue }
            let words = line.split(separator: " ")
            if words.count >= 2, words[1].hasPrefix("outputs:") || (node.isEmpty && words[1].hasPrefix("inputs:")) {
                defined.insert(ReflectionGraph.materialPath + node + "." + words[1])
            }
        }
        let targets = text.components(separatedBy: ".connect = <").dropFirst().map { String($0.prefix { $0 != ">" }) }
        #expect(targets.count > 60)
        for target in targets { #expect(defined.contains(target), "\(target)") }
        for input in ReflectionGraph.Input.allCases { #expect(targets.contains("\(ReflectionGraph.materialPath).inputs:\(input.rawValue)")) }
    }

    @Test func skyIsReadWhereTheDomeShowsIt() {
        let dome = SkyDomeMesh.build(radius: 10, rings: 20, segments: 16, flipV: true)
        for (p, uv) in zip(dome.positions, dome.uvs) where p.y < 9.99 && uv.x < 1 {
            let found = ReflectionGraph.skyCoordinate(simd_normalize(p))
            let turn = abs(found.x - uv.x)
            #expect(min(turn, 1 - turn) < 1e-3 && abs(found.y - uv.y) < 1e-3)
        }
    }
}

@Suite struct SurroundingsTests {
    @Test func skyAboveAndDarkerGroundBelow() {
        // A sky that is blue at the top and white at the horizon.
        let width = 64, height = 50
        var sky = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height / 2 { for x in 0..<width { sky[(y * width + x) * 4] = 55 } }
        let all = SkyBaker.surroundings(sky: sky, width: width, height: height, outWidth: 32)
        #expect(all.count == 32 * 16 * 4)
        func pixel(_ row: Int) -> [UInt8] { Array(all[(row * 32 + 5) * 4..<(row * 32 + 5) * 4 + 3]) }
        #expect(pixel(0)[0] < pixel(0)[2] && pixel(0)[0] > 55)
        #expect(pixel(7) == [255, 255, 255])
        #expect(pixel(12)[1] > pixel(12)[2] && pixel(12)[1] < 130)
    }
}
