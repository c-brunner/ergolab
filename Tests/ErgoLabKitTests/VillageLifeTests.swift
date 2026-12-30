// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Testing
import simd
@testable import ErgoLabKit

/// Cats, chickens and tables beside houses, televisions behind windows, strings of lights along the eaves.
@Suite struct VillageLifeTests {
    static let route = SkyAndShoreTests.long
    static let flat: @Sendable (Double, Double) -> Double? = { _, _ in 500 }
    static let buildings = (0..<90).map { k -> OSMBuilding in
        let x = 200 + Double(k) * 100
        return OSMBuilding(ring: [SIMD2(x, 18), SIMD2(x + 12, 18), SIMD2(x + 12, 27), SIMD2(x, 27), SIMD2(x, 18)], wallHeight: 6.3, roof: .gabled, isHome: true)
    }
    static let built = BuildingMesh.build(buildings, heightAt: flat, avoiding: route)
    static func places(_ land: LandClass = .meadow, streets: [OSMStreet] = [], heightAt: @escaping (Double, Double) -> Double? = flat) -> VillagePlaces {
        var places = VillagePlaces(landClass: { _ in land }, houses: buildings.map(\.ring), route: route, heightAt: heightAt)
        places.streets = streets
        return places
    }
    static func yards(_ places: VillagePlaces, farms: [OSMBuilding] = [], snowLine: Double = 5000) -> VillageYards {
        VillageYards.make(homes: built.homes, farms: farms, from: 0, to: 20_000, snowLine: snowLine, wishes: .init(cats: true, chickens: true, tables: true, areOpen: true), places: places)
    }
    static func ground(_ p: SIMD3<Float>) -> SIMD2<Double> { SIMD2(Double(p.x), Double(-p.z)) }

    @Test func homesKnowTheirWindowsAndEaves() {
        let homes = Self.built.homes
        #expect(homes.count == 90 && homes.flatMap(\.eaves) == Self.built.eaves)
        let glass = [ObjectPalette.Index.window, ObjectPalette.Index.windowLit].map { ObjectPalette.uv($0).x }
        // Every window is where its glass is drawn, on the outside.
        for (building, home) in zip(Self.buildings, homes).prefix(12) {
            let mesh = BuildingMesh.build([building], heightAt: Self.flat).mesh
            func key(_ p: SIMD3<Float>) -> SIMD3<Int> { SIMD3(Int((p.x * 20).rounded()), Int((p.y * 20).rounded()), Int((p.z * 20).rounded())) }
            var corners = Set<SIMD3<Int>>()
            for (p, uv) in zip(mesh.positions, mesh.uvs) where glass.contains(uv.x) { corners.insert(key(p)) }
            #expect(home.windows.count > 4)
            for window in home.windows {
                let side = SIMD3<Float>(-window.outward.z, 0, window.outward.x) * 0.5
                #expect(corners.contains(key(window.centre + side + SIMD3<Float>(0, 0.65, 0))))
                #expect(!PolygonTriangulator.contains(home.ring, Self.ground(window.centre)) && PolygonTriangulator.contains(home.ring, Self.ground(window.centre - window.outward)))
                #expect(home.isSomebodyIn || !window.isLit)
            }
        }
        // Barns and farms are known from the tag that was asked for anyway.
        let ring = Self.buildings[0].ring
        #expect(OverpassParser.building(tags: ["building": "barn"], ring: ring)?.isFarm == true && OverpassParser.building(tags: ["building": "farm"], ring: ring)?.isFarm == true)
        #expect(OverpassParser.building(tags: ["building": "house"], ring: ring)?.isFarm == false && OverpassParser.building(tags: ["building": "chapel"], ring: ring)?.isFarm == false)
    }

