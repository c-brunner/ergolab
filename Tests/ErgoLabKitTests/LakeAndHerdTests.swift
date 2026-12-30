// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Reeds, boats, and animals that move.
@Suite struct LakeAndHerdTests {
    static let lake: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(1500, 0), SIMD2(1500, 900), SIMD2(0, 900), SIMD2(0, 0)]
    static let island: [SIMD2<Double>] = [SIMD2(600, 300), SIMD2(800, 300), SIMD2(800, 500), SIMD2(600, 500), SIMD2(600, 300)]
    static let clip = (minEast: -100.0, minNorth: -100.0, maxEast: 1600.0, maxNorth: 1000.0)

    private func water() -> WaterMesh.Result {
        var data = OSMData()
        data.polygons = [OSMPolygon(landClass: .water, ring: Self.lake, holes: [Self.island])]
        return WaterMesh.build(data) { _, _ in 100 }
    }

    @Test func reedsStandInBeltsAtTheShoreAndNotEverywhere() {
        let result = water()
        #expect(result.banks.count > 1000 && result.lakes.count == 1)
        let level: (Double, Double) -> Double? = { _, _ in 100 }, away: (Double, Double) -> Double = { _, _ in 30 }
        let useful = ReedBelt.useful(result.banks + result.banks), share = Double(useful.count) / Double(result.banks.count)
        #expect(share > 0.1 && share < 0.7)
        var most = 0, all = 0
        for x in stride(from: 0.0, through: 1500, by: 50) {
            let rider = SIMD2(x, -20), reeds = ReedBelt.mesh(useful, around: rider, season: .summer, heightAt: level, wayDistance: away)
            #expect(reeds == ReedBelt.mesh(useful, around: rider, season: .summer, heightAt: level, wayDistance: away))
            most = max(most, reeds.triangleCount)
            all += reeds.triangleCount
            for p in reeds.positions {
                let x = Double(p.x), y = Double(-p.z), shore = min(abs(x), abs(y), abs(1500 - x), abs(900 - y))
                #expect(shore < 4.5 && p.y > 99.8 && p.y < 103.2 && simd_distance(SIMD2(x, y), rider) < 240)
            }
        }
        #expect(all > 0 && most < 45_000, "\(most)")
        // A blade that is there from afar is at the same place near by.
        func feet(_ rider: SIMD2<Double>) -> Set<SIMD2<Int>> {
            Set(ReedBelt.mesh(Array(useful.prefix(1)), around: rider, season: .summer, heightAt: level, wayDistance: away).positions.map { SIMD2(Int(($0.x * 2).rounded()), Int(($0.z * 2).rounded())) })
        }
        let one = useful[0].place
        #expect(!feet(one + SIMD2(0, 150)).isEmpty && feet(one + SIMD2(0, 150)).subtracting(feet(one)).count <= feet(one + SIMD2(0, 150)).count / 3)
        // None in the mountains, on the way, and where it must stay free.
        let rider = useful[useful.count / 2].place
        #expect(!ReedBelt.mesh(useful, around: rider, season: .summer, heightAt: level, wayDistance: away).isEmpty)
        #expect(ReedBelt.mesh(useful, around: rider, season: .summer, heightAt: level) { _, _ in 2 }.isEmpty)
        #expect(ReedBelt.mesh(useful, around: rider, season: .summer, heightAt: level, wayDistance: away) { _ in true }.isEmpty)
        #expect(ReedBelt.useful(result.banks.map { .init(place: $0.place, inward: $0.inward, level: 1900) }).isEmpty)
    }

    @Test func boatsStayOnFreeWater() throws {
        let lake = try #require(water().lakes.first), boats = LakeBoats.boats(on: lake, clip: Self.clip) { _, _ in 100 }
        #expect(boats.count > 2 && boats == LakeBoats.boats(on: lake, clip: Self.clip) { _, _ in 100 } && Set(boats.map(\.cell)).count == boats.count)
        for boat in boats {
            for time in stride(from: 0.0, to: 600, by: 7) {
                let now = LakeBoats.pose(boat, time: time), later = LakeBoats.pose(boat, time: time + 0.05), x = Double(now.position.x), y = Double(-now.position.z)
                #expect(x > 15 && x < 1485 && y > 15 && y < 885 && !(x > 585 && x < 815 && y > 285 && y < 515))
                #expect(abs(now.position.y - Float(lake.level)) < 0.1)
                let way = later.position - now.position, nose = now.orientation.act(SIMD3<Float>(0, 0, -1))
                #expect(simd_dot(simd_normalize(SIMD3(way.x, 0, way.z)), nose) > 0.98)
            }
            for other in boats where other != boat { #expect(simd_distance(boat.centre, other.centre) > boat.radius + other.radius + 40) }
        }
        #expect(LakeBoats.boats(on: lake, clip: Self.clip) { _, _ in 5000 }.isEmpty)
        #expect(LakeBoats.boats(on: .init(ring: [SIMD2(0, 0), SIMD2(150, 0), SIMD2(150, 150), SIMD2(0, 150)], holes: [], level: 0), clip: Self.clip) { _, _ in 0 }.isEmpty)
        let fair = SkyConditions(cloudCover: 0.3, fog: 0)
        #expect(LakeBoats.sail(sunElevation: 30, sky: fair, precipitation: .none, season: .summer) && !LakeBoats.sail(sunElevation: 30, sky: fair, precipitation: .none, season: .winter))
        #expect(!LakeBoats.sail(sunElevation: -5, sky: fair, precipitation: .none, season: .summer) && !LakeBoats.sail(sunElevation: 30, sky: fair, precipitation: .rain, season: .summer))
        for kind in [LakeBoats.Kind.sailing, .rowing] { #expect(LakeBoats.mesh(kind).triangleCount < 200 && LakeBoats.mesh(kind).positions.map(\.y).min()! < 0) }
    }

    @Test func animalsWalkWithoutJumpsAndStayNearTheirPlace() {
        for (isCow, pick) in [(true, Float(0.1)), (true, 0.5), (false, 0.2), (false, 0.9)] {
            let animal = FieldLife.Animal(isCow: isCow, foot: SIMD3(12, 5, -7), turn: 1, pick: pick)
            var last = HerdLife.pose(animal, time: 0), walked = 0.0, stood = 0
            for step in 1...6000 {
                let now = HerdLife.pose(animal, time: Double(step) / 20), moved = simd_distance(now.offset, last.offset)
                #expect(moved < 0.03 && simd_length(now.offset) <= HerdLife.roam + 0.001)
                #expect(abs(RiderMotion.angleDifference(from: Double(last.turn), to: Double(now.turn))) < 0.08 && abs(now.head - last.head) < 0.2 && abs(now.stride - last.stride) < 0.13)
                // It walks forwards.
                if moved > 0.001 {
                    let way = simd_normalize(now.offset - last.offset)
                    #expect(way.x * Double(cos(now.turn)) - way.y * Double(sin(now.turn)) > 0.97)
                }
                walked += moved
                stood += moved == 0 && now.stride == 0 ? 1 : 0
                last = now
            }
            #expect(walked > 5 && stood > 3000)
        }
    }

    @Test func thePartsOfAnAnimalMakeTheWholeOne() {
        for look in 0..<HerdLife.looks {
            let isCow = look < 3, parts = HerdLife.meshes(look: look), pick: Float = isCow ? [Float(0.1), 0.4, 0.95][look] : look == 3 ? 0.1 : 0.6
            #expect(HerdLife.look(.init(isCow: isCow, foot: .zero, turn: 0, pick: pick)) == look)
            var whole = MeshData()
            if isCow { FieldLife.addPartsOfCow(at: .zero, turn: 0, pick: (Float(look) + 0.5) / 3, isLying: false, parts: .all, grazes: true, into: &whole) } else {
                FieldLife.addPartsOfSheep(at: .zero, turn: 0, pick: pick, isLying: false, parts: .all, grazes: true, into: &whole)
            }
            #expect(parts.body.triangleCount + parts.head.triangleCount + 4 * parts.leg.triangleCount == whole.triangleCount)
            // Put together at their places they fill the same space.
            var points = parts.body.positions + parts.head.positions.map { $0 + HerdLife.neck(isCow: isCow) }
            for leg in HerdLife.legs(isCow: isCow) { points += parts.leg.positions.map { $0 + leg.place } }
            for axis in 0..<3 {
                #expect(abs(points.map { $0[axis] }.min()! - whole.positions.map { $0[axis] }.min()!) < 0.001 && abs(points.map { $0[axis] }.max()! - whole.positions.map { $0[axis] }.max()!) < 0.001)
            }
        }
    }

    @Test func everyAnimalIsDrawnOnceNearAndOnceFar() throws {
        var map = LandCoverMap(minEast: -300, minNorth: -300, maxEast: 900, maxNorth: 300)
        map.paint(OSMPolygon(landClass: .meadow, ring: [SIMD2(-300, -300), SIMD2(900, -300), SIMD2(900, 300), SIMD2(-300, 300), SIMD2(-300, -300)]))
        func build(_ moves: Bool) throws -> SceneryChunkData {
            var params = SceneryParams(season: .summer, latitude: 47, baseHeight: 0, surface: .asphalt)
            params.movesHerds = moves
            return try #require(SceneryChunk.build(route: LaneArrowTests.route, from: 0, to: 250, params: params, landCover: map) { _, _ in 100 })
        }
        let still = try build(false), moving = try build(true)
        #expect(still.herds.isEmpty && !moving.herds.isEmpty)
        #expect(moving.distant.triangleCount == still.distant.triangleCount)
        var alone = MeshData()
        for animal in moving.herds {
            if animal.isCow { FieldLife.addCow(at: animal.foot, turn: animal.turn, pick: animal.pick, isLying: false, into: &alone) } else { FieldLife.addSheep(at: animal.foot, turn: animal.turn, pick: animal.pick, isLying: false, into: &alone) }
        }
        #expect(moving.objects.triangleCount + alone.triangleCount == still.objects.triangleCount)
    }
}
