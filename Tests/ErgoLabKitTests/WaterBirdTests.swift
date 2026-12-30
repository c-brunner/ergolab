// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Swans and ducks on the lakes, roe deer at the edge of the wood.
@Suite struct WaterBirdTests {
    static let lake = LakeBoats.Lake(ring: [SIMD2(0, 0), SIMD2(1500, 0), SIMD2(1500, 400), SIMD2(0, 400)], holes: [], level: 440)
    static let banks = (1..<375).map { ReedBelt.Bank(place: SIMD2(Double($0) * 4, 0), inward: SIMD2(0, 1), level: 440) }

    @Test func theySwimInFreeWaterNearTheShore() {
        let groups = WaterBirds.groups(banks: Self.banks, lakes: [Self.lake]) { _, n in n + 20 }, birds = groups.flatMap(\.birds)
        #expect(groups.count > 3 && groups.count < 15 && groups == WaterBirds.groups(banks: Self.banks, lakes: [Self.lake]) { _, n in n + 20 } && Set(groups.map(\.cell)).count == groups.count)
        #expect(birds.contains { $0.kind == .swan } && birds.contains { $0.kind == .drake } && birds.allSatisfy { $0.centre.y == 440 })
        #expect(WaterBirds.groups(banks: Self.banks, lakes: [Self.lake]) { _, _ in 400 }.isEmpty && WaterBirds.groups(banks: Self.banks, lakes: []) { _, _ in 30 }.isEmpty)
        for group in groups {
            for k in 0..<300 {
                let places = group.birds.map { WaterBirds.pose($0, time: Double(k) * 0.7).position }
                // In the water, not in the reeds, nearer to the shore than a boat, and never through each other.
                #expect(places.allSatisfy { -$0.z > ReedBeltReach && -$0.z < 21 })
                for i in places.indices { for j in places.indices where j > i { #expect(simd_distance(places[i], places[j]) > 0.25) } }
            }
            let bird = group.birds[0]
            for k in 0..<300 {
                let a = WaterBirds.pose(bird, time: Double(k) / 10), b = WaterBirds.pose(bird, time: Double(k) / 10 + 0.1), way = (b.position - a.position) * SIMD3(1, 0, 1)
                #expect(simd_length(way) < 0.06 && abs(a.orientation.angle - b.orientation.angle) < 0.3 || abs(abs(simd_dot(a.orientation.vector, b.orientation.vector)) - 1) < 0.02)
                if simd_length(way) > 0.005 { #expect(simd_dot(a.orientation.act(SIMD3(0, 0, -1)), simd_normalize(way)) > 0.9) }
            }
        }
        #expect(WaterBirds.clear(away: 265) == 0 && WaterBirds.clear(away: 100) == 1 && !WaterBirds.swim(sunElevation: 20, season: .winter))
    }
    private let ReedBeltReach: Float = 3.2

    @Test func theyStayAwayFromHousesAndLandAndLieOnTheVisibleWater() {
        let all = WaterBirds.groups(banks: Self.banks, lakes: [Self.lake]) { _, n in n + 20 }
        let c = all[0].birds.reduce(SIMD3<Float>.zero) { $0 + $1.centre } / Float(all[0].birds.count), x = Double(c.x), y = Double(-c.z)
        // A boat house 9 m beside the first group: that group moves or goes, no bird is within 8 m of the wall.
        let house = [SIMD2(x + 9, y - 5), SIMD2(x + 19, y - 5), SIMD2(x + 19, y + 5), SIMD2(x + 9, y + 5)]
        let free = WaterBirds.groups(banks: Self.banks, lakes: [Self.lake], houses: [house]) { _, n in n + 20 }
        #expect(free != all && free.flatMap(\.birds).allSatisfy { !WaterBirds.isNear(house, SIMD2(Double($0.centre.x), Double(-$0.centre.z)), 7.5) })
        #expect(WaterBirds.groups(banks: Self.banks, lakes: [Self.lake], heightAt: { _, _ in 439.7 }) { _, n in n + 20 } == all)
        #expect(WaterBirds.groups(banks: Self.banks, lakes: [Self.lake], heightAt: { _, _ in 440.3 }) { _, n in n + 20 }.isEmpty)
        // Nothing where the ground or the map is not known yet; the other cells stay as they are.
        #expect(WaterBirds.groups(banks: Self.banks, lakes: [Self.lake], heightAt: { _, _ in nil }) { _, n in n + 20 }.isEmpty)
        let part = WaterBirds.groups(banks: Self.banks, lakes: [Self.lake], isKnown: { $0.x > 750 }) { _, n in n + 20 }
        #expect(!part.isEmpty && part.count < all.count && part.allSatisfy(all.contains))
        var high = Self.lake; high.level = 440.2
        let low = WaterBirds.Sheet(clip: (0, 0, 1000, 400), lakes: [Self.lake]), over = WaterBirds.Sheet(clip: (800, 0, 1500, 400), lakes: [high])
        #expect(WaterBirds.level(at: SIMD2(500, 50), sheets: [over, low]) == 440 && WaterBirds.level(at: SIMD2(900, 50), sheets: [low, over]) == 440.2 && WaterBirds.level(at: SIMD2(900, 500), sheets: [low, over]) == nil)
    }

    @Test func theBirdsFloat() {
        for kind in WaterBirds.Kind.allCases {
            let mesh = WaterBirds.mesh(kind), low = mesh.positions.map(\.y).min()!, high = mesh.positions.map(\.y).max()!
            #expect(low < -0.02 && low > -0.12 && high > (kind == .swan ? 0.9 : 0.3) && high < 1.05 && mesh.triangleCount < 1600)
        }
    }

    @Test func deerStandAtTheEdgeOfTheWoodAtDusk() throws {
        let route = SkyAndShoreTests.long
        // (A wood north of 60 m, meadow south of it.)
        func deer(_ piece: Int, height: Double? = 900) -> [AlpineAnimals.Animal]? {
            RoeDeer.animals(piece: piece, route: route, treeline: 1900, isMeadow: { _, n in n < 60 }, isWood: { _, n in n >= 60 }) { _, _ in height }
        }
        let all = (0..<130).flatMap { deer($0) ?? [] }
        #expect(all.count > 30 && all == (0..<130).flatMap { deer($0) ?? [] } && all.contains { $0.kind == .buck } && all.contains { $0.kind == .doe })
        #expect(all.allSatisfy { -$0.foot.z < 60 && -$0.foot.z > 15 })
        #expect((0..<130).allSatisfy { deer($0, height: 1850)!.isEmpty } && (0..<130).contains { deer($0, height: nil) == nil })
        #expect((0..<130).allSatisfy { RoeDeer.animals(piece: $0, route: route, treeline: 1900, isMeadow: { _, _ in true }, isWood: { _, _ in false }) { _, _ in 900 }!.isEmpty })
        #expect(RoeDeer.areOut(sunElevation: 3) && !RoeDeer.areOut(sunElevation: 30))
        let one = try #require(all.first)
        #expect(AlpineAnimals.pose(one, time: 1, away: 20).head >= 0.95 && AlpineAnimals.pose(one, time: 1, away: 450).clear == 0 && AlpineAnimals.pose(one, time: 1, away: 100).clear == 1)
        let down = simd_quatf(angle: RoeDeer.graze, axis: [1, 0, 0]), low = RoeDeer.head(isBuck: false).positions.map { (down.act($0) + RoeDeer.neck).y }.min()!
        #expect(low > -0.05 && low < 0.3, "\(low)")
        #expect(RoeDeer.head(isBuck: true).triangleCount > RoeDeer.head(isBuck: false).triangleCount && RoeDeer.body().positions.map(\.y).max()! < 0.95)
    }
}
