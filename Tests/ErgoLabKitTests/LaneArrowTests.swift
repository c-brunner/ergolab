// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

@Suite struct LaneArrowTests {
    static let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13))
    /// 300 m east, then 200 m south: a right turn.
    static let route: LocalRoute = {
        let places = [SIMD2<Double>(0, 0), SIMD2(300, 0), SIMD2(300, -200)].map { frame.geo(east: $0.x, north: $0.y) }
        return LocalRoute(points: places.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }, frame: frame, spacing: 3, smoothing: 0)
    }()

    @Test func readsTheLanesOfEachDirection() {
        let points = [SIMD2<Double>(0, 0), SIMD2(50, 0)]
        let both = OSMTurnLanes.make(tags: ["turn:lanes:forward": "left|through;right", "turn:lanes:backward": "||through"], points: points)
        #expect(both.count == 2)
        #expect(both[0].lanes == [.left, [.through, .right]])
        #expect(both[1].lanes == [[], [], .through] && both[1].points == points.reversed())
        #expect(OSMTurnLanes.make(tags: ["turn:lanes": "left|right"], points: points).isEmpty)
        #expect(OSMTurnLanes.make(tags: ["turn:lanes": "left|right", "oneway": "yes"], points: points).count == 1)
        #expect(OSMTurnLanes.make(tags: ["turn:lanes:forward": "none|merge_to_left"], points: points).isEmpty)
    }

    @Test func showsTheLaneTheRideUses() {
        let lanes: [OSMTurnLanes.Moves] = [.left, .through, [.through, .right]]
        #expect(LaneArrows.lane(lanes, turn: 0) == [.through, .right])
        #expect(LaneArrows.lane(lanes, turn: -1.5) == .left)
        #expect(LaneArrows.lane([.left, .through], turn: 1.5) == nil)
        let turning = OSMTurnLanes(points: [SIMD2(200, 0), SIMD2(300, 0)], lanes: [.through, .right])
        let arrows = LaneArrows.arrows([turning, turning], route: Self.route)
        #expect(arrows.count == 2 && arrows.allSatisfy { $0.moves == .right })
        #expect(arrows.allSatisfy { $0.along > 200 && $0.along + LaneArrows.length < 300 })
        // Not for the other direction, and not for a road that is only crossed.
        #expect(LaneArrows.arrows([OSMTurnLanes(points: [SIMD2(300, 0), SIMD2(200, 0)], lanes: [.through])], route: Self.route).isEmpty)
        #expect(LaneArrows.arrows([OSMTurnLanes(points: [SIMD2(150, -40), SIMD2(150, 0)], lanes: [.through])], route: Self.route).isEmpty)
    }

    @Test func shapeStaysInTheLaneAndPointsTheRightWay() {
        for moves: OSMTurnLanes.Moves in [.left, .right, .through, .slightLeft, .slightRight, [.through, .right], [.left, .through], [.left, .right]] {
            let points = LaneArrows.shape(moves).flatMap { $0 }
            #expect(points.allSatisfy { abs($0.x) < 1.3 && $0.y > -0.01 && $0.y < LaneArrows.length + 0.01 })
            #expect(points.contains { $0.x > 0.8 } == !moves.isDisjoint(with: [.right, .slightRight]))
            #expect(points.contains { $0.x < -0.8 } == !moves.isDisjoint(with: [.left, .slightLeft]))
        }
    }

    @Test func liesOnTheRightLaneOfTheRoad() throws {
        var data = OSMData()
        data.turnLanes = [OSMTurnLanes(points: [SIMD2(150, 0), SIMD2(240, 0)], lanes: [.left, .through])]
        let cover = { var map = LandCoverMap(minEast: -300, minNorth: -300, maxEast: 400, maxNorth: 300); map.paint(data); return map }()
        func white(_ cover: LandCoverMap?) throws -> [SIMD3<Float>] {
            let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 0, surface: .asphalt, density: 0)
            let mesh = try #require(SceneryChunk.build(route: Self.route, from: 0, to: 250, params: params, landCover: cover) { _, _ in 100 }).objects
            let uv = ObjectPalette.uv(ObjectPalette.Index.postWhite)
            return zip(mesh.positions, mesh.uvs).filter { $0.1.x == uv.x && $0.0.x > 180 && $0.0.x < 235 && abs($0.0.z) < 2.9 }.map(\.0)
        }
        let without = try white(nil), with = try white(cover)
        #expect(without.isEmpty && with.count >= 30)
        #expect(with.allSatisfy { $0.z > 0.5 && $0.z < 2.5 })          // (south of a road to the east: the right lane)
    }

    @Test func lightsTurnGreenBeforeTheRiderComes() {
        let places = [SIMD2<Double>(100, -4), SIMD2(130, 5), SIMD2(250, -4)]
        let result = FurnitureMesh.build(furniture: places.map { OSMFurniture(position: $0, kind: .trafficSignal) }, route: Self.route) { _, _ in 0 }
        #expect(result.lights.count == 3)
        #expect(result.lights[0].along == result.lights[1].along && result.lights[2].along > 240)
        let light = result.lights[0]
        #expect(light.phase(rider: 0) == .red && light.phase(rider: 35) == .redYellow && light.phase(rider: 60) == .green && light.phase(rider: 120) == .green)
        for phase in [TrafficLight.Phase.red, .redYellow, .green] {
            #expect(TrafficLight.Lamp.allCases.count { TrafficLight.shines($0, in: phase) } == (phase == .redYellow ? 2 : 1))
        }
        #expect(light.place(.red).y > light.place(.yellow).y && light.place(.yellow).y > light.place(.green).y)
        #expect(light.place(.red).x < light.base.x)          // (it looks back at the rider)
    }

    @Test func signFacesLieInFrontOfTheirPost() {
        for kind in [SignKind.stop, .giveWay, .priorityRoad, .speedLimit(50)] {
            var mesh = MeshData()
            TrafficSignMesh.build(into: &mesh, base: .zero, facing: SIMD2(0, 1), kind: kind)
            let metal = ObjectPalette.uv(ObjectPalette.Index.metal)
            #expect(zip(mesh.positions, mesh.uvs).allSatisfy { $0.1.x == metal.x || $0.0.z > 0.031 })
        }
    }

    @Test func ridesInTheRightLaneOfRoadsAndInTheMiddleOfPaths() {
        let way = RouteSurfaces(fallback: .asphalt, runs: [.init(start: 0, end: 100, surface: .asphalt, width: 6), .init(start: 100, end: 300, surface: .trail, width: 1.2)])
        #expect(abs(way.ridingOffset(at: 50) - 1.5) < 1e-9)
        #expect(way.ridingOffset(at: 200) == 0)
        // Over to the middle little by little.
        var last = way.ridingOffset(at: 70)
        for d in stride(from: 70.1, through: 130, by: 0.1) {
            let now = way.ridingOffset(at: d)
            #expect(now <= last + 1e-9 && last - now < 0.01)
            last = now
        }
        #expect(last == 0)
        #expect(abs(way.ridingOffset(at: 100) - 0.75) < 1e-9)

        // East, then south: the right side is south, then west.
        let pose = ChaseCamera.pose(route: Self.route, distance: 100, behind: 5, lookAhead: 20) { _ in 1.5 }
        #expect(abs(pose.rider.y + 1.5) < 0.05 && abs(pose.position.y + 1.5) < 0.05 && abs(pose.target.y + 1.5) < 0.05)
        #expect(abs(ChaseCamera.pose(route: Self.route, distance: 400) { _ in 1.5 }.rider.x - 298.5) < 0.1)
        // Without gaps or jumps through the corner.
        var before = ChaseCamera.pose(route: Self.route, distance: 280) { _ in 1.5 }.rider
        for d in stride(from: 280.25, through: 320, by: 0.25) {
            let now = ChaseCamera.pose(route: Self.route, distance: d) { _ in 1.5 }.rider
            #expect(simd_distance(now, before) < 0.7)
            before = now
        }
    }
}
