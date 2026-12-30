// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

@Suite struct WaterShineTests {
    static let lake: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(200, 0), SIMD2(200, 150), SIMD2(0, 150), SIMD2(0, 0)]
    static let island: [SIMD2<Double>] = [SIMD2(80, 60), SIMD2(120, 60), SIMD2(120, 90), SIMD2(80, 90), SIMD2(80, 60)]

    @Test func foamRunsAlongTheShoreAndRoundIslands() {
        var data = OSMData()
        data.polygons = [OSMPolygon(landClass: .water, ring: Self.lake, holes: [Self.island])]
        let result = WaterMesh.build(data) { _, _ in 100 }
        #expect(!result.shore.isEmpty)
        for (p, uv) in zip(result.shore.positions, result.shore.uvs) {
            let x = Double(p.x), y = Double(-p.z)
            // Never outside the lake and never on the island.
            #expect(x > -0.1 && x < 200.1 && y > -0.1 && y < 150.1 && !(x > 80.1 && x < 119.9 && y > 60.1 && y < 89.9))
            let shore = min(x, y, 200 - x, 150 - y), beach = max(max(80 - x, x - 120), max(60 - y, y - 90))
            #expect(min(shore, beach) < (uv.y == 1 ? 0.1 : WaterShine.width + 0.1))
        }
        #expect(result.shore.positions.contains { $0.x > 75 && $0.x < 125 && $0.z < -55 && $0.z > -95 })
        // The layer: the water first, with no foam on it, then the strips.
        let layer = WaterShine.layer(result.mesh, shore: result.shore)
        #expect(layer.triangleCount == result.mesh.triangleCount + result.shore.triangleCount)
        #expect(layer.uvs.prefix(result.mesh.positions.count).allSatisfy { $0 == .zero } && layer.indices.max().map(Int.init) == layer.positions.count - 1)
    }

    @Test func aHighBankMovesTheShoreInwards() throws {
        // The ground falls by 1 m on each metre from 7 m above the water at the outline.
        let found = try #require(WaterShine.shoreline(from: .zero, inward: SIMD2(1, 0), level: 0) { x, _ in 7 - x })
        #expect(abs(found - (7 - WaterShine.bank)) < 0.01)
        #expect(WaterShine.shoreline(from: .zero, inward: SIMD2(1, 0), level: 0) { _, _ in 30 } == nil)
        #expect(WaterShine.shoreline(from: .zero, inward: SIMD2(1, 0), level: 0) { _, _ in nil } == nil)
        #expect(WaterShine.shoreline(from: .zero, inward: SIMD2(1, 0), level: 0) { _, _ in -1 } == 0)
    }

    @Test func glitterNeedsTheSun() {
        let clear = SkyConditions(cloudCover: 0, fog: 0)
        #expect(WaterShine.glitter(elevation: 40, sky: clear, season: .summer) > 0.9)
        #expect(WaterShine.glitter(elevation: 40, sky: clear, season: .winter) == 0)
        #expect(WaterShine.glitter(elevation: 0, sky: clear, season: .summer) == 0)
        #expect(WaterShine.glitter(elevation: 40, sky: SkyConditions(cloudCover: 0, fog: 0.5), season: .summer) == 0)
    }

    @Test func theGraphUsesEveryInput() {
        let text = WaterShineGraph.usda()
        for input in WaterShineGraph.Input.allCases { #expect(text.contains("= <\(WaterShineGraph.materialPath).inputs:\(input.rawValue)>")) }
    }

    @Test func aLakeStaysInsideItsShoreOnTheLandCoverMap() {
        var map = LandCoverMap(minEast: -100, minNorth: -100, maxEast: 400, maxNorth: 300)
        let shifted = Self.lake.map { $0 + SIMD2(7, 7) }, hole = Self.island.map { $0 + SIMD2(7, 7) }
        for _ in 0..<2 {          // (the windows of a course paint a lake more than once)
            map.paint(OSMPolygon(landClass: .water, ring: shifted, holes: [hole]))
            var wrong = 0
            for x in stride(from: -40.0, to: 260, by: 3) {
                for y in stride(from: -40.0, to: 200, by: 3) where map.landClass(east: x, north: y) == .water {
                    let outside = max(7 - x, x - 207, 7 - y, y - 157), inside = min(x - 87, 127 - x, y - 67, 97 - y)
                    if outside > 1.8 || inside > 1.8 { wrong += 1 }
                }
            }
            #expect(wrong == 0)
            #expect(map.landClass(east: 60, north: 60) == .water && map.landClass(east: 12, north: 80) == .water)
        }
    }
}
