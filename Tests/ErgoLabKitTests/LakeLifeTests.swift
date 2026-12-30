// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
import simd
@testable import ErgoLabKit

/// Water lilies and paddlers.
@Suite struct LakeLifeTests {
    static let ring: [SIMD2<Double>] = [SIMD2(0, 20), SIMD2(6000, 20), SIMD2(6000, 900), SIMD2(0, 900)]
    static let lake = LakeBoats.Lake(ring: ring, holes: [], level: 440, key: LakeKey(ring: ring))
    static let clip = (minEast: 0.0, minNorth: 0.0, maxEast: 6000.0, maxNorth: 1000.0)
    static let banks = (1..<1499).map { ReedBelt.Bank(place: SIMD2(Double($0) * 4, 20), inward: SIMD2(0, 1), level: 440) }

    static func patches(birds: [WaterBirds.Group] = [], obstacles: [[SIMD2<Double>]] = [], isKnown: Bool = true, ground: Double? = 438, way: Double = 25) -> [WaterLilies.Patch] {
        WaterLilies.patches(on: lake, banks: banks, birds: birds, herons: [], obstacles: obstacles, isKnown: { _ in isKnown }, heightAt: { _, _ in ground }, wayDistance: { _, _ in way })
    }

    @Test func liliesLieNearTheShore() {
        let all = Self.patches()
        #expect(all.count > 20 && Set(all.map(\.cell)).count == all.count && all == Self.patches())
        for patch in all {
            let mesh = WaterLilies.mesh(patch, blooms: true), leaves = WaterLilies.mesh(patch, blooms: false)
            // On the water, above the glitter, none on land or among the reeds.
            #expect(mesh.positions.allSatisfy { -($0.z + patch.centre.z) > 20.5 && -($0.z + patch.centre.z) < 28 && $0.y > 0.08 && $0.y < 0.35 })
            #expect(mesh.triangleCount < 2600 && leaves.triangleCount > 250 && leaves.triangleCount < mesh.triangleCount && ReedBelt.thickness(at: SIMD2(Double(patch.centre.x), 20)) < 0.05)
            #expect((0..<100).allSatisfy { simd_length(WaterLilies.drift(patch, time: Double($0))) < 0.06 })
        }
        #expect(Self.patches(isKnown: false).isEmpty && Self.patches(ground: nil).isEmpty && Self.patches(ground: 440.2).isEmpty && Self.patches(way: 140).isEmpty)
        let first = SIMD2(Double(all[0].centre.x), Double(-all[0].centre.z)), swan = WaterBirds.Group(cell: .zero, birds: [.init(kind: .swan, centre: all[0].centre, reach: 1, own: 0)])
        #expect(!Self.patches(birds: [swan]).contains(all[0]) && !Self.patches(obstacles: [[first, first + SIMD2(0, 20)]]).contains(all[0]))
        #expect(WaterLilies.grow(dayOfYear: 200, season: .summer, latitude: 47) && !WaterLilies.grow(dayOfYear: 20, season: .winter, latitude: 47) && !WaterLilies.grow(dayOfYear: 110, season: .spring, latitude: 47) && !WaterLilies.grow(dayOfYear: 290, season: .autumn, latitude: 47))
        #expect(WaterLilies.grow(dayOfYear: 18, season: .summer, latitude: -40) && WaterLilies.grow(dayOfYear: 145, season: .spring, latitude: 47) && !WaterLilies.bloom(season: .autumn))
        #expect(WaterLilies.clear(away: WaterLilies.fades) == 0 && WaterLilies.clear(away: 60) == 1)
    }

    @Test func aRiverIsNoLake() {
        let river = LakeBoats.Lake(ring: [SIMD2(0, 0), SIMD2(3000, 0), SIMD2(3000, 250), SIMD2(0, 250)], holes: [], level: 200), line = (0...30).map { SIMD2(Double($0) * 100, 120.0) }
        #expect(!WaterLilies.isStill(river, rivers: [line]) && WaterLilies.isStill(river, rivers: []) && WaterLilies.isStill(river, rivers: [[SIMD2(2900, 120), SIMD2(3500, 120)]]))
        #expect(WaterLilies.isStill(Self.lake, rivers: [line.map { $0 + SIMD2(0, 200) }]))
    }

