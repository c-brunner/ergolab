// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

@Suite struct FieldLifeTests {
    private func kinds(_ land: LandClass, _ season: LiveSeason) -> Set<FieldLife.Kind> {
        Set((0..<400).compactMap { FieldLife.kind(piece: $0, side: $0 % 2, land: land, season: season, seed: 7) })
    }

    @Test func whatStandsWhereAndWhen() {
        #expect(kinds(.meadow, .summer) == [.cows, .sheep, .bales])
        #expect(kinds(.meadow, .spring) == [.cows, .sheep] && kinds(.meadow, .autumn) == [.cows, .sheep])
        #expect(kinds(.farmland, .summer) == [.bales] && kinds(.farmland, .spring).isEmpty)
        for land in [LandClass.meadow, .farmland] { #expect(kinds(land, .winter).isEmpty) }
        for land in [LandClass.forest, .water, .urban, .unknown] { #expect(kinds(land, .summer).isEmpty) }
    }

    @Test func groupsStayTogetherAndAreTheSameEveryTime() {
        for kind in FieldLife.Kind.allCases {
            let a = FieldLife.places(kind, middle: SIMD2(100, 50), piece: 3, side: 1, seed: 9), b = FieldLife.places(kind, middle: SIMD2(100, 50), piece: 3, side: 1, seed: 9)
            #expect(a.map(\.position) == b.map(\.position) && a.count >= 4)
            #expect(a.allSatisfy { simd_distance($0.position, SIMD2(100, 50)) < 50 })
        }
    }

    @Test func animalsStandOnTheGroundAndHaveTheirSize() {
        for (add, height) in [(FieldLife.addCow, Float(1.2)...1.8), (FieldLife.addSheep, Float(0.75)...1.05)] {
            for pick in [Float(0.05), 0.4, 0.95] {
                var standing = MeshData(), lying = MeshData()
                add(.zero, 0.7, pick, false, &standing)
                add(.zero, 0.7, pick, true, &lying)
                let low = standing.positions.map(\.y).min()!, high = standing.positions.map(\.y).max()!
                #expect(low < 0 && low > -0.15 && height.contains(high))
                #expect(lying.positions.map(\.y).max()! < high)
                #expect(standing.triangleCount < 260)
            }
        }
        var bale = MeshData()
        FieldLife.addBale(at: .zero, turn: 1, isWrapped: false, into: &bale)
        #expect(bale.positions.allSatisfy { $0.y > -0.1 && $0.y < 1.5 })
    }

    private func chunk(_ season: LiveSeason, land: LandClass, density: Double = 1) throws -> SceneryChunkData {
        var map = LandCoverMap(minEast: -300, minNorth: -300, maxEast: 400, maxNorth: 300)
        map.paint(OSMPolygon(landClass: land, ring: [SIMD2(-300, -300), SIMD2(400, -300), SIMD2(400, 300), SIMD2(-300, 300), SIMD2(-300, -300)]))
        let params = SceneryParams(season: season, latitude: 47, baseHeight: 0, surface: .asphalt, density: density)
        return try #require(SceneryChunk.build(route: LaneArrowTests.route, from: 0, to: 250, params: params, landCover: map) { _, _ in 100 })
    }

    @Test func leavesLieOnTheRoadOnlyInAutumn() throws {
        let colours = [ObjectPalette.Index.leaf, ObjectPalette.Index.leafLight].map(ObjectPalette.uv)
        /// Heights of the leaves on the way above its surface.
        func leaves(_ season: LiveSeason, _ mesh: (SceneryChunkData) -> MeshData) throws -> [Float] {
            let built = try chunk(season, land: .forest)
            let road = built.road.positions.filter { $0.x > 20 && $0.x < 230 }.map(\.y).max()!
            let all = mesh(built)
            return zip(all.positions, all.uvs).filter { p, uv in p.x > 20 && p.x < 230 && abs(p.z) < 2.5 && p.y < road + 0.3 && colours.contains(uv) }.map { $0.0.y - road }
        }
        let autumn = try leaves(.autumn) { $0.objects }
        #expect(!autumn.isEmpty && autumn.allSatisfy { $0 > 0 && $0 < 0.06 }, "\(autumn.count) \(autumn.min() ?? 0) \(autumn.max() ?? 0)")
        #expect(try leaves(.autumn) { $0.distant }.isEmpty)
        #expect(try leaves(.summer) { $0.objects }.isEmpty)
    }
}
