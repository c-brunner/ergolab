// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// One level for a lake in all windows of the map, the path of the moon, snow and cracks on the ice.
@Suite struct LakeLevelTests {
    static let ring: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(600, 0), SIMD2(600, 300), SIMD2(0, 300)]
    static func data() -> OSMData { var d = OSMData(); d.polygons = [OSMPolygon(landClass: .water, ring: ring, holes: [])]; return d }

    @Test func aLakeTakesTheLevelOfTheOtherWindow() throws {
        let own = WaterMesh.build(Self.data()) { _, _ in 440 }, key = try #require(own.lakes.first?.key)
        #expect(key == LakeKey(ring: Self.ring) && key != LakeKey(ring: Self.ring.map { $0 + SIMD2(5, 0) }) && own.lakes[0].level == 440.25)
        let shared = WaterMesh.build(Self.data(), levels: [key: 440.42]) { _, _ in 440 }
        #expect(shared.lakes[0].level == Double(Float(440.42)) && shared.mesh.positions.allSatisfy { $0.y == Float(440.42) } && shared.banks.allSatisfy { abs($0.level - 440.42) < 0.001 })
        // Too far off (other data, a mistake): the own one stays. Another lake: no matter.
        #expect(WaterMesh.build(Self.data(), levels: [key: 441.2]) { _, _ in 440 }.lakes[0].level == 440.25)
        #expect(WaterMesh.build(Self.data(), levels: [LakeKey(ring: [SIMD2(1, 1)]): 440.42]) { _, _ in 440 }.lakes[0].level == 440.25)
    }

    @Test func theMoonHasAPathByNight() {
        let clear = SkyConditions(cloudCover: 0.1, fog: 0)
        #expect(WaterShine.moonPath(elevation: 20, sky: clear, season: .summer) == 0 && WaterShine.moonPath(elevation: -12, sky: clear, season: .summer) > 0.5)
        #expect(WaterShine.moonPath(elevation: -12, sky: clear, season: .winter) == 0)
        // Never together with the glitter of the sun.
        for e in stride(from: -20.0, through: 30, by: 0.25) { #expect(WaterShine.moonPath(elevation: e, sky: clear, season: .summer) == 0 || WaterShine.glitter(elevation: e, sky: clear, season: .summer) == 0) }
    }

    @Test func iceAndItsRim() {
        let result = WaterMesh.build(Self.data()) { _, _ in 440 }, ice = LakeIce.layer(result.mesh), rim = LakeIce.rim(result.shore)
        #expect(ice.indices == result.mesh.indices && ice.positions.allSatisfy { $0.y > 440.25 } && simd_distance(ice.uvs[0] * LakeIce.metres, SIMD2(ice.positions[0].x, ice.positions[0].z)) < 0.01)
        // The coordinates run on along the shore, as long as the shore is.
        #expect(rim.positions.count == result.shore.positions.count && rim.positions.count > 300)
        let first = rim.uvs.prefix(6).map(\.x), last = rim.uvs.map(\.x).max()! * LakeIce.rimLength
        #expect(first.min() == 0 && last > 1500 && last < 1830)
        for quad in stride(from: 0, to: rim.uvs.count, by: 6) { let u = rim.uvs[quad..<quad + 6].map(\.x); #expect(u.max()! - u.min()! < 0.3) }
        let pixels = LakeIce.pixels(), alpha = stride(from: 3, to: pixels.count, by: 4).map { Int(pixels[$0]) }, n = LakeIce.size
        #expect(pixels.count == n * n * 4 && alpha.min() == 0 && alpha.max()! > 200)
        let share = Double(alpha.count(where: { $0 > 120 })) / Double(alpha.count)
        #expect(share > 0.1 && share < 0.6)
        // It repeats without a seam: the step over the edge is no larger than one inside.
        let seam = (0..<n).map { abs(alpha[$0 * n] - alpha[$0 * n + n - 1]) }.reduce(0, +), inside = (0..<n).map { abs(alpha[$0 * n + 200] - alpha[$0 * n + 199]) }.reduce(0, +)
        #expect(seam < inside * 3 + 800)
        #expect(LakeIce.rimPixels().count == LakeIce.rimSize * LakeIce.rimSize * 4)
    }
}