    @Test func paddlersStayOnFreeWater() {
        let boats = LakeBoats.boats(on: Self.lake, clip: Self.clip) { _, _ in 100 }, taken = Set(boats.map(\.cell))
        func groups(obstacles: [[SIMD2<Double>]] = [], isKnown: Bool = true) -> [Paddlers.Group] {
            Paddlers.groups(on: Self.lake, clip: Self.clip, boats: taken, obstacles: obstacles, isKnown: { _ in isKnown }) { _, north in north }
        }
        let all = groups()
        #expect(all.count > 8 && all.contains { $0.boats.count == 2 } && all.contains { $0.boats.count == 1 } && all.allSatisfy { !taken.contains($0.cell) } && groups(isKnown: false).isEmpty && !boats.isEmpty)
        for group in all {
            for t in stride(from: 0.0, to: 400, by: 1.7) {
                let places = group.boats.map { LakeBoats.pose($0, time: t).position }
                for p in places {
                    #expect(-p.z > 38 && -p.z < 882 && p.x > 18 && p.x < 5982)
                    for boat in boats { #expect(simd_distance(LakeBoats.pose(boat, time: t).position, p) > 20) }
                }
                if places.count == 2 { let d = simd_distance(places[0], places[1]); #expect(d > 4 && d < 12) }
            }
        }
        let pier = [all[0].boats[0].centre].map { SIMD2(Double($0.x), Double(-$0.z)) }.flatMap { [$0, $0 + SIMD2(5, 0)] }
        #expect(!groups(obstacles: [pier]).contains(all[0]))
        let fair = WeatherChoice.clear.conditions
        #expect(Paddlers.areOut(season: .summer, sunElevation: 40, sky: fair, precipitation: .none) && !Paddlers.areOut(season: .spring, sunElevation: 40, sky: fair, precipitation: .none) && !Paddlers.areOut(season: .summer, sunElevation: 5, sky: fair, precipitation: .none))
        #expect(!Paddlers.areOut(season: .summer, sunElevation: 40, sky: WeatherChoice.overcast.conditions, precipitation: .none) && !Paddlers.areOut(season: .summer, sunElevation: 40, sky: fair, precipitation: .rain))
    }

    @Test func theyGlideForwardWithTheWakeBehind() {
        let all = Paddlers.groups(on: Self.lake, clip: Self.clip, boats: []) { _, north in north }
        #expect(all.contains { $0.boats[0].turn < 0 } && all.contains { $0.boats[0].turn > 0 })
        for group in all {
            for t in [0.0, 13, 57] {
                for boat in group.boats {
                    let pose = LakeBoats.pose(boat, time: t), way = LakeBoats.pose(boat, time: t + 0.5).position - pose.position, ahead = pose.orientation.act([0, 0, -1])
                    #expect(simd_dot(simd_normalize(way), ahead) > 0.95 && simd_length(way) > 0.35 && simd_length(way) < 0.65)
                    let end = boat.centre + BoatWake.turn(boat, time: t).act(BoatWake.mesh(boat).positions.last!)
                    #expect(simd_dot(end - pose.position, ahead) < -4)
                }
                // The second one follows the first.
                if group.boats.count == 2 {
                    let first = LakeBoats.pose(group.boats[0], time: t), second = LakeBoats.pose(group.boats[1], time: t)
                    #expect(simd_dot(second.position - first.position, first.orientation.act([0, 0, -1])) < -4)
                }
            }
        }
    }

    @Test func theyPaddleOnBothSides() {
        var seen: [Int] = []
        for k in 0..<1600 { let f = Paddlers.frame(time: Double(k) / 100, own: 0); if seen.last != f { seen.append(f) } }
        #expect(Set(seen) == Set(0..<Paddlers.frames))
        for f in 0..<(Paddlers.strokeFrames + Paddlers.changeFrames) {
            let p = Paddlers.paddle(frame: f), mesh = Paddlers.mesh(frame: f, look: 0), mirrored = Paddlers.mesh(frame: f + Paddlers.frames / 2, look: 0)
            #expect(abs(simd_distance(p.blade, p.knob) - Paddlers.shaft) < 0.01)
            // The arms are long enough for the hands.
            let neck = SIMD3<Float>(0.03 * p.bend, 0.125 + 1.41 - 0.1 * p.bend, -0.03 - 0.12 * p.bend)
            #expect(simd_distance(neck + SIMD3(0.185, -0.06, 0), p.right) < 0.72 && simd_distance(neck + SIMD3(-0.185, -0.06, 0), p.left) < 0.72, "\(f): \(simd_distance(neck + SIMD3(0.185, -0.06, 0), p.right)) \(simd_distance(neck + SIMD3(-0.185, -0.06, 0), p.left))")
            #expect(mesh.triangleCount < 2200 && mesh.positions.map(\.y).max()! < 2.5 && mirrored.positions.map(\.x) == mesh.positions.map { -$0.x })
            for m in [mesh, mirrored] {
                let t = stride(from: 0, to: m.indices.count, by: 3).count { n in let q = (0..<3).map { m.positions[Int(m.indices[n + $0])] }; return simd_dot(simd_cross(q[1] - q[0], q[2] - q[0]), m.normals[Int(m.indices[n])]) < -1e-7 }
                #expect(t < m.triangleCount / 20)
            }
        }
        // The blade is in the water while it goes back, and above it while it goes forward.
        let blades = (0..<Paddlers.strokeFrames).map { Paddlers.paddle(frame: $0).blade }
        for (a, b) in zip(blades, blades.dropFirst()) where b.z > a.z + 0.02 { #expect(a.y < -0.2 && b.y < -0.2) }
        #expect(blades.contains { $0.y > 0.1 } && zip(blades, blades.dropFirst()).allSatisfy { simd_distance($0, $1) < 0.45 })
    }

    @Test func everyLakeCountsOnce() {
        let route = SkyAndShoreTests.long
        func find(_ lakes: [LakeBoats.Lake], missing: [Int] = []) -> (lilies: [WaterLilies.Patch], paddlers: [Paddlers.Group]) {
            LakeLife.find(.init(route: route, lakes: lakes, rivers: [], birds: [], herons: [], houses: [], piers: [], missing: missing), around: SIMD2(3000, 0), lilies: true, paddlers: true) { _, _ in 438 }
        }
        var again = Self.lake
        again.level += 0.01
        let one = find([Self.lake]), two = find([Self.lake, again])
        #expect(!one.lilies.isEmpty && !one.paddlers.isEmpty && one.lilies == two.lilies && one.paddlers == two.paddlers && one.lilies.count <= WaterLilies.limit && one.paddlers.count <= Paddlers.limit)
        #expect(find([Self.lake], missing: [2, 3]).lilies.isEmpty)
        #expect(LakeLife.level(of: Self.lake.key, in: [again], before: 1) == Float(again.level) && LakeLife.level(of: nil, in: [again], before: 1) == 1)
    }
}
