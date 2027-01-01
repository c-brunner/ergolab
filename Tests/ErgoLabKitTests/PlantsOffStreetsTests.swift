// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd
import Testing
@testable import ErgoLabKit

/// Trees, bushes, tufts and rocks keep off the other streets near the ride.
@Suite struct PlantsOffStreetsTests {
    private static let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 0, surface: .asphalt, density: 1)

    private static func build(_ details: OSMData?) throws -> SceneryChunkData {
        let obstacles = details.map { GrassMesh.Obstacles(details: $0, land: nil, route: LaneArrowTests.route, surfaces: params.surfaces, reach: 310) }
        // (No map: trees are guessed everywhere.)
        return try #require(SceneryChunk.build(route: LaneArrowTests.route, from: 0, to: 250, params: params, obstacles: obstacles) { _, _ in 800 })
    }

    /// Corners of meshes near the ground inside a strip along the route, `low` to `high` metres beside it.
    private static func corners(_ mesh: MeshData, _ low: Double, _ high: Double) -> Int {
        mesh.positions.count { p in
            guard p.y < 800.5, let near = LaneArrowTests.route.nearest(east: Double(p.x), north: Double(-p.z), limit: max(abs(low), abs(high)) + 1), near.along > 5, near.along < 245 else { return false }
            let middle = LaneArrowTests.route.point(at: near.along), t = LaneArrowTests.route.tangent(at: near.along)
            let side = simd_dot(SIMD2(Double(p.x), Double(-p.z)) - middle, SIMD2(-t.y, t.x))
            return side > low && side < high
        }
    }

    /// A line beside the route, `side` metres to its left.
    private static func beside(_ side: Double) -> [SIMD2<Double>] {
        stride(from: 0.0, through: 250, by: 10).map { d in
            let p = LaneArrowTests.route.point(at: d), t = LaneArrowTests.route.tangent(at: d)
            return p + SIMD2(-t.y, t.x) * side
        }
    }

    @Test func nothingStandsOnAStreetBesideTheRide() throws {
        var details = OSMData()
        details.streets = [OSMStreet(kind: .primary, points: Self.beside(20)), OSMStreet(kind: .track, points: Self.beside(-50))]
        let free = try Self.build(nil), kept = try Self.build(details)
        #expect(Self.corners(free.objects, 17.5, 22.5) > 100 && Self.corners(free.distant, 17.5, 22.5) > 50)
        #expect(Self.corners(kept.objects, 17.5, 22.5) == 0 && Self.corners(kept.distant, 17.5, 22.5) == 0)
        #expect(Self.corners(free.objects, -50.9, -49.1) > 0 && Self.corners(kept.objects, -50.9, -49.1) == 0)
        // Beside the streets everything is as before.
        #expect(Self.corners(kept.objects, 4, 10) == Self.corners(free.objects, 4, 10))
        #expect(Self.corners(kept.objects, -40, -4) == Self.corners(free.objects, -40, -4))
    }

    @Test func noTreeStandsInAHouse() throws {
        var details = OSMData()
        let a = Self.beside(30)[5], b = Self.beside(30)[15], c = Self.beside(60)[15], d = Self.beside(60)[5]
        details.buildings = [OSMBuilding(ring: [a, b, c, d, a], wallHeight: 9, roof: .flat, hasTower: false)]
        #expect(try Self.build(details).objects.positions.count < Self.build(nil).objects.positions.count)
    }
}
