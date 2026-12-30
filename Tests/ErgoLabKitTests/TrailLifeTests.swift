// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Hikers on the trails, marmots and chamois above the tree line.
@Suite struct TrailLifeTests {
    @Test func hikersComeTowardsTheRiderAndWaitAtTheEdge() {
        var walkers = TrailWalkers(), rider = 0.0, last: [Int: TrailWalkers.Group] = [:], met = Set<Int>()
        for _ in 0..<(30 * 500) {
            rider += 3.0 / 30
            walkers.step(1 / 30, rider: rider, total: 3000, open: rider + 900, areOut: true, isTrail: { $0 > 0 && $0 < 2500 })
            #expect(walkers.groups.count <= TrailWalkers.capacity)
            for group in walkers.groups {
                #expect(group.count >= 1 && group.count <= 3 && group.look < TrailWalkers.looks)
                if let before = last[group.number] {
                    #expect(before.along - group.along >= 0 && before.along - group.along < 0.05 && abs(before.aside - group.aside) < 0.03)
                    #expect(group.along > rider || group.aside >= before.aside)
                } else { #expect(group.along > rider + 140 && group.along < 2500 && group.clear < 0.01) }
                if abs(group.along - rider) < 1 {
                    met.insert(group.number)
                    #expect(group.stands && group.aside > 0.95 && TrailWalkers.offset(group, halfWidth: 0.7) > 1.3)
                }
            }
            for (number, group) in last where !walkers.groups.contains(where: { $0.number == number }) { #expect(group.along < rider - 50) }
            last = Dictionary(uniqueKeysWithValues: walkers.groups.map { ($0.number, $0) })
        }
        #expect(met.count > 5)
        var one = TrailWalkers.Group(number: 1, count: 1, look: 0, along: 0)
        #expect(TrailWalkers.offset(one, halfWidth: 1) == 0 && TrailWalkers.gait(one, halfWidth: 1).strides != nil)
        one.stands = true
        one.aside = 1
        #expect(TrailWalkers.gait(one, halfWidth: 1).strides == nil && TrailWalkers.gait(one, halfWidth: 1).turn == 0)
        var night = TrailWalkers()
        for _ in 0..<3000 { night.step(1 / 30, rider: 0, total: 3000, open: 900, areOut: false, isTrail: { _ in true }) }
        #expect(night.groups.isEmpty && !TrailWalkers.areOut(sunElevation: -10, precipitation: .none) && !TrailWalkers.areOut(sunElevation: 30, precipitation: .rain))
        #expect(TrailWalkers.walk(on: .forestTrail) && !TrailWalkers.walk(on: .asphalt) && !TrailWalkers.walk(on: .boardwalk))
    }

    @Test func theHikerStandsOnTheGround() {
        for look in 0..<TrailWalkers.looks {
            for phase in [nil, 0, 0.2, 0.5, 0.8] as [Double?] {
                let mesh = HikerMesh.build(phase: phase, look: look), low = mesh.positions.map(\.y).min()!, high = mesh.positions.map(\.y).max()!
                #expect(low > -0.09 && low < 0.02 && high > 1.7 && high < 1.95 && mesh.triangleCount < 9000, "\(low) \(high) \(mesh.triangleCount)")
            }
        }
    }

    @Test func animalsLiveAboveTheTreesAndKeepTheirPlace() throws {
        let route = LaneArrowTests.route, pieces = 0..<Int(route.totalMeters / AlpineAnimals.length)
        func animals(_ piece: Int, season: LiveSeason = .summer, height: Double? = 2300, open: Bool = true) -> [AlpineAnimals.Animal]? {
            AlpineAnimals.animals(piece: piece, route: route, season: season, treeline: 2000, isOpen: { _, _ in open }) { _, _ in height }
        }
        // (The test route is short: whatever piece it has, the numbers say what stands there.)
        let long = LocalRoute(points: (0...200).map { k in let p = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13)).geo(east: Double(k) * 50, north: 0); return GeoPoint(latitude: p.latitude, longitude: p.longitude) }, frame: LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13)))
        func all(_ season: LiveSeason, height: Double = 2300) -> [AlpineAnimals.Animal] { (0..<66).flatMap { AlpineAnimals.animals(piece: $0, route: long, season: season, treeline: 2000, isOpen: { _, _ in true }) { _, _ in height } ?? [] } }
        let summer = all(.summer), marmots = summer.filter { $0.kind == .marmot }, chamois = summer.filter { $0.kind == .chamois }
        #expect(marmots.count > 20 && marmots.count < 120 && chamois.count > 15 && chamois.count < 140 && summer == all(.summer))
        #expect(marmots.allSatisfy { abs($0.foot.z) > 4 && abs($0.foot.z) < 18 } && chamois.allSatisfy { abs($0.foot.z) > 22 && abs($0.foot.z) < 112 })
        #expect(all(.winter).allSatisfy { $0.kind == .chamois } && all(.summer, height: 1500).isEmpty && all(.summer, height: 3100).isEmpty)
        for piece in pieces { #expect(animals(piece, open: false)?.isEmpty == true) }
        #expect((0..<66).contains { AlpineAnimals.animals(piece: $0, route: long, season: .summer, treeline: 2000, isOpen: { _, _ in true }) { _, _ in nil } == nil })
        #expect((0..<66).allSatisfy { AlpineAnimals.animals(piece: $0, route: long, season: .summer, isDay: false, treeline: 2000, isOpen: { _, _ in true }) { _, _ in 2300 }?.contains { $0.kind == .marmot } == false })
        // They are gone before the rider is there, and nothing jumps.
        let marmot = try #require(marmots.first), goat = try #require(chamois.first)
        #expect(AlpineAnimals.pose(marmot, time: 3, away: 12).up == 0 && AlpineAnimals.pose(marmot, time: 3, away: 30).up == 1 && AlpineAnimals.pose(marmot, time: 3, away: 30).isUpright)
        #expect(AlpineAnimals.pose(marmot, time: 3, away: 131).clear == 0 && AlpineAnimals.pose(goat, time: 3, away: 595).clear == 0)
        for k in 0..<2000 {
            let time = Double(k) / 30, a = AlpineAnimals.pose(goat, time: time, away: 120), b = AlpineAnimals.pose(goat, time: time + 1.0 / 30, away: 119.8)
            #expect(abs(a.head - b.head) < 0.08)
        }
        #expect(AlpineAnimals.pieces(at: 0, total: 10_000).first == 0 && AlpineAnimals.pieces(at: 5000, total: 10_000).contains(37))
    }

    @Test func theAnimalsHaveTheirSize() {
        for isUpright in [true, false] {
            let mesh = AlpineAnimals.marmotMesh(isUpright: isUpright), high = mesh.positions.map(\.y).max()!
            #expect(high > (isUpright ? 0.6 : 0.3) && high < 0.8 && mesh.triangleCount < 1500)
        }
        let body = AlpineAnimals.chamoisBody(), head = AlpineAnimals.chamoisHead()
        #expect(body.positions.map(\.y).max()! < 1.1 && body.triangleCount + head.triangleCount < 400 && head.positions.map { ($0 + AlpineAnimals.neck).y }.max()! < 1.6)
        // The nose reaches the grass when it grazes.
        let down = simd_quatf(angle: AlpineAnimals.graze, axis: [1, 0, 0]), low = head.positions.map { (down.act($0) + AlpineAnimals.neck).y }.min()!
        #expect(low > -0.05 && low < 0.35, "\(low)")
    }
}
