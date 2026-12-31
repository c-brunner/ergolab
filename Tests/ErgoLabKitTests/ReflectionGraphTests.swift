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
