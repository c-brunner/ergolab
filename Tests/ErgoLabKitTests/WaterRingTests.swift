// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Rings of the rain and of fish on the lakes.
@Suite struct WaterRingTests {
    static let ring: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(600, 0), SIMD2(600, 300), SIMD2(0, 300)], island: [SIMD2<Double>] = [SIMD2(90, 40), SIMD2(130, 40), SIMD2(130, 80), SIMD2(90, 80)]
    static let lake = LakeBoats.Lake(ring: ring, holes: [island], level: 440.25, key: LakeKey(ring: ring))

    @Test func whatIsSeenWhen() {
        #expect(WaterRings.kind(season: .summer, precipitation: .rain) == .rain && WaterRings.kind(season: .summer, precipitation: .none) == .fish)
        #expect(WaterRings.kind(season: .summer, precipitation: .snow) == nil && LiveSeason.allCases.filter { WaterRings.kind(season: $0, precipitation: .none) == nil } == [.winter])
    }

    @Test func ringsLieOnTheWater() {
        for kind in WaterRings.Kind.allCases {
            let rider = SIMD2(110.0, -6), spots = WaterRings.spots(kind, lakes: [Self.lake], around: rider), margin = kind == .fish ? 5.1 : 0
            #expect(spots.count > (kind == .rain ? 500 : 20) && spots.count < (kind == .rain ? 2200 : 200))
            for spot in spots {
                let p = SIMD2(Double(spot.place.x), Double(-spot.place.z))
                #expect(p.x >= margin && p.y >= margin && simd_distance(p, rider) < WaterRings.reach(kind) + 0.01 && !PolygonTriangulator.contains(Self.island, p) && abs(spot.place.y - 440.32) < 0.001)
            }
            // The second window with the same lake adds none; far from the lake there are none.
            #expect(WaterRings.spots(kind, lakes: [Self.lake, Self.lake], around: rider) == spots && WaterRings.spots(kind, lakes: [Self.lake], around: SIMD2(300, -900)).isEmpty)
            // After some way those that are still near are the same ones: nothing jumps.
            let next = WaterRings.spots(kind, lakes: [Self.lake], around: rider + SIMD2(8, 0)), near = spots.filter { simd_distance(SIMD2(Double($0.place.x), Double(-$0.place.z)), rider) < WaterRings.reach(kind) - 9 }
            #expect(!near.isEmpty && near.allSatisfy(next.contains))
        }
    }

    @Test func theMeshAndTheGraph() {
        let mesh = WaterRings.mesh([.init(place: SIMD3(1, 2, 3), own: 0), .init(place: SIMD3(4, 5, 6), own: 127)])
        #expect(mesh.triangleCount == 4 && mesh.positions.count == 8 && mesh.uvs.map(\.y).max() == 255 && mesh.uvs.map(\.x).max() == 1)
        for kind in WaterRings.Kind.allCases { #expect(WaterRingGraph.usda(kind).contains("<\(WaterRingGraph.materialPath).inputs:light>")) }
        // A ring is gone before the next one of its place begins.
        #expect(WaterRings.Kind.allCases.allSatisfy { WaterRings.life($0) < WaterRings.period($0) })
    }
}
