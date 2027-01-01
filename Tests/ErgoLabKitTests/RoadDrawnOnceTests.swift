// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd
import Testing
@testable import ErgoLabKit

/// A course that turns round after 400 m and comes back half a metre beside its first pass, for 200 m, and then turns off.
@Suite struct RoadDrawnOnceTests {
    private static let route: LocalRoute = {
        let frame = LaneArrowTests.frame
        let places = [SIMD2<Double>(0, 0), SIMD2(400, 0), SIMD2(400, 0.5), SIMD2(200, 0.5), SIMD2(200, 300)].map { frame.geo(east: $0.x, north: $0.y) }
        return LocalRoute(points: places.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }, frame: frame, spacing: 3, smoothing: 0)
    }()

    private static func chunk(_ from: Double, _ to: Double, roadFrom: Double = .infinity) throws -> SceneryChunkData {
        let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 0, surface: .asphalt, density: 0)
        return try #require(SceneryChunk.build(route: route, from: from, to: to, params: params, roadFrom: roadFrom) { _, _ in 500 })
    }

    @Test func theRouteKnowsWhereItHasBeen() throws {
        #expect(Self.route.earlierPass(at: 300) == nil && Self.route.earlierPass(at: 395) == nil)
        let back = try #require(Self.route.earlierPass(at: 500))
        #expect(abs(back - 300.5) < 2)
        #expect(Self.route.earlierPass(at: 412) != nil)
        #expect(Self.route.earlierPass(at: 700) == nil)
    }

    @Test func theRoadIsDrawnOnceWhereTheFirstPassIsThere() throws {
        let first = try Self.chunk(250, 400, roadFrom: 0), second = try Self.chunk(420, 590, roadFrom: 0), alone = try Self.chunk(420, 590)
        #expect(first.usesRoadAt == nil && !first.roads.isEmpty)
        #expect(second.roads.isEmpty && !alone.roads.isEmpty && alone.usesRoadAt == nil)
        #expect(abs(try #require(second.usesRoadAt) - 211) < 6)
        // The marker posts are not there twice either.
        #expect(second.objects.positions.count < alone.objects.positions.count)
        // The first pass was taken down as far as 300 m: the second one has its road from there on.
        let half = try Self.chunk(420, 590, roadFrom: 300)
        #expect(!half.roads.isEmpty && half.road.triangleCount < alone.road.triangleCount)
        #expect(try #require(half.usesRoadAt) >= 300)
    }

    @Test func whereTheRideTurnsOffTheRoadGoesOn() throws {
        let chunk = try Self.chunk(580, 700, roadFrom: 0)
        #expect(chunk.road.positions.contains { $0.z < -80 })
        #expect(chunk.road.triangleCount < (try Self.chunk(580, 700)).road.triangleCount)
    }
}
