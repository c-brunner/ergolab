// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
import simd
@testable import ErgoLabKit

@Suite struct WaterMirrorTests {
    /// A camera at `eye` that looks at `target`, as RealityKit has it: looks along -z.
    private func camera(_ eye: SIMD3<Float>, at target: SIMD3<Float>, roll: Float = 0) -> simd_float4x4 {
        let back = simd_normalize(eye - target), flat = simd_normalize(simd_cross([0, 1, 0], back))
        let right = simd_quatf(angle: roll, axis: back).act(flat)
        return simd_float4x4(SIMD4(right, 0), SIMD4(simd_cross(back, right), 0), SIMD4(back, 0), SIMD4(eye, 1))
    }

    /// Where the rider's camera shows a place: 0 ... 1 from the left and from the top.
    private func seen(_ p: SIMD3<Float>, _ camera: simd_float4x4, fieldOfView: Float, aspect: Float) -> SIMD2<Float> {
        let q = camera.inverse * SIMD4(p, 1), t = tan(fieldOfView * .pi / 360)
        return SIMD2(0.5 + q.x / -q.z / t / aspect / 2, 0.5 - q.y / -q.z / t / 2)
    }

    @Test func theFootOfAMirroredTreeMeetsTheRealOne() throws {
        for roll in [Float(0), 0.1] {
            let place = camera([20, 107, 5], at: [30, 101, -60], roll: roll)
            let view = try #require(WaterMirror.View(camera: place, level: 100, fieldOfView: 60, aspect: 0.46))
            #expect(view.eye == [20, 93, 5] && abs(simd_determinant(view.transform) - 1) < 1e-4)
            // A place on the water lies in both pictures at the same height from the other end.
            let foot = SIMD3<Float>(33, 100, -80), real = seen(foot, place, fieldOfView: 60, aspect: 0.46), mirrored = try #require(view.coordinate(of: foot))
            #expect(abs(real.x - mirrored.x) < 1e-4 && abs(real.y - (1 - mirrored.y)) < 1e-4)
            // The top of a tree is seen at the place on the water where the line from the mirrored eye to it comes through.
            let top = foot + [0, 12, 0], share = (100 - view.eye.y) / (top.y - view.eye.y), on = view.eye + (top - view.eye) * share
            let a = try #require(view.coordinate(of: top)), b = try #require(view.coordinate(of: on))
            #expect(simd_distance(a, b) < 1e-4)
            #expect(seen(on, place, fieldOfView: 60, aspect: 0.46).y > real.y)          // (below the foot: it stands on its head)
        }
    }

    @Test func theProjectionIsThatOfTheRows() throws {
        let view = try #require(WaterMirror.View(camera: camera([0, 5, 0], at: [10, 3, -50]), level: 0, fieldOfView: 60, aspect: 1.5, wider: 1.1))
        for p in [SIMD3<Float>(12, 8, -70), [-5, 1, -30], [400, 90, -2000]] {
            let clip = view.projection(near: 0.3) * view.transform.inverse * SIMD4(p, 1), uv = try #require(view.coordinate(of: p))
            #expect(abs(clip.x / clip.w / 2 + 0.5 - uv.x) < 1e-3 && abs(0.5 - clip.y / clip.w / 2 - uv.y) < 1e-3 && clip.z / clip.w > 0 && clip.z / clip.w < 1)
        }
    }

    @Test func noPictureFromUnderWaterOrOfTheSkyAlone() {
        #expect(WaterMirror.View(camera: camera([0, 5, 0], at: [0, 5, -50]), level: 6, fieldOfView: 60, aspect: 1) == nil)
        #expect(WaterMirror.View(camera: camera([0, 50, 0], at: [0, 100, -10]), level: 0, fieldOfView: 60, aspect: 0.5) == nil)
        #expect(WaterMirror.View(camera: camera([0, 50, 0], at: [0, 0, -1]), level: 0, fieldOfView: 60, aspect: 0.5) != nil)          // (straight down: the sky above)
    }

    @Test func theNearestLargeLakeInSight() {
        func lake(_ x: Double, _ y: Double, _ size: Double, _ level: Double) -> LakeBoats.Lake {
            .init(ring: [SIMD2(x, y), SIMD2(x + size, y), SIMD2(x + size, y + size), SIMD2(x, y + size)], holes: [], level: level)
        }
        func level(_ lakes: [LakeBoats.Lake], _ towards: SIMD2<Double> = [0, 1]) -> Double? {
            WaterMirror.lake(lakes, eye: .zero, height: 10, towards: towards, halfAngle: 0.5)?.level
        }
        let near = lake(-50, 100, 100, 1), far = lake(-200, 600, 400, 2), pond = lake(-5, 20, 10, 3), behind = lake(-50, -200, 100, 4), high = lake(-50, 50, 100, 12)
        #expect(level([far, near, pond, behind, high]) == 1)
        #expect(level([far, pond, behind, high]) == 2)
        #expect(level([far, near, behind], [0, -1]) == 4)
        #expect(level([pond, high]) == nil && level([]) == nil)
        #expect(level([lake(-2000, -2000, 4000, 5), near]) == 5)          // (the ride is on it: a causeway)
        #expect(level([lake(0, 9000, 500, 6)]) == nil)
    }

    @Test func calmDaysHaveCalmWaterAndIceDoesNotMirror() {
        let calm = WaterMirror.ripple(cloudCover: 0, precipitation: .none, isStorm: false), grey = WaterMirror.ripple(cloudCover: 1, precipitation: .none, isStorm: false)
        let rain = WaterMirror.ripple(cloudCover: 1, precipitation: .rain, isStorm: false), storm = WaterMirror.ripple(cloudCover: 1, precipitation: .rain, isStorm: true)
        #expect(calm < grey && grey < rain && rain < storm)
        #expect(!WaterMirror.isOpen(season: .winter) && WaterMirror.isOpen(season: .summer))
        #expect(WaterMirror.shows(top: 110, level: 100, reach: 5, away: 300) && !WaterMirror.shows(top: 100.2, level: 100, reach: 50, away: 10) && !WaterMirror.shows(top: 110, level: 100, reach: 1, away: 800))
    }

    @Test func onlyTheWetRoadHasTheSkyInIt() {
        for lit in [false, true] {
            let dry = RoadGraph.usda(lit: lit), wet = GraphText(RoadGraph.usda(lit: lit, mirrors: true), material: RoadGraph.materialPath)
            #expect(!dry.contains(ReflectionGraph.wetRoadPrefix))
            #expect(wet.isWhole)
            #expect(wet.targets.contains("\(RoadGraph.materialPath).inputs:\(ReflectionGraph.wetRoadPrefix)sky") && wet.targets.contains("\(RoadGraph.materialPath).inputs:clouds"))
        }
    }
}
