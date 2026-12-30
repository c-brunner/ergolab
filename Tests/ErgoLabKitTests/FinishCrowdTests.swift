// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// The people and the flags at the finish.
@Suite struct FinishCrowdTests {
    static let route = SkyAndShoreTests.long
    static func scene(free: (Double, Double) -> Bool = { _, _ in true }, height: (Double, Double) -> Double? = { _, _ in 500 }) -> FinishCrowd.Scene? {
        FinishCrowd.scene(route: route, halfWidth: 3, roadHeight: 500, isFree: free, heightAt: height)
    }

    @Test func peopleStandBesideTheRoadAndLookAtIt() throws {
        let scene = try #require(Self.scene()), end = Self.route.totalMeters
        #expect(scene == Self.scene() && scene.people.count > 60 && scene.people.count < 160 && scene.flags.count == 8)
        for person in scene.people {
            let east = Double(person.foot.x), north = Double(-person.foot.z), view = simd_quatf(angle: person.turn, axis: [0, 1, 0]).act(SIMD3<Float>(0, 0, -1))
            #expect(abs(north) > 4 && abs(north) < 5.6 && east > end - 47 && east < end + 8 && person.foot.y == 500)
            // Towards the road and towards the one who comes from the west.
            #expect(Double(-view.z) * north < 0 && view.x < 0)
            #expect(abs(east - end) > 1.2 || abs(abs(north) - Double(FinishGate.postOffset(halfRoad: 3))) > 0.8)
        }
        for flag in scene.flags { #expect(abs(flag.foot.z) > 6) }
        #expect(Set(scene.people.map { SIMD2($0.foot.x, $0.foot.z) }).count == scene.people.count)
    }

    @Test func nobodyStandsInWaterOnASlopeOrBesideTheUnknown() throws {
        let left = try #require(Self.scene(free: { _, n in n > 0 }))
        #expect(!left.people.isEmpty && left.people.allSatisfy { $0.foot.z < 0 })
        #expect(try #require(Self.scene(height: { _, n in 500 + n * 0.8 })).isEmpty)
        #expect(try #require(Self.scene(height: { _, _ in 480 })).isEmpty)
        #expect(Self.scene(height: { _, _ in nil }) == nil)
    }

    @Test func theyCheerAndTheFlagsWave() throws {
        let scene = try #require(Self.scene())
        #expect(FinishCrowd.pose(group: 2, time: 77, cheers: false) == (0, 0))
        for group in 0..<FinishCrowd.groups {
            #expect(Set((0..<100).map { FinishCrowd.pose(group: group, time: Double($0) / 60, cheers: true).index }) == [1, 2, 3])
            #expect((0..<100).allSatisfy { (0...0.071).contains(FinishCrowd.pose(group: group, time: Double($0) / 60, cheers: true).bounce) })
        }
        func high(_ pose: Int) -> Float { (0..<FinishCrowd.groups).map { FinishCrowd.people(scene, group: $0, pose: pose).positions.map(\.y).max()! }.max()! }
        #expect(high(3) > high(1) && high(1) > high(0) - 0.01)
        let triangles = (0..<FinishCrowd.groups).map { FinishCrowd.people(scene, group: $0, pose: 1).triangleCount }.reduce(0, +)
        #expect(triangles < 120_000 && triangles > 10_000)
        let one = FinishCrowd.flags(scene, shape: 0), other = FinishCrowd.flags(scene, shape: 3)
        #expect(one.positions.count == other.positions.count && one.positions != other.positions && one.triangleCount < 1500)
        // The last shape runs on into the first one.
        let last = FinishCrowd.flags(scene, shape: FinishCrowd.shapes - 1), second = FinishCrowd.flags(scene, shape: 1)
        func apart(_ a: MeshData, _ b: MeshData) -> Float { zip(a.positions, b.positions).map { simd_distance($0, $1) }.max()! }
        #expect(apart(last, one) < apart(one, second) * 1.3 && apart(one, second) < 0.2)
        #expect(FinishCrowd.clear(ahead: 600) == 0 && FinishCrowd.clear(ahead: 100) == 1 && FinishCrowd.shape(time: 1e6) < FinishCrowd.shapes)
        #expect(FinishCrowd.come(sunElevation: 30, precipitation: .none) && !FinishCrowd.come(sunElevation: -20, precipitation: .none) && !FinishCrowd.come(sunElevation: 30, precipitation: .rain))
    }
}