    @Test func televisionsRunInTheEveningAndNeverFlash() {
        func share(_ hour: Double, _ sun: Double = -20) -> Double { Televisions.share(solarHour: hour, sunElevation: sun) }
        #expect(share(20) == 1 && share(23) < 1 && share(23) > 0 && share(0.2) > 0 && share(1) == 0 && share(5) == 0 && share(12, 40) == 0 && share(18, 10) == 0)
        func rooms(_ share: Double) -> [Televisions.Room] { Televisions.rooms(homes: Self.built.homes, route: Self.route, from: 0, to: 20_000, share: share) }
        let all = rooms(1)
        #expect(all.count > 5 && all.count <= Televisions.limit && rooms(0.3).count < all.count && rooms(0).isEmpty && all == rooms(1))
        #expect(all.flatMap(\.windows).allSatisfy { !$0.isLit && $0.outward.z > 0.2 && $0.storey < 2 })          // (the way is south of the houses)
        #expect(Televisions.mesh(all).triangleCount == 2 * all.flatMap(\.windows).count)
        // Soft and irregular: at most two thirds of the light in a second (a flash is much faster), always on, and no two rooms alike.
        for own in 0..<Televisions.numbers {
            let lights = (0..<3600).map { Televisions.light(own: own, time: Double($0) / 60) }
            #expect(lights.min()! > 0.15 && lights.max()! <= 1.001 && lights.max()! - lights.min()! > 0.4)
            #expect(zip(lights, lights.dropFirst()).allSatisfy { abs($0 - $1) * 60 < 0.75 })
            // Ups and downs in a minute: fewer than one a second.
            let turns = zip(zip(lights, lights.dropFirst()), lights.dropFirst(2)).count { ($0.1 - $0.0) * ($1 - $0.1) < 0 }
            #expect(turns < 90)
        }
        #expect(abs(Televisions.light(own: 1, time: 7) - Televisions.light(own: 2, time: 7)) > 0.001)
    }

    @Test func lightsHangAlongSomeEavesInWinter() {
        func shine(_ season: LiveSeason, _ hour: Double, _ sun: Double) -> Bool { EaveLights.shine(season: season, solarHour: hour, sunElevation: sun) }
        #expect(shine(.winter, 18, -15) && shine(.winter, 16.6, -2) && !shine(.winter, 23.2, -60) && !shine(.winter, 6, -10) && !shine(.winter, 12.5, 20) && !shine(.summer, 22, -15) && !shine(.autumn, 20, -20))
        let strings = EaveLights.lamps(homes: Self.built.homes, route: Self.route, from: 0, to: 20_000)
        #expect(strings.count > 8 && strings.count < 40 && strings.map(\.count).reduce(0, +) <= EaveLights.limit)
        for lamps in strings {
            let home = Self.built.homes.min { simd_distance($0.middle, Self.ground(lamps[0])) < simd_distance($1.middle, Self.ground(lamps[0])) }!
            for lamp in lamps {
                // Outside of the board, a little above its lower edge.
                let line = home.eaves.min { a, b in simd_distance((a.a + a.b) / 2, lamp) < simd_distance((b.a + b.b) / 2, lamp) }!, along = simd_normalize(line.b - line.a), d = lamp - line.a
                #expect(abs(simd_length(d - along * simd_dot(d, along)) - 0.0707) < 0.002 && lamp.y > line.a.y + 0.04)
                #expect(simd_distance(Self.ground(lamp), home.middle) > simd_distance(Self.ground(line.a + along * simd_dot(d, along)), home.middle))
            }
        }
        #expect(EaveLights.mesh(strings[0]).triangleCount == 2 * strings[0].count)
        for kind in HouseLightGraph.Kind.allCases {
            let text = HouseLightGraph.usda(kind)
            #expect(HouseLightGraph.Input.allCases.allSatisfy { text.contains("<\(HouseLightGraph.materialPath).inputs:\($0.rawValue)>") } && text.contains("ND_time_float") == (kind == .television))
        }
    }

