// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Dogs of the hikers, herons at the lakes, turning wheels of motorcycles and tractors.
@Suite struct DogAndHeronTests {
    static func height(_ mesh: MeshData) -> (low: Float, high: Float) { let y = mesh.positions.map(\.y); return (y.min()!, y.max()!) }

    @Test func dogsWalkWithSomeHikers() {
        func group(_ number: Int, walked: Double = 0, aside: Double = 0, stands: Bool = false) -> TrailWalkers.Group { .init(number: number, count: 2, look: 0, along: 500, walked: walked, age: 5, aside: aside, stands: stands) }
        #expect((1...30).count { TrailDog.has(group($0)) } == 10)
        var frames = Set<Int>()
        for k in 0..<200 {
            let pose = TrailDog.pose(group(1, walked: Double(k) * 0.05), halfWidth: 0.7)
            #expect(pose.along < 499 && abs(pose.across) < 0.4 && pose.frame < TrailDog.trot && abs(pose.turn) < 0.3)
            frames.insert(pose.frame)
        }
        #expect(frames.count == TrailDog.trot)
        let waits = TrailDog.pose(group(1, walked: 3, aside: 1, stands: true), halfWidth: 0.7)
        #expect(waits.frame >= TrailDog.trot && waits.frame < TrailDog.frames && waits.across == 0 && waits.turn == 0)
        for look in 0..<TrailDog.looks {
            for frame in 0..<TrailDog.frames {
                let mesh = TrailDog.mesh(frame: frame, look: look), size = Self.height(mesh)
                #expect(size.low > -0.03 && size.low < 0.04 && size.high > 0.72 && size.high < 0.95 && mesh.triangleCount < 3000)
            }
        }
    }

    @Test func heronsStandInShallowWater() {
        let banks = (0..<200).map { ReedBelt.Bank(place: SIMD2(Double($0) * 25, 40), inward: SIMD2(0, 1), level: 440) }
        func herons(birds: [WaterBirds.Group] = [], ground: Double? = 439.7, way: Double = 30, isKnown: Bool = true, houses: [[SIMD2<Double>]] = []) -> [Herons.Heron] {
            Herons.herons(banks: banks, birds: birds, houses: houses, isKnown: { _ in isKnown }, heightAt: { _, _ in ground }, wayDistance: { _, _ in way })
        }
        let all = herons()
        #expect(all.count > 5 && all.count < 40 && Set(all.map(\.cell)).count == all.count && all.allSatisfy { abs($0.foot.y - 439.86) < 0.01 && ReedBelt.thickness(at: SIMD2(Double($0.foot.x), 40)) < 0.05 })
        #expect(herons(ground: nil).isEmpty && herons(ground: 440.4).isEmpty && !herons(ground: 436).isEmpty && herons(way: 200).isEmpty && herons(isKnown: false).isEmpty)
        #expect(herons(houses: (0..<60).map { let x = Double($0) * 100 - 100; return [SIMD2(x, 38), SIMD2(x + 100, 38), SIMD2(x + 100, 45), SIMD2(x, 45)] }).isEmpty)
        // Not among the swans.
        let swans = WaterBirds.Group(cell: .zero, birds: [.init(kind: .swan, centre: all[0].foot + SIMD3(2, 0, 0), reach: 1, own: 0)])
        #expect(!herons(birds: [swans]).contains(all[0]))
        #expect(Herons.stand(sunElevation: 10, season: .summer, precipitation: .none) && !Herons.stand(sunElevation: 10, season: .winter, precipitation: .none) && !Herons.stand(sunElevation: -10, season: .summer, precipitation: .none))
    }

