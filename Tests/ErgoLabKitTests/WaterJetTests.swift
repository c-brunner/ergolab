// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// The water of fountains and sprinklers.
@Suite struct WaterJetTests {
    static let route = SkyAndShoreTests.long

    @Test func aFountainIsABasinWithWater() {
        func build(_ isWinter: Bool) -> FurnitureMesh.Result {
            FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(1000, 8), kind: .fountain), OSMFurniture(position: SIMD2(1100, 8), kind: .bench)], route: Self.route, heightAt: { _, _ in 500 }, isWinter: isWinter)
        }
        let summer = build(false), winter = build(true)
        #expect(summer.fountains.count == 1 && abs(summer.fountains[0].y - (499.95 + WaterJets.bowl)) < 0.001)
        let water = ObjectPalette.uv(ObjectPalette.Index.water)
        #expect(summer.mesh.uvs.contains(water) && !winter.mesh.uvs.contains(water))
        #expect(WaterJets.hasWater(season: .summer) && !WaterJets.hasWater(season: .winter))
        let jets = WaterJets.mesh(.fountain, at: summer.fountains)
        #expect(jets.triangleCount == 2 * (WaterJets.spouts + 1) * WaterJets.dropsOfSpout && jets.positions.allSatisfy { $0 == summer.fountains[0] })
    }

    @Test func sprinklersStandOnFreeFields() {
        func feet(from a: Double = 0, to b: Double = 10_000, free: @escaping (SIMD2<Double>) -> Bool = { _ in true }, ground: @escaping (Double, Double) -> Double? = { _, _ in 500 }) -> [SIMD3<Float>] {
            WaterJets.sprinklers(route: Self.route, from: a, to: b, seed: 7, isFree: free, heightAt: ground)
        }
        let all = feet()
        #expect(all.count > 8 && all.count < 80)
        // The water never reaches the way, and each piece of the way brings its own ones.
        #expect(all.allSatisfy { abs(Double($0.z)) > WaterJets.reach + 7 && abs($0.z) < 56 })
        #expect(feet(to: 5000) + feet(from: 5000) == all)
        #expect(feet(ground: { _, _ in nil }).isEmpty && feet(ground: { _, north in north * 0.3 }).isEmpty)
        // Free all around, not only where it stands.
        #expect(feet(free: { p in p.x > Double(all[0].x) + 10 }).count < all.count && feet(free: { p in p.x > Double(all[0].x) - 10 }).contains(all[0]) == false)
        #expect(WaterJets.sprinkle(season: .summer, sunElevation: 30, precipitation: .none) && !WaterJets.sprinkle(season: .summer, sunElevation: 30, precipitation: .rain) && !WaterJets.sprinkle(season: .spring, sunElevation: 30, precipitation: .none))
        for kind in WaterJets.Kind.allCases { #expect(WaterJetGraph.usda(kind).contains("<\(WaterJetGraph.materialPath).inputs:light>")) }
    }
}