    @Test func thingsBesideHousesHaveRoom() {
        let all = Self.yards(Self.places())
        #expect(all.tables.count == GardenTables.limit && all.cats.count >= 5 && all.cats.count <= HouseCat.perPiece && all.flocks.count >= 2 && all.flocks.count <= Chickens.perPiece && !all.isOpen)
        let again = Self.yards(Self.places())
        #expect(again.tables == all.tables && again.cats == all.cats && again.flocks == all.flocks)
        let round = all.tables.map { (Self.ground($0.foot), GardenTables.radius) } + all.flocks.map { (Self.ground($0.centre), Double(Chickens.radius)) }
        for (n, one) in round.enumerated() {
            #expect(!Self.buildings.contains { WaterBirds.isNear($0.ring, one.0, one.1) } && Self.route.distanceToRoute(east: one.0.x, north: one.0.y) > 3.5 + 2 + one.1)
            #expect(round[(n + 1)...].allSatisfy { simd_distance($0.0, one.0) > $0.1 + one.1 })
        }
        for cat in all.cats {
            #expect(cat.path.count >= 2 && cat.path.count <= 6 && cat.path.allSatisfy { p in Self.buildings.contains { WaterBirds.isNear($0.ring, Self.ground(p), 0.6) } && !Self.buildings.contains { WaterBirds.isNear($0.ring, Self.ground(p), 0.4) } })
        }
        // Not without heights, in a field or a lake, on a slope, on a street in front of the houses, or in the laundry.
        #expect(Self.yards(Self.places { _, _ in nil }).isOpen)
        for bad in [Self.places(.farmland), Self.places(.water), Self.places { _, _ in nil }] { let none = Self.yards(bad); #expect(none.tables.isEmpty && none.cats.isEmpty && none.flocks.isEmpty) }
        let steep = Self.yards(Self.places { east, north in 500 + north * 0.4 })
        #expect(steep.tables.isEmpty && steep.flocks.isEmpty)
        let street = OSMStreet(kind: .minor, points: [SIMD2(0, 13), SIMD2(20_000, 13)]), beside = Self.yards(Self.places(streets: [street]))
        #expect(beside.tables.allSatisfy { $0.foot.z < -17 || $0.foot.z > 0 } && beside.flocks.allSatisfy { $0.centre.z < -17 })
        // Not in a brook (unless it runs in a pipe).
        var wet = Self.places(), piped = wet
        wet.streams = [OSMWaterway(width: 2, points: [SIMD2(0, 14), SIMD2(20_000, 14)])]
        piped.streams = [OSMWaterway(width: 2, points: [SIMD2(0, 14), SIMD2(20_000, 14)], isCovered: true)]
        #expect(Self.yards(wet).tables.allSatisfy { abs($0.foot.z + 14) > 1 + Float(GardenTables.radius) } && Self.yards(piped).tables == all.tables)
        var hung = Self.places()
        hung.laundry = [YardLife.Line(a: SIMD3(0, 500, -14), b: SIMD3(20_000, 500, -14), own: 1)]
        #expect(Self.yards(hung).tables.allSatisfy { abs($0.foot.z + 14) > 2 })
        // No chickens in the snow; more beside farms than beside houses.
        #expect(Self.yards(Self.places(), snowLine: 400).flocks.isEmpty)
        #expect(Self.yards(Self.places(.urban)).flocks.isEmpty && !Self.yards(Self.places(.urban), farms: Self.buildings).flocks.isEmpty)
    }

    @Test func seasonsAndHours() {
        #expect(GardenTables.standOutside(season: .summer, precipitation: .none) && !GardenTables.standOutside(season: .summer, precipitation: .rain) && !GardenTables.standOutside(season: .spring, precipitation: .none))
        #expect(GardenTables.areOpen(sunElevation: 30) && !GardenTables.areOpen(sunElevation: 3))
        #expect(HouseCat.isOut(sunElevation: -3, precipitation: .none) && !HouseCat.isOut(sunElevation: -12, precipitation: .none) && !HouseCat.isOut(sunElevation: 30, precipitation: .rain) && !HouseCat.isOut(sunElevation: 30, precipitation: .snow))
        #expect(Chickens.areOut(sunElevation: 20, season: .summer, precipitation: .none) && !Chickens.areOut(sunElevation: 20, season: .winter, precipitation: .none) && !Chickens.areOut(sunElevation: -2, season: .summer, precipitation: .none) && !Chickens.areOut(sunElevation: 20, season: .summer, precipitation: .rain))
        for isOpen in [true, false] {
            var mesh = MeshData()
            GardenTables.add(.init(foot: .zero, slope: .zero, own: 3), isOpen: isOpen, into: &mesh)
            let y = mesh.positions.map(\.y), wide = mesh.positions.filter { $0.y > 1.1 }.map { hypot($0.x, $0.z) }.max()!
            #expect(y.min()! > -0.2 && y.max()! > 2.4 && y.max()! < 2.7 && mesh.triangleCount < 500 && (isOpen ? wide > 1.3 : wide < 0.2) && mesh.positions.allSatisfy { hypot($0.x, $0.z) < Float(GardenTables.radius) })
        }
    }

    @Test func aCatRestsAndWalksAndWatches() {
        for own in [Float(0.1), 0.5, 0.9] {
            let cat = HouseCat(cell: .zero, path: (0..<5).map { SIMD3(Float($0), 500 + Float($0) * 0.1, -17) }, outward: SIMD3(0, 0, 1), own: own)
            var before = cat.pose(time: 0), rested = 0, frames = Set<Int>()
            for k in 1..<9000 {
                let pose = cat.pose(time: Double(k) / 30), step = simd_distance(pose.position, before.position)
                #expect(step < 0.05 && pose.position.x > -0.01 && pose.position.x < 4.01 && abs(pose.position.y - 500 - pose.position.x * 0.1) < 0.001)
                // No jumps in how it stands and where it looks.
                #expect(abs(pose.rise - before.rise) < 0.12 && simd_length((pose.heading.inverse * before.heading).imag) < 0.12 && simd_distance(pose.neck, before.neck) < 0.05)
                if pose.walked != nil, step > 0.001 { #expect(simd_dot(pose.heading.act(SIMD3(0, 0, -1)), simd_normalize(pose.position - before.position)) > 0.95) }
                if pose.rise == 0 { rested += 1 }
                frames.insert(pose.body)
                #expect(pose.body < HouseCat.headMesh && pose.tail < 2 * HouseCat.steps)
                before = pose
            }
            #expect(rested > 5000 && frames.count >= HouseCat.stride + HouseCat.steps)
            // It follows a rider who passes with its head, softly.
            let pose = cat.pose(time: 1), ahead = pose.position + pose.heading.act(SIMD3(0, 0, -1)) * 8, right = pose.heading.act(SIMD3(1, 0, 0))
            #expect(cat.gaze(pose, rider: ahead - right * 6, time: 1).x > 0.4 && cat.gaze(pose, rider: ahead + right * 6, time: 1).x < -0.4 && abs(cat.gaze(pose, rider: ahead + right * 60, time: 1).x) <= 0.5)
            var look = SIMD2<Float>()
            for k in 0..<120 {
                let next = HouseCat.follow(look, cat.gaze(pose, rider: ahead + right * (Float(k) * 0.15 - 9), time: 1), dt: 1 / 30)
                #expect(simd_distance(look, next) < 0.09)
                look = next
            }
            #expect(look.x < -0.3)
        }
        for look in 0..<HouseCat.looks {
            let bodies = HouseCat.bodies(look: look), head = HouseCat.head(look: look), tails = HouseCat.tails(look: look)
            #expect(bodies.count == HouseCat.headMesh && tails.count == 2 * HouseCat.steps)
            for mesh in bodies { let y = mesh.positions.map(\.y); #expect(y.min()! > -0.012 && y.min()! < 0.01 && y.max()! < 0.42 && mesh.triangleCount + head.triangleCount + tails[0].triangleCount < 1600) }
        }
        let cat = HouseCat(cell: .zero, path: [.zero, SIMD3(1, 0, 0)], outward: SIMD3(0, 0, 1), own: 0.3)
        #expect(HouseCat.after(cat, next: nil, away: 40) == cat && HouseCat.after(cat, next: nil, away: 110) == nil && HouseCat.after(cat, next: cat, away: 130) == nil && HouseCat.clear(away: HouseCat.fades) == 0)
    }

    @Test func chickensScatterButStayInTheirYard() {
        let yard = Chickens.Yard(cell: .zero, centre: SIMD3(100, 500, -20), slope: SIMD2(0.1, -0.05), own: 77)
        var flock = Chickens(yard: yard), frames = Set<Int>()
        #expect(flock.birds.count >= 5 && flock.birds.count <= 7 && flock.birds.count { $0.look == 0 } == 1)
        func run(_ seconds: Double, rider: SIMD3<Float>) {
            for _ in 0..<Int(seconds * 30) {
                let before = flock.birds
                flock.step(1 / 30, rider: rider)
                for (a, b) in zip(before, flock.birds) {
                    #expect(simd_distance(a.place, b.place) < 0.09 && simd_length(b.place) <= Chickens.radius + 0.001 && b.frame < Chickens.frames && abs(remainder(a.heading - b.heading, 2 * .pi)) < 0.31)
                    frames.insert(b.frame)
                }
            }
        }
        run(90, rider: SIMD3(400, 500, -20))
        #expect(frames == Set(0..<Chickens.frames))
        // The rider comes from the west: they run to the east, and calm down later.
        let west = flock.birds.map(\.place.x).reduce(0, +) / Float(flock.birds.count)
        run(2.5, rider: SIMD3(93, 500, -20))
        #expect(flock.birds.map(\.place.x).reduce(0, +) / Float(flock.birds.count) > west + 0.4)
        for bird in flock.birds { let p = flock.position(bird); #expect(abs(p.y - 500 - 0.1 * bird.place.x - 0.05 * bird.place.y) < 0.001 && simd_distance(p, yard.centre) < 3.5) }
        #expect(Chickens.stays(yard, next: nil, away: 50) && !Chickens.stays(yard, next: nil, away: 140) && Chickens.stays(yard, next: yard, away: 140) && !Chickens.stays(yard, next: yard, away: 170))
        for look in 0..<Chickens.looks {
            for mesh in Chickens.meshes(look: look) { let y = mesh.positions.map(\.y); #expect(y.min()! > -0.02 && y.min()! < 0.02 && y.max()! > 0.24 && y.max()! < 0.56 && mesh.triangleCount < 1000) }
        }
    }
}
