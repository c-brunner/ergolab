// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Cyclists on the road, spray, drifting snow, whirling leaves.
@Suite struct RoadLifeTests {
    @Test func motorcyclesAndTractorsKeepTheirDistance() {
        let route = SkyAndShoreTests.long
        var traffic = RoadTraffic(), rider = 100.0, kinds: [RoadTraffic.Kind: Set<Int>] = [:], behind = 0, last: [Int: RoadTraffic.Car] = [:]
        for _ in 0..<(30 * 1800) {
            rider += 8.0 / 30
            traffic.step(1 / 30, rider: rider, stretch: 0...19_000, open: rider + 1300, route: route, limit: { _ in 20 }, stops: rider < 3000 ? [2500] : [], bikes: true, motorcycles: true, tractors: true)
            #expect(traffic.cars.count(where: \.isSlow) <= 1)
            let sorted = traffic.cars.sorted { $0.along < $1.along }
            // Nobody drives into the one in front, or into the trailer of a tractor.
            for (a, b) in zip(sorted, sorted.dropFirst()) {
                #expect((b.along - b.front) - (a.along + a.back) > 0.8)
                if a.kind == .tractor, b.along - a.along < 30 { behind += 1 }
            }
            for car in traffic.cars { kinds[car.kind, default: []].insert(car.number); if car.kind == .tractor { #expect(car.speed <= 8.31) } }
            // They go when all of them, with the trailer, is behind the rider.
            for (number, car) in last where !traffic.cars.contains(where: { $0.number == number }) { #expect(car.along + car.back < rider - 50) }
            last = Dictionary(uniqueKeysWithValues: traffic.cars.map { ($0.number, $0) })
        }
        for kind in [RoadTraffic.Kind.car, .bike, .motorcycle, .tractor] { #expect((kinds[kind]?.count ?? 0) > 3) }
        #expect((kinds[.car]?.count ?? 0) > (kinds[.tractor]?.count ?? 0) && behind > 0)
        #expect(RoadVehicles.lean(speed: 20, turn: 0) == 0 && RoadVehicles.lean(speed: 15, turn: 0.02) > 0.3 && RoadVehicles.lean(speed: 30, turn: 0.1) <= 0.6 && RoadVehicles.lean(speed: 15, turn: -0.02) < -0.3)
    }

    @Test func aTrailerDoesNotVanishBesideTheRider() {
        // The road becomes too narrow for cars just as the tractor passes.
        let route = SkyAndShoreTests.long
        var traffic = RoadTraffic(), last: RoadTraffic.Car?, rider = 1000.0
        for _ in 0..<(30 * 400) {
            rider += 5.0 / 30
            let isNear = (traffic.cars.first?.along ?? .infinity) < rider + 4
            traffic.step(1 / 30, rider: rider, stretch: isNear ? nil : 0...19_000, open: rider + 1300, route: route, limit: { _ in 20 }, cars: false, tractors: true)
            if let gone = last, !traffic.cars.contains(where: { $0.number == gone.number }) { #expect(gone.along + gone.back < rider - 5); break }
            last = traffic.cars.first
        }
        #expect(last?.kind == .tractor)
    }

    @Test func wheelsOfCarsCanTurn() {
        let wheel = RoadTraffic.wheel(), r = RoadTraffic.wheelRadius
        #expect(wheel.positions.allSatisfy { hypot($0.y, $0.z) < r + 0.001 && abs($0.x) < 0.11 } && wheel.triangleCount < 200)
        // Something light on it is not the same all round, or nothing would seem to turn.
        let light = ObjectPalette.uv(ObjectPalette.Index.metal), spokes = zip(wheel.positions, wheel.uvs).filter { $0.1 == light && hypot($0.0.y, $0.0.z) > 0.21 && hypot($0.0.y, $0.0.z) < 0.22 }
        #expect(spokes.count >= 20)
        for look in 0..<6 {
            let whole = RoadTraffic.mesh(look: look), bare = RoadTraffic.mesh(look: look, wheels: false), places = RoadTraffic.wheelPlaces(look: look)
            #expect(places.count == 4 && Set(places.map { $0.x < 0 }).count == 2 && places.allSatisfy { $0.y == r } && bare.triangleCount < whole.triangleCount && bare.positions.map(\.y).min()! > 0.2)
        }
    }

    @Test func carsWhirlUpSnowOrWater() {
        #expect(GroundPuffKind.ofCar(lies: false, precipitation: .rain) == .carSpray && GroundPuffKind.ofCar(lies: true, precipitation: .none) == .carSnow && GroundPuffKind.ofCar(lies: false, precipitation: .snow) == .carSnow && GroundPuffKind.ofCar(lies: false, precipitation: .none) == nil)
        var puffs = GroundPuffs()
        for _ in 0..<60 { puffs.advance(1 / 30); puffs.roll(.carSnow, meters: 0.6, speed: 18, at: .zero, forward: SIMD3(0, 0, -1)) }
        #expect(puffs.puffs.count(where: \.isAlive) > 20 && puffs.puffs.allSatisfy { $0.position.y > -0.2 && $0.size < 3.2 })
    }

    @Test func motorcyclesLeanIntoTheBend() {
        for side in [1.0, -1] {
            // Most of a circle of 60 m, once to the left and once to the right.
            let route = LocalRoute(points: (0...100).map { let a = Double($0) * 0.05, p = SkyAndShoreTests.frame.geo(east: 60 * sin(a), north: side * 60 * (1 - cos(a))); return GeoPoint(latitude: p.latitude, longitude: p.longitude) }, frame: SkyAndShoreTests.frame), middle = SIMD3<Float>(0, 0, Float(-side * 60))
            for along in [60.0, 150, 220] {
                let t = route.tangent(at: along), p = route.point(at: along), heading = simd_quatf(angle: atan2(Float(t.x), Float(-t.y)), axis: [0, 1, 0])
                #expect(simd_dot(heading.act(SIMD3(0, 0, -1)), SIMD3(Float(-t.x), 0, Float(t.y))) > 0.99)
                let head = (heading * RoadVehicles.lean(route: route, along: along, speed: 14)).act(SIMD3(0, 1, 0)), towards = simd_normalize(middle - SIMD3(Float(p.x), 0, Float(-p.y)))
                #expect(simd_dot(head, towards) > 0.2 && head.y > 0.8)
            }
        }
    }

    @Test func motorcyclesAndTractorsStandOnTheirWheels() {
        for look in 0..<RoadVehicles.looks {
            for (mesh, half, high) in [(RoadVehicles.motorcycle(look: look), Float(1.1), Float(1.8)), (RoadVehicles.tractor(look: look), 2.05, 2.6), (RoadVehicles.trailer(look: look), 3.25, 3.4)] {
                let y = mesh.positions.map(\.y), z = mesh.positions.map(\.z), x = mesh.positions.map(\.x)
                #expect(abs(y.min()!) < 0.02 && y.max()! < high && z.min()! > -half && z.max()! < half && x.map(abs).max()! < 1.3 && mesh.triangleCount < 5000)
                #expect(abs(x.min()! + x.max()!) < 0.3)
            }
        }
        // The trailer hangs on the tractor: the drawbar reaches the hitch.
        #expect(abs((RoadVehicles.trailer(look: 0).positions.map(\.z).min()! + Float(RoadVehicles.trailer)) - RoadVehicles.tractor(look: 0).positions.map(\.z).max()!) < 0.15)
    }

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