    /// A lake is built again and again during a ride; a heron that has flown off must not stand there again.
    @Test func aHeronStaysAsItIsWhenItsLakeIsBuiltAgain() {
        let heron = Herons.Heron(cell: .zero, foot: SIMD3(10, 440, -20), inward: SIMD3(0, 0, -1), own: 0.2)
        var higher = heron, elsewhere = heron
        higher.foot.y += 0.1
        elsewhere.foot.x += 30
        for next in [heron, higher, elsewhere, nil] {
            #expect(Herons.after(heron, next: next, hasLeft: true, away: 20) == heron && Herons.after(heron, next: next, hasLeft: true, away: 330) == heron)
            #expect(Herons.after(heron, next: next, hasLeft: true, away: 341) == nil && Herons.after(heron, next: next, hasLeft: false, away: 341) == nil)
            // Too far away to be seen: whatever stands there now.
            #expect(Herons.after(heron, next: next, hasLeft: false, away: 310) == next)
        }
        #expect(Herons.after(heron, next: higher, hasLeft: false, away: 60) == higher && Herons.after(heron, next: elsewhere, hasLeft: false, away: 60) == heron && Herons.after(heron, next: nil, hasLeft: false, away: 60) == heron)
        #expect(Herons.pose(heron, time: 5, flying: nil, away: Herons.fades).clear == 0 && Herons.tooNear > Herons.shy)
    }

    @Test func aHeronFliesOffOverTheLake() {
        for own in [Float(0.2), 0.8] {
            let heron = Herons.Heron(cell: .zero, foot: SIMD3(10, 440, -20), inward: SIMD3(0, 0, -1), own: own)
            let rest = Herons.pose(heron, time: 5, flying: nil, away: 20)
            #expect(rest.position == heron.foot && rest.wings == nil && rest.clear == 1 && Herons.pose(heron, time: 5, flying: nil, away: 320).clear == 0)
            var before = Herons.pose(heron, time: 5, flying: 0, away: 20)
            // From where it stood (the middle of the body is higher than the feet), without jumps, up and over the water, then gone.
            #expect(simd_distance(before.position, heron.foot + SIMD3(0, 0.55, 0)) < 0.01)
            for k in 1...660 {
                let pose = Herons.pose(heron, time: 5, flying: Double(k) / 60, away: 30), step = simd_distance(pose.position, before.position)
                #expect(step < 0.35 && pose.position.y > 440.5 && pose.position.z < -19.9 && abs(pose.wings!) < 1)
                if k > 60 {
                    let ahead = pose.orientation.act(SIMD3(0, 0, -1)), way = pose.position - before.position
                    #expect(simd_dot(simd_normalize(ahead * SIMD3(1, 0, 1)), simd_normalize(way * SIMD3(1, 0, 1))) > 0.6)
                }
                before = pose
            }
            #expect(before.clear == 0 && before.position.y > 450 && simd_distance(before.position, heron.foot) > 50)
        }
        let stands = Self.height(Herons.standing()), wing = Herons.wing(side: 1).positions.map(\.x)
        #expect(abs(stands.low) < 0.02 && stands.high > 0.9 && stands.high < 1.05 && wing.min()! == 0 && wing.max()! > 0.85 && Herons.wing(side: -1).positions.allSatisfy { $0.x <= 0 })
    }

    @Test func wheelsOfMotorcyclesAndTractorsAreParts() {
        for look in 0..<RoadVehicles.looks {
            #expect(RoadVehicles.motorcycle(look: look).triangleCount - RoadVehicles.motorcycle(look: look, wheels: false).triangleCount == 2 * 16 * 8)
            #expect(RoadVehicles.tractor(look: look).triangleCount - RoadVehicles.tractor(look: look, wheels: false).triangleCount == 4 * 16 * 8)
            #expect(RoadVehicles.trailer(look: look).triangleCount - RoadVehicles.trailer(look: look, wheels: false).triangleCount == 4 * 16 * 8)
        }
        let all = RoadVehicles.motorcycleWheels + RoadVehicles.tractorWheels(look: 0) + RoadVehicles.trailerWheels
        // They touch the road; equal ones share a mesh.
        #expect(all.count == 10 && all.allSatisfy { abs($0.place.y - $0.radius) < 1e-5 } && Set(all.map(\.form)).count == 5)
        for wheel in Set(all.map(\.form)) {
            let mesh = RoadVehicles.mesh(of: wheel)
            #expect(mesh.positions.allSatisfy { hypot($0.y, $0.z) < wheel.radius * 1.045 && abs($0.x) < wheel.half * 1.2 })
        }
    }
}
