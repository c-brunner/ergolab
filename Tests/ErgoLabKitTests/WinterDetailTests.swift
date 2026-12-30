// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Glints on snow, icicles, snow that slides off conifers.
@Suite struct WinterDetailTests {
    static let route = SkyAndShoreTests.long

    @Test func glintsLieOnOpenSnowBesideTheWay() {
        func spots(at s: Double, ground: Double? = 1500, open: Bool = true) -> [Floaters.Spot] {
            SnowGlints.spots(route: Self.route, at: s, snowLine: 900, halfWidth: { _ in 3 }, isOpen: { _, _ in open }) { _, _ in ground }
        }
        let all = spots(at: 1000)
        #expect(all.count > 1500 && all.count <= 13 * SnowGlints.places && all.allSatisfy { abs($0.place.z) >= 3.5 && abs($0.place.z) < 15.1 && abs($0.place.y - 1500.03) < 0.001 })
        #expect(spots(at: 1000, open: false).isEmpty && spots(at: 1000, ground: nil).isEmpty && spots(at: 1000, ground: 1000).isEmpty)
        // The same ones when they are looked up again further on.
        #expect(Set(all.map(\.place)).intersection(spots(at: 1008).map(\.place)).count > all.count / 2)
        let fair = SkyConditions(cloudCover: 0.1, fog: 0)
        #expect(SnowGlints.shine(sunElevation: 20, sky: fair, precipitation: .none) && !SnowGlints.shine(sunElevation: 0, sky: fair, precipitation: .none) && !SnowGlints.shine(sunElevation: 20, sky: fair, precipitation: .snow))
        #expect(!SnowGlints.shine(sunElevation: 20, sky: SkyConditions(cloudCover: 1, fog: 0), precipitation: .none))
        for input in SnowGlintGraph.Input.allCases { #expect(SnowGlintGraph.usda().contains("<\(SnowGlintGraph.materialPath).inputs:\(input.rawValue)>")) }
    }

    @Test func iciclesHangUnderTheEaves() {
        // Ten houses of 12 x 8 m, the ridge from west to east.
        let houses = (0..<10).map { k in
            let x = 1000 + Double(k) * 30
            return OSMBuilding(ring: [SIMD2(x, 12), SIMD2(x + 12, 12), SIMD2(x + 12, 20), SIMD2(x, 20)], wallHeight: 5, totalHeight: 8, roof: .gabled)
        }
        let result = BuildingMesh.build(houses, heightAt: { _, _ in 500 })
        // Two long sides each, no gable ends, all at the height of the lower edge of the roof.
        #expect(result.eaves.count == 20)
        for eave in result.eaves { #expect(abs(eave.a.z - eave.b.z) < 0.01 && abs(eave.a.y - eave.b.y) < 0.01 && eave.a.y > 505 && eave.a.y < 506) }
        let ice = Icicles.mesh(eaves: result.eaves, near: Self.route), top = result.eaves[0].a.y + 0.03
        #expect(ice.triangleCount > 400 && ice.triangleCount <= 4 * Icicles.limit && ice.positions.allSatisfy { $0.y <= top && $0.y > top - Icicles.longest - 0.05 })
        #expect(ice.positions == Icicles.mesh(eaves: result.eaves, near: Self.route).positions)
        // None far from the way.
        #expect(Icicles.mesh(eaves: result.eaves.map { .init(a: $0.a - SIMD3(0, 0, 80), b: $0.b - SIMD3(0, 0, 80)) }, near: Self.route).isEmpty)
    }

    @Test func snowSlidesOffATreeAhead() {
        let trees = [SnowSlides.Tree(foot: SIMD3(5, 100, -25), height: 14, radius: 3), .init(foot: SIMD3(5, 100, 25), height: 14, radius: 3), .init(foot: SIMD3(60, 100, -25), height: 14, radius: 3), .init(foot: SIMD3(5, 100, -20), height: 3, radius: 1)]
        var slides = SnowSlides(), puffs = GroundPuffs(), places: [SIMD3<Float>] = []
        for _ in 0..<(60 * 40) {
            let new = slides.step(1.0 / 60, rider: .zero, forward: SIMD3(0, 0, -1)) { trees }
            for place in new { puffs.fall(at: place) }
            puffs.advance(1.0 / 60)
            places += new
        }
        // Only the tall one ahead near the way, from the top down, now and then.
        #expect(slides.count >= 2 && slides.count <= 5 && places.count >= SnowSlides.amount && places.allSatisfy { simd_length(($0 - trees[0].foot) * SIMD3(1, 0, 1)) < 3.6 && $0.y > 101 && $0.y < 112.1 })
        #expect(places[0].y > 111 && places[SnowSlides.amount - 1].y < 104)
        var none = SnowSlides()
        for _ in 0..<(60 * 40) { #expect(none.step(1.0 / 60, rider: .zero, forward: SIMD3(0, 0, -1)) { [] }.isEmpty) }
        #expect(none.count == 0 && !SnowSlides.canFall(precipitation: .rain))
    }

    @Test func conifersWithSnowAreKnown() throws {
        func trees(_ season: LiveSeason) throws -> [SnowSlides.Tree] {
            try #require(SceneryChunk.build(route: Self.route, from: 0, to: 250, params: SceneryParams(season: season, latitude: 47, baseHeight: 0, surface: .asphalt, seed: 7)) { _, _ in 1400 }).snowTrees
        }
        #expect(try trees(.winter).count > 5 && trees(.summer).isEmpty)
    }
}
