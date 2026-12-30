// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Bats at dusk, seeds over the meadows, moths around lamps.
@Suite struct SmallFlierTests {
    static let fair = SkyConditions(cloudCover: 0.1, fog: 0), route = SkyAndShoreTests.long

    @Test func batsHuntAtDusk() throws {
        #expect(Bats.fly(season: .summer, sunElevation: -5, sky: Self.fair, precipitation: .none) && !Bats.fly(season: .winter, sunElevation: -5, sky: Self.fair, precipitation: .none))
        #expect(!Bats.fly(season: .summer, sunElevation: 5, sky: Self.fair, precipitation: .none) && !Bats.fly(season: .summer, sunElevation: -20, sky: Self.fair, precipitation: .none) && !Bats.fly(season: .summer, sunElevation: -5, sky: Self.fair, precipitation: .rain))
        let all = try (0..<40).map { try #require(Bats.bats(piece: $0, route: Self.route, isFree: { _, _, _ in true }) { _, _ in 500 }) }
        #expect(all.count(where: \.isEmpty) > 5 && all.count(where: { !$0.isEmpty }) > 15 && all.allSatisfy { $0.count <= 4 })
        #expect((0..<40).allSatisfy { Bats.bats(piece: $0, route: Self.route, isFree: { _, _, _ in false }) { _, _ in 500 }?.isEmpty == true })
        for bat in all.joined().prefix(12) {
            var before = Bats.pose(bat, time: 0).position, low: Float = 9, high: Float = -9
            for k in 1..<1200 {
                let pose = Bats.pose(bat, time: Double(k) / 60)
                // Clear of the ground, not far from its place, quick but without jumps, head first.
                #expect(pose.position.y > 503.5 && simd_length((pose.position - bat.centre) * SIMD3(1, 0, 1)) < Bats.widest * 1.42 && simd_distance(pose.position, before) < 0.4)
                before = pose.position; low = min(low, pose.wings); high = max(high, pose.wings)
            }
            #expect(low < -0.7 && high > 1)
        }
        #expect(Bats.clear(away: 140) == 0 && Bats.clear(away: 50) == 1 && Bats.mesh().positions.allSatisfy { abs($0.x) < 0.32 })
    }

    @Test func seedsComeFromTheMeadows() {
        let spots = Floaters.seeds(route: Self.route, at: 1000, isMeadow: { _, _ in true }) { _, _ in 500 }
        #expect(spots.count > 25 && spots.count < 200 && spots.allSatisfy { $0.place.y > 500.6 && $0.place.y < 503.7 })
        #expect(Floaters.seeds(route: Self.route, at: 1000, isMeadow: { _, _ in false }) { _, _ in 500 }.isEmpty)
        // Some metres on those ahead are the same ones.
        let next = Floaters.seeds(route: Self.route, at: 1009, isMeadow: { _, _ in true }) { _, _ in 500 }
        #expect(Set(spots.map(\.place.x)).intersection(next.map(\.place.x)).count > spots.count / 2)
        #expect(Floaters.seedsFly(season: .spring, sunElevation: 30, sky: Self.fair, precipitation: .none) && !Floaters.seedsFly(season: .autumn, sunElevation: 30, sky: Self.fair, precipitation: .none) && !Floaters.seedsFly(season: .summer, sunElevation: -5, sky: Self.fair, precipitation: .none))
    }

    @Test func mothsStayAtTheirLamp() {
        let lamps = [LampLight.Lamp(head: SIMD3(5, 106, 3), along: 40), LampLight.Lamp(head: SIMD3(35, 106, 3), along: 70)], moths = Floaters.moths(lamps: lamps)
        #expect(moths.count >= 6 && moths.count <= 14 && moths.allSatisfy { spot in lamps.contains { $0.head == spot.place } } && Floaters.mesh(moths).triangleCount == 2 * moths.count)
        #expect(Floaters.mothsFly(season: .summer, sunElevation: -10, sky: Self.fair, precipitation: .none) && !Floaters.mothsFly(season: .autumn, sunElevation: -10, sky: Self.fair, precipitation: .none))
        for kind in Floaters.Kind.allCases { #expect(FloaterGraph.usda(kind).contains("<\(FloaterGraph.materialPath).inputs:light>")) }
    }
}
