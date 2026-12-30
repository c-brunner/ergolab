// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

@Suite struct SettlingSnowTests {
    typealias Index = ObjectPalette.Index

    @Test func growsInStepsToTheEnd() {
        #expect(SettlingSnow.step(seconds: 0) == 0 && SettlingSnow.step(seconds: SettlingSnow.duration / 2) == SettlingSnow.steps / 2 && SettlingSnow.step(seconds: 1e6) == SettlingSnow.steps)
        #expect(SettlingSnow.amount(step: 0) == 0 && SettlingSnow.amount(step: SettlingSnow.steps) == 1)
        #expect(SettlingSnow.road(amount: 0) < SettlingSnow.road(amount: 1) && SettlingSnow.road(amount: 1) < 0.8)
    }

    @Test func roofsAndPlantsTurnWhiteAndWallsStay() {
        let table = ObjectPalette.shadedRGBA(season: .summer, factor: 0.8), snowy = SettlingSnow.whiten(table: table, amount: 1, light: 0.8)
        #expect(SettlingSnow.whiten(table: table, amount: 0, light: 0.8) == table && snowy.count == table.count)
        func sum(_ pixels: [UInt8], _ index: Int, _ row: Int = 0) -> Int { (0..<3).reduce(0) { $0 + Int(pixels[(row * ObjectPalette.count + index) * 4 + $1]) } }
        for index in [Index.roofRed, Index.coniferDark, Index.leaf, Index.rock, Index.tuft] {
            for row in 0..<ObjectPalette.shadeRows { #expect(sum(snowy, index, row) > sum(table, index, row) + 40) }
        }
        for index in [Index.wallWood, Index.postRed, Index.jersey, Index.windowLit, Index.lampGlass, Index.water, Index.tunnelRoof, Index.tunnelWall] { #expect(sum(snowy, index) == sum(table, index)) }
        // Never brighter than snow in this light.
        #expect(sum(snowy, Index.roofRed) <= Int(0.8 * 255 * 3))
        #expect(stride(from: 3, to: snowy.count, by: 4).allSatisfy { snowy[$0] == table[$0] })
    }

    @Test func theMaterialsTakeTheSnow() {
        for lit in [false, true] {
            let ground = GroundGraph.usda(lit: lit), grass = GrassGraph.usda(lit: lit)
            for input in ["snow", "snowColour"] {
                #expect(ground.contains("= <\(GroundGraph.materialPath).inputs:\(input)>") && grass.contains("= <\(GrassGraph.materialPath).inputs:\(input)>"))
            }
        }
    }
}
