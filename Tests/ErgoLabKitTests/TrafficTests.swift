// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Trains, the barriers of level crossings and oncoming cars.
@Suite struct TrafficTests {
    private static let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13))
    /// Three kilometres to the east, with a bend to the north at 2 km when wanted.
    private static func route(bend: Bool = false) -> LocalRoute {
        var points = stride(from: 0.0, through: bend ? 2000 : 3000, by: 20).map { frame.geo(east: $0, north: 0) }
        if bend { points += stride(from: 20.0, through: 1000, by: 20).map { frame.geo(east: 2000, north: $0) } }
        return LocalRoute(points: points.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }, frame: frame)
    }
    private static func line(_ a: SIMD2<Double>, _ b: SIMD2<Double>, isBridge: Bool = false, isTunnel: Bool = false) -> OSMRailway {
        OSMRailway(isPlatform: false, points: [a, (a + b) / 2, b], isBridge: isBridge, isTunnel: isTunnel)
    }

    // MARK: Trains

    @Test func linesAreJoinedStraightOnAndOnlyOnce() throws {
        let a = SIMD2(0.0, 60), b = SIMD2(800.0, 60), c = SIMD2(1200.0, 60), d = SIMD2(2400.0, 60)
        // One of them is mapped the other way round, one comes twice, and at `b` a side track leaves at an angle.
        let lines = [Self.line(a, b), Self.line(c, b, isTunnel: true), Self.line(c, d), Self.line(a, b), Self.line(b, SIMD2(1100, 300))]
        let paths = RailTraffic.paths(railways: lines, route: Self.route()) { _, _ in 500 }
        let path = try #require(paths.first)
        #expect(paths.count == 1 && abs(path.length - 2400) < 1 && path.tunnels.count == 1 && path.meets.isEmpty)
        #expect(abs(abs(path.points[0].x - path.points[path.points.count - 1].x) - 2400) < 1)
        for (p, q) in zip(path.along, path.along.dropFirst()) { #expect(q > p && q - p < 6.5) }
        let tunnel = path.tunnels[0]
        #expect(abs(tunnel.upperBound - tunnel.lowerBound - 400) < 1)
    }

    @Test func aTrainRunsSmoothlyAndComesFromFarAway() throws {
        let route = Self.route(), hill: (Double, Double) -> Double? = { x, _ in 500 + x * 0.01 }
        let paths = RailTraffic.paths(railways: [Self.line(SIMD2(-1500, 60), SIMD2(4500, 60)), Self.line(SIMD2(4500, 60), SIMD2(5000, 60), isBridge: true)], route: route, heightAt: hill)
        for isBack in [false, true] {
            let train = try #require(RailTraffic.train(on: paths[0], isBack: isBack, route: route, distance: 1000, riderSpeed: 8))
            var last: [RailTraffic.Pose?] = Array(repeating: nil, count: RailTraffic.carriages), seen = 0, time = 0.0
            while !train.isGone(at: time) {
                for k in 0..<RailTraffic.carriages {
                    let pose = RailTraffic.pose(train, carriage: k, at: time, heightAt: hill)
                    if let pose {
                        seen += 1
                        #expect(abs(pose.position.y - Float(500.4 + Double(pose.position.x) * 0.01)) < 0.05 && abs(pose.position.z + 60) < 0.01)
                        if let before = last[k] {
                            #expect(abs(simd_distance(before.position, pose.position) - Float(RailTraffic.speed * 0.1)) < 0.02 && abs(before.clear - pose.clear) < 0.06)
                        } else { #expect(pose.clear < 0.7 && abs(Double(pose.position.x) - 1000) > 700, "\(pose.clear) \(pose.position.x)") }
                    } else if let before = last[k] { #expect(before.clear < 0.1) }
                    last[k] = pose
                }
                time += 0.1
            }
            #expect(seen > 1000 && time < 200)
        }
        // The first carriage and the last one look outwards.
        let train = try #require(RailTraffic.train(on: paths[0], isBack: false, route: route, distance: 1000, riderSpeed: 8))
        let first = try #require(RailTraffic.pose(train, carriage: 0, at: 30, heightAt: hill)), end = try #require(RailTraffic.pose(train, carriage: 3, at: 30, heightAt: hill))
        #expect(simd_dot(first.orientation.act(SIMD3(0, 0, -1)), simd_normalize(first.position - end.position)) > 0.99)
        #expect(simd_dot(end.orientation.act(SIMD3(0, 0, -1)), simd_normalize(end.position - first.position)) > 0.99)
    }

    @Test func noTrainWhileTheRiderCouldBeOnTheTrack() throws {
        let route = Self.route(), paths = RailTraffic.paths(railways: [Self.line(SIMD2(1500, -2500), SIMD2(1500, 2500))], route: route) { _, _ in 500 }, path = paths[0]
        #expect(!path.meets.isEmpty && path.meets.allSatisfy { abs($0.y - 1500) < 6 })
        func train(_ distance: Double, speed: Double = 8) -> RailTraffic.Train? { RailTraffic.train(on: path, isBack: false, route: route, distance: distance, riderSpeed: speed) }
        #expect(train(1450) == nil && train(1500) == nil && train(1200) == nil)
        #expect(train(1540) != nil)
        // From every place where one is let go, a rider at any speed up to one and a half times the present one never meets it.
        for start in stride(from: 100.0, through: 2900, by: 40) {
            guard let train = train(start) else { continue }
            for speed in [0.0, 4, 8, 12] {
                for meet in path.meets {
                    let passing = train.passes(meet.x, at: 0)
                    for time in stride(from: max(passing.front, 0), through: max(passing.end, 0), by: 0.5) { #expect(abs(start + speed * time - meet.y) > 15) }
                }
            }
        }
    }

    @Test func noTrainComesOutOfNothing() {
        let route = Self.route()
        func train(_ from: Double, _ to: Double, tunnel: Bool = false) -> RailTraffic.Train? {
            let lines = [Self.line(SIMD2(from, 60), SIMD2(to, 60))] + (tunnel ? [Self.line(SIMD2(from - 300, 60), SIMD2(from, 60), isTunnel: true)] : [])
            return RailTraffic.train(on: RailTraffic.paths(railways: lines, route: route) { _, _ in 500 }[0], isBack: false, route: route, distance: 1000, riderSpeed: 8)
        }
        #expect(train(700, 2500) == nil && train(0, 1400) == nil && train(0, 2500) != nil && train(900, 2500, tunnel: true) != nil)
    }

    @Test func theBarrierIsDownWhileTheTrainPasses() {
        #expect(CrossingGate.state(front: 60, end: 64) == .open && CrossingGate.state(front: -30, end: -26) == .open)
        #expect(CrossingGate.state(front: 22, end: 25).isBlinking && CrossingGate.state(front: 22, end: 25).closed == 0)
        for front in stride(from: 12.0, through: -3, by: -0.5) { #expect(CrossingGate.state(front: front, end: front + 3).closed == 1) }
        var last: Float = 0
        for k in 0..<600 {
            let front = 30 - Double(k) * 0.1, closed = CrossingGate.state(front: front, end: front + 3).closed
            #expect(abs(closed - last) < 0.03)
            last = closed
        }
        #expect(last == 0)
        // The arms lie across the lane that leads to the rails.
        let route = Self.route(), crossing = LevelCrossingMesh.Crossing(position: SIMD2(1500, 0), along: 1500, direction: SIMD2(0, 1))
        let arms = CrossingGate.arms(crossing, route: route, roadWidth: 6) { _, _ in 500 }
        #expect(arms.count == 2)
        for (arm, side) in zip(arms, [Float(1), -1]) {
            let tip = CrossingGate.pivotPlace(arm) + CrossingGate.turn(arm, closed: 1).act(SIMD3(arm.length, 0, 0)), up = CrossingGate.pivotPlace(arm) + CrossingGate.turn(arm, closed: 0).act(SIMD3(arm.length, 0, 0))
            // (East is x, south is z: the rider comes from the west and rides on the south side.)
            #expect((1500 - arm.foot.x) * side > 2 && arm.foot.z * side > 3.5 && tip.z * side > -0.1 && tip.z * side < 0.6 && abs(tip.y - 500.9) < 0.1)
            #expect(up.y > 503 && abs(up.z - arm.foot.z) < 0.6)
        }
    }

    // MARK: Cars

    @Test func carsComeDriveByAndNeverTouch() {
        let route = Self.route(bend: true)
        var traffic = RoadTraffic(), rider = 100.0, met = Set<Int>(), last: [Int: RoadTraffic.Car] = [:], most = 0, slowest = Double.infinity
        for _ in 0..<(30 * 200) {
            rider += 8.0 / 30
            traffic.step(1 / 30, rider: rider, stretch: 0...2900, open: rider + 1300, route: route, limit: { $0 > 500 ? 22 : 13 })
            most = max(most, traffic.cars.count)
            let sorted = traffic.cars.sorted { $0.along < $1.along }
            for (a, b) in zip(sorted, sorted.dropFirst()) { #expect(b.along - a.along > RoadTraffic.length + 1) }
            for car in traffic.cars {
                if let before = last[car.number] {
                    #expect(before.along - car.along >= 0 && before.along - car.along < 0.8 && abs(before.speed - car.speed) < 0.25)
                } else { #expect(car.along > rider + RoadTraffic.nearest && car.clear == 0) }
                if abs(car.along - 2000) < 5 { slowest = min(slowest, car.speed) }
                if car.along < rider { met.insert(car.number) }
            }
            // They only vanish behind the rider.
            for (number, car) in last where !traffic.cars.contains(where: { $0.number == number }) { #expect(car.along < rider - 5) }
            last = Dictionary(uniqueKeysWithValues: traffic.cars.map { ($0.number, $0) })
        }
        #expect(met.count > 6 && most <= RoadTraffic.capacity && slowest < 9)
    }

    @Test func carsStopAtAClosedBarrier() {
        let route = Self.route()
        var traffic = RoadTraffic()
        for _ in 0..<(30 * 120) { traffic.step(1 / 30, rider: 200, stretch: 0...2900, open: 2900, route: route, limit: { _ in 22 }, stops: [700]) }
        #expect(traffic.cars.count >= 2 && traffic.cars.allSatisfy { $0.along > 700 } && traffic.cars.contains { $0.speed < 0.1 && $0.along < 712 })
    }

    @Test func carsKeepOffPathsNarrowRoadsAndRoundabouts() throws {
        let surfaces = RouteSurfaces(fallback: .asphalt, runs: [.init(start: 0, end: 1000, surface: .asphalt, width: 6), .init(start: 1000, end: 1400, surface: .gravelPath, width: 2), .init(start: 1400, end: 3000, surface: .asphalt, width: 4)])
        func stretch(_ s: Double, _ rounds: [ClosedRange<Double>] = []) -> ClosedRange<Double>? { RoadTraffic.stretch(at: s, total: 3000, surfaces: surfaces, roundabouts: rounds) }
        let free = try #require(stretch(500))
        #expect(free.upperBound > 950 && free.upperBound < 1001 && stretch(1200) == nil && stretch(2000) == nil && stretch(500, [450...550]) == nil)
        #expect(try #require(stretch(300, [500...560])).upperBound < 500)
        let ring = OSMStreet(kind: .secondary, surface: nil, points: (0...12).map { SIMD2(1000 + 14 * cos(Double($0) / 6 * .pi), 14 * sin(Double($0) / 6 * .pi)) }, isRoundabout: true)
        let rounds = RoadTraffic.roundabouts([ring], route: Self.route())
        #expect(rounds.count == 1 && rounds[0].contains(1000) && rounds[0].upperBound - rounds[0].lowerBound < 90)
    }

    @Test func theVehiclesStandOnTheirWheels() {
        for look in 0..<RoadTraffic.looks {
            let mesh = RoadTraffic.mesh(look: look), low = mesh.positions.map(\.y).min()!, high = mesh.positions.map(\.y).max()!, z = mesh.positions.map(\.z)
            #expect(abs(low) < 0.01 && high > 1.4 && high < 2.05 && z.max()! - z.min()! < 5.2 && mesh.triangleCount < 500)
            #expect(RoadTraffic.lamps(look: look).allSatisfy { $0.z < z.min()! + 0.1 })
        }
        for isFirst in [true, false] {
            let mesh = RailTraffic.mesh(isFirst: isFirst)
            #expect(mesh.positions.allSatisfy { $0.y > 0 && $0.y < 3.6 && abs($0.x) < 1.5 && abs($0.z) < 9.1 } && mesh.triangleCount < 300)
        }
    }
}
