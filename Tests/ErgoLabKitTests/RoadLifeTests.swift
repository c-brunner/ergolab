// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Cyclists on the road, spray, drifting snow, whirling leaves.
@Suite struct RoadLifeTests {
    @Test func aCyclistComesNowAndThenAndNobodyDrivesThroughAnother() {
        let route = SkyAndShoreTests.long
        var traffic = RoadTraffic(), rider = 100.0, bikes = Set<Int>(), last: [Int: RoadTraffic.Car] = [:]
        for _ in 0..<(30 * 900) {
            rider += 8.0 / 30
            traffic.step(1 / 30, rider: rider, stretch: 0...19_000, open: rider + 1300, route: route, limit: { _ in 20 }, bikes: true, grade: { $0 < 4000 ? 0.07 : -0.05 })
            #expect(traffic.cars.count(where: \.isBike) <= 1)
            let sorted = traffic.cars.sorted { $0.along < $1.along }
            for (a, b) in zip(sorted, sorted.dropFirst()) { #expect(b.along - a.along > (a.length + b.length) / 2 + 0.5) }
            for car in traffic.cars where car.isBike {
                bikes.insert(car.number)
                #expect(car.look < RoadCyclist.looks && car.speed <= RoadCyclist.fastest)
                if let before = last[car.number] { #expect(car.turns >= before.turns && car.turns - before.turns < 0.1 && before.along - car.along >= 0) } else { #expect(car.clear == 0) }
            }
            for (number, car) in last where !traffic.cars.contains(where: { $0.number == number }) { #expect(car.along < rider - 50) }
            last = Dictionary(uniqueKeysWithValues: traffic.cars.map { ($0.number, $0) })
        }
        #expect(bikes.count > 3)
        // At a closed barrier the legs stand still.
        var waiting = RoadTraffic()
        for _ in 0..<(30 * 200) { waiting.step(1 / 30, rider: 200, stretch: 0...2900, open: 2900, route: route, limit: { _ in 20 }, stops: [700], cars: false, bikes: true) }
        let before = waiting.cars.first
        waiting.step(1 / 30, rider: 200, stretch: 0...2900, open: 2900, route: route, limit: { _ in 20 }, stops: [700], cars: false, bikes: true)
        #expect(before?.isBike == true && waiting.cars.first!.turns - before!.turns < 1e-3 && waiting.cars.first!.along > 700)
        #expect(RoadCyclist.speed(grade: 0.1) < 3.5 && RoadCyclist.speed(grade: 0) > 7 && RoadCyclist.speed(grade: -0.2) == RoadCyclist.fastest)
    }

    @Test func theCyclistWearsOtherColours() {
        typealias I = ObjectPalette.Index
        let own = RiderMesh.build(withWheels: false), columns = Set(own.uvs.map(\.x))
        #expect(columns.contains(ObjectPalette.uv(I.jersey).x))
        for look in 0..<RoadCyclist.looks {
            let mesh = RoadCyclist.mesh(frame: 3, look: look)
            #expect(mesh.triangleCount == own.triangleCount && !mesh.uvs.contains { $0.x == ObjectPalette.uv(I.jersey).x || $0.x == ObjectPalette.uv(I.helmet).x })
        }
    }

    @Test func snowDriftsInGustsAndNothingPops() {
        #expect(SnowDrift.amount(altitude: 2400, snowLine: 900, treeline: 1900, precipitation: .none, isOpen: true) == 1 && SnowDrift.amount(altitude: 2400, snowLine: 900, treeline: 1900, precipitation: .none, isOpen: false) == 0)
        #expect(SnowDrift.amount(altitude: 1000, snowLine: 900, treeline: 1900, precipitation: .none, isOpen: true) == 0 && SnowDrift.amount(altitude: 1000, snowLine: 900, treeline: 1900, precipitation: .snow, isOpen: true) > 0.5)
        #expect(SnowDrift.amount(altitude: 2400, snowLine: 3000, treeline: 1900, precipitation: .none, isOpen: true) == 0)
        var drift = SnowDrift(), most = 0, least = 100
        for k in 0..<3000 {
            let before = drift.streaks
            drift.step(1 / 30, rider: Double(k) * 0.2, amount: 1)
            for (a, b) in zip(before, drift.streaks) where a.age < b.age { #expect(abs(a.opacity - b.opacity) < 0.16) }
            for (a, b) in zip(before, drift.streaks) where a.age > b.age { #expect(a.opacity < 0.03 && b.opacity < 0.01) }
            if k > 300 { let now = drift.streaks.count(where: \.isAlive); most = max(most, now); least = min(least, now) }
        }
        #expect(most > 15 && most <= SnowDrift.capacity && least < 5)
        let pixels = SnowDrift.pixels(light: 1), n = SnowDrift.columns
        #expect((0..<n).allSatisfy { pixels[$0 * 4 + 3] < 8 } && stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] > 120 })
    }

    @Test func leavesFlyUpAndComeToRest() {
        var whirl = LeafWhirl()
        #expect(LeafWhirl.amount(season: .summer, precipitation: .none, trees: 9) == 0 && LeafWhirl.amount(season: .autumn, precipitation: .rain, trees: 9) == 0 && LeafWhirl.amount(season: .autumn, precipitation: .none, trees: 9) == 1)
        for k in 0..<300 { whirl.step(1 / 60, meters: 8.0 / 60, speed: 8, amount: 1, wheel: SIMD3(0, 5, -Float(k) * 8 / 60), forward: SIMD3(0, 0, -1)) }
        #expect(whirl.leaves.count > 10 && whirl.leaves.count <= LeafWhirl.capacity && whirl.leaves.contains { $0.position.y > 5.2 })
        for _ in 0..<150 { whirl.step(1 / 60, meters: 0, speed: 0, amount: 1, wheel: SIMD3(0, 5, -40), forward: SIMD3(0, 0, -1)); #expect(whirl.leaves.allSatisfy { $0.position.y >= 5 && $0.position.y < 7 }) }
        #expect(whirl.leaves.allSatisfy { !$0.isAlive && $0.size == 0 })
    }
}
