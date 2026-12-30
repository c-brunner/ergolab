// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

@Suite struct BikeLightTests {
    @Test func theBeamLiesOnTheRoadAheadAndFollowsTheLane() {
        let surfaces = RouteSurfaces(fallback: .asphalt), route = LaneArrowTests.route
        let mesh = BikeLight.mesh(from: 50, route: route, surfaces: surfaces, levels: RoadLevels()) { _, _ in 100 }
        let road = Float(100 + surfaces.lift(at: 50) + LampLight.roadLift), half = Float(surfaces.width(at: 50) / 2), offset = Float(surfaces.ridingOffset(at: 50))
        #expect(!mesh.isEmpty && mesh.triangleCount < 900)
        for (p, uv) in zip(mesh.positions, mesh.uvs) {
            #expect(p.x > 46.9 && p.x < 118)
            if abs(p.z) <= half + 0.01 { #expect(abs(p.y - road) < 0.001) } else { #expect(p.y < 100.2) }
            // A route to the east: z grows to the right. The middle of the picture is where the bike rides.
            #expect(abs((uv.x - 0.5) * 10 - (p.z - offset)) < 0.01 && abs(uv.y * Float(BikeLight.reach) - (p.x - 50)) < 0.05)
        }
        // At the end of the course there is less of it.
        #expect(BikeLight.mesh(from: route.totalMeters - 6, route: route, surfaces: surfaces, levels: RoadLevels()) { _, _ in 100 }.triangleCount < mesh.triangleCount / 4)
        #expect(BikeLight.mesh(from: 50, route: route, surfaces: surfaces, levels: RoadLevels()) { _, _ in nil }.isEmpty)
    }

    @Test func thePictureEndsSoftlyOnEverySide() {
        let pixels = BikeLight.pixels(), w = BikeLight.columns, h = BikeLight.rows
        #expect(pixels.count == w * h * 4)
        func alpha(_ column: Int, _ row: Int) -> UInt8 { pixels[(row * w + column) * 4 + 3] }
        for row in 0..<h { #expect(alpha(0, row) < 3 && alpha(w - 1, row) < 3) }
        for column in 0..<w { #expect(alpha(column, 0) < 3 && alpha(column, h - 1) < 6) }
        // Near the bottom of the picture (close to the bike) it is brighter than at the top.
        #expect(alpha(w / 2, h * 4 / 5) > 35 && alpha(w / 2, h / 5) < alpha(w / 2, h * 4 / 5))
    }

    @Test func reflectorsShineByNightOnly() {
        typealias Index = ObjectPalette.Index
        func colour(_ night: Float, _ index: Int) -> [UInt8] { Array(ObjectPalette.shadedRGBA(season: .summer, factor: night > 0 ? 0.2 : 1, night: night)[index * 4..<index * 4 + 3]) }
        #expect(colour(0, Index.reflector) == colour(0, Index.postRed))
        #expect(colour(1, Index.reflector)[0] == 255 && colour(1, Index.postRed)[0] < 60)
    }

    @Test func smokeOnlyWhenItIsCold() {
        #expect(ChimneySmoke.strength(season: .winter, sunElevation: 20, precipitation: .none) == 1)
        #expect(ChimneySmoke.strength(season: .summer, sunElevation: 2, precipitation: .rain) == 0)
        #expect(ChimneySmoke.strength(season: .autumn, sunElevation: 30, precipitation: .none) == 0)
        #expect(ChimneySmoke.strength(season: .autumn, sunElevation: 5, precipitation: .none) > 0 && ChimneySmoke.strength(season: .spring, sunElevation: 30, precipitation: .rain) > 0)
    }

    @Test func housesTellWhereTheirChimneysAre() {
        let houses = (0..<12).map { n in
            OSMBuilding(ring: [SIMD2(0, 0), SIMD2(12, 0), SIMD2(12, 8), SIMD2(0, 8), SIMD2(0, 0)].map { $0 + SIMD2(Double(n) * 31, 40) }, wallHeight: 5, roof: .gabled)
        }
        let result = BuildingMesh.build(houses) { _, _ in 500 }
        #expect(result.chimneys.count > 3)
        for top in result.chimneys { #expect(result.mesh.positions.contains { simd_distance($0, top) < 0.8 } && top.y > 505) }
        let smoke = ChimneySmoke.mesh(chimneys: result.chimneys)
        #expect(smoke.triangleCount % (ChimneySmoke.puffs * 2) == 0 && !smoke.isEmpty)
        // Corner and number of a puff can be read back from the coordinates.
        for uv in smoke.uvs {
            let puff = ((uv.x + 0.5) * 0.5).rounded(.down), corner = uv.x - 2 * puff
            #expect((corner == 0 || corner == 1) && puff >= 0 && puff < Float(ChimneySmoke.puffs))
        }
        // Many chimneys: only the nearest ones.
        let many = (0..<400).map { SIMD3<Float>(Float($0), 10, -Float($0 % 40) * 5) }
        #expect(ChimneySmoke.mesh(chimneys: many, near: LaneArrowTests.route).triangleCount == ChimneySmoke.limit * ChimneySmoke.puffs * 2)
        for input in SmokeGraph.Input.allCases { #expect(SmokeGraph.usda().contains("= <\(SmokeGraph.materialPath).inputs:\(input.rawValue)>")) }
    }
}
