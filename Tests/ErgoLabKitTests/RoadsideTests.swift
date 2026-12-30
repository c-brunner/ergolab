// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Snow poles, the shine of reflectors, large vehicles and parked cars.
@Suite struct RoadsideTests {
    private static let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13))
    private static func route(_ points: [SIMD2<Double>]) -> LocalRoute {
        LocalRoute(points: points.map { let g = frame.geo(east: $0.x, north: $0.y); return GeoPoint(latitude: g.latitude, longitude: g.longitude) }, frame: frame)
    }
    private static let straight = route(stride(from: 0.0, through: 3000, by: 20).map { SIMD2($0, 0) })
    /// East, half a circle of a radius to the left, and back west.
    private static func hairpin(_ radius: Double, length: Double = 600) -> LocalRoute {
        var points = stride(from: 0.0, to: length, by: 10).map { SIMD2($0, 0) }
        let steps = max(Int(.pi * radius / 3), 6)
        points += (0...steps).map { let a = Double($0) / Double(steps) * .pi; return SIMD2(length + sin(a) * radius, radius - cos(a) * radius) }
        points += stride(from: 10.0, through: length, by: 10).map { SIMD2(length - $0, 2 * radius) }
        return route(points)
    }
    private static let road = RouteSurfaces(fallback: .asphalt)

    // MARK: Marker posts and their shine

    @Test func theMarkerPostsAreWhereTheSceneryHasThem() throws {
        let surfaces = RouteSurfaces(fallback: .asphalt, runs: [.init(start: 0, end: 700, surface: .asphalt, width: 6), .init(start: 700, end: 900, surface: .gravelPath, width: 2), .init(start: 900, end: 3000, surface: .asphalt, width: 6)])
        // The ground falls away on the right for some way.
        let ground: (Double, Double) -> Double? = { x, y in 500 + x * 0.03 - (x > 200 && x < 420 && y < -4 ? 8 : 0) }
        for (start, end) in [(0.0, 500.0), (500, 1000)] {
            let data = try #require(SceneryChunk.build(route: Self.straight, from: start, to: end, params: SceneryParams(season: .winter, latitude: 47, baseHeight: 0, surface: .asphalt, surfaces: surfaces), heightAt: ground))
            let uv = ObjectPalette.uv(ObjectPalette.Index.reflector), shining = zip(data.objects.positions, data.objects.uvs).filter { $0.1 == uv }.map(\.0)
            let posts = RoadPosts.markers(route: Self.straight, from: start, to: end, surfaces: surfaces, levels: RoadLevels(), heightAt: ground)
            #expect(!posts.isEmpty && !shining.isEmpty)
            for post in posts { #expect(shining.contains { simd_distance($0, post.foot + SIMD3(0, RoadPosts.reflector, 0)) < 0.12 }, "\(post)") }
            for p in shining { #expect(posts.contains { simd_distance(p, $0.foot + SIMD3(0, RoadPosts.reflector, 0)) < 0.12 }) }
        }
    }

    @Test func aReflectorShinesFromSomeDistanceAndFadesWhenItIsPassed() {
        let post = SIMD3<Float>(3.7, 0.9, 0), ahead = SIMD3<Float>(0, 0, -1)
        func shine(_ away: Float, _ forward: SIMD3<Float> = SIMD3(0, 0, -1)) -> Float { RoadPosts.shine(at: post, lamp: SIMD3(1.5, 0.9, away), forward: forward, reach: RoadPosts.bikeReach) }
        #expect(shine(45) > 0.9 && shine(120) == 0 && shine(-10) == 0 && shine(2) == 0 && shine(45, -ahead) == 0 && shine(45, SIMD3(1, 0, 0)) == 0)
        var last = shine(140)
        for step in 0..<1500 { let now = shine(140 - Float(step) * 0.1); #expect(abs(now - last) < 0.04); last = now }
        #expect(last == 0)
    }

    @Test func reflectorsAreDarkWithoutALamp() {
        typealias I = ObjectPalette.Index
        let night = ObjectPalette.shadedRGBA(season: .summer, factor: 0.2, night: 1), dark = RoadPosts.darken(table: night)
        for index in 0..<night.count { #expect(dark[index] == ((index / 4) % ObjectPalette.count == I.reflector ? night[index - (I.reflector - I.postRed) * 4] : night[index])) }
        let glow = RoadPosts.glow(), size = RoadPosts.glowSize
        #expect(glow.count == size * size * 4 && glow[3] < 3 && glow[(size / 2 * size + size / 2) * 4 + 3] > 240)
    }

    // MARK: Snow poles

    @Test func polesStandAtEvenDistancesOnlyWhereTheyBelong() {
        let drop: (Double, Double) -> Double? = { x, y in 1200 - (x > 2000 && y < -4 ? 9 : 0) }
        func poles(_ season: LiveSeason = .winter, snowLine: Double = 900, surfaces: RouteSurfaces = Self.road, land: (SIMD2<Double>) -> LandClass = { _ in .meadow }, houses: [[SIMD2<Double>]] = [], streets: [OSMStreet] = [], barriers: [[SIMD2<Double>]] = []) -> [RoadPosts.Post] {
            withoutActuallyEscaping(land) { land in RoadPosts.poles(route: Self.straight, from: 0, to: 3000, season: season, snowLine: snowLine, surfaces: surfaces, levels: RoadLevels(), on: .init(landClass: land, houses: houses, streets: streets, barriers: barriers, heightAt: drop)) }
        }
        let own = OSMStreet(kind: .secondary, points: [SIMD2(0, 0), SIMD2(3000, 0)]), all = poles(streets: [own])
        #expect(all.count > 90 && poles(.summer).isEmpty && poles(.autumn).isEmpty && poles(snowLine: 1600).isEmpty)
        for side in [-1.0, 1] {
            let one = all.filter { $0.side == side && $0.along < 1900 }.map(\.along)
            for (a, b) in zip(one, one.dropFirst()) { #expect(abs(b - a - 48) < 0.01) }
        }
        for pole in all { #expect(abs(abs(pole.foot.z) - 4.15) < 0.01 && Double(abs(pole.foot.z)) > Self.road.width(at: pole.along) / 2 + 1 && pole.foot.y > 1190) }
        // The guard rail is on the right of the last kilometre.
        #expect(!all.contains { $0.side > 0 && $0.along > 2005 } && all.contains { $0.side < 0 && $0.along > 2005 })
        #expect(!poles(land: { $0.x < 1000 ? .urban : .meadow }).contains { $0.along < 1000 })
        let house = [SIMD2(495.0, 10), SIMD2(510, 10), SIMD2(510, 20), SIMD2(495, 20), SIMD2(495, 10)]
        #expect(!poles(houses: [house]).contains { $0.side < 0 && abs($0.along - 502) < 12 })
        let side = OSMStreet(kind: .minor, points: [SIMD2(252, 0), SIMD2(252, 80)]), mouth = poles(streets: [own, side])
        #expect(all.contains { $0.along == 252 && $0.side < 0 } && !mouth.contains { $0.along == 252 && $0.side < 0 } && mouth.contains { $0.along == 252 && $0.side > 0 })
        #expect(poles(barriers: [[SIMD2(0, 4.2), SIMD2(1000, 4.2)]]).allSatisfy { $0.side > 0 || $0.along > 1000 })
        let path = RouteSurfaces(fallback: .asphalt, runs: [.init(start: 0, end: 1000, surface: .gravelPath, width: 2), .init(start: 1000, end: 3000, surface: .asphalt, width: 6)])
        #expect(poles(surfaces: path).allSatisfy { $0.along >= 1000 })
        // The same place in two pieces is one pole.
        let halves = [(0.0, 1000.0), (1000, 2000), (2000, 3000)].flatMap { RoadPosts.poles(route: Self.straight, from: $0.0, to: $0.1, season: .winter, snowLine: 900, surfaces: Self.road, levels: RoadLevels(), on: .init(landClass: { _ in .meadow }, heightAt: drop)) }
        #expect(halves == poles())
        let mesh = RoadPosts.mesh(poles: Array(all.prefix(42)))
        #expect(mesh.triangleCount == 42 * 50 && mesh.positions.map(\.y).max()! - 1200 < 2.4)
    }

    @Test func noPoleOnAnotherLegOfAHairpin() {
        let route = Self.hairpin(4.5)
        for pole in RoadPosts.poles(route: route, from: 0, to: route.totalMeters, season: .winter, snowLine: 900, surfaces: Self.road, levels: RoadLevels(), on: .init(landClass: { _ in .meadow }, heightAt: { _, _ in 1000 })) {
            #expect(route.distanceToRoute(east: Double(pole.foot.x), north: Double(-pole.foot.z)) > 3.8)
        }
    }

    // MARK: Large vehicles

    @Test func theyComeAtTheirTime() {
        #expect(HeavyVehicles.ploughs(season: .winter, precipitation: .snow, altitude: 300, snowLine: 900) && HeavyVehicles.ploughs(season: .winter, precipitation: .none, altitude: 1200, snowLine: 900))
        #expect(!HeavyVehicles.ploughs(season: .winter, precipitation: .none, altitude: 300, snowLine: 900) && !HeavyVehicles.ploughs(season: .summer, precipitation: .snow, altitude: 3000, snowLine: 2900) && !HeavyVehicles.ploughs(season: .winter, precipitation: .rain, altitude: 1200, snowLine: 900))
        #expect(HeavyVehicles.hauls(sunElevation: 20, precipitation: .rain) && !HeavyVehicles.hauls(sunElevation: -20, precipitation: .none) && HeavyVehicles.tours(precipitation: .none) && !HeavyVehicles.tours(precipitation: .snow))
    }

    /// The corners of a body on its axles, as metres to the right of the middle of the road.
    private static func sides(_ mesh: MeshData, along: Double, wheelbase: Double, route: LocalRoute) -> [Double] {
        let axles = HeavyVehicles.axles(along: along, wheelbase: wheelbase, route: route, surfaces: road), pose = HeavyVehicles.pose(axles, front: 0, back: 0)
        let z = mesh.positions.map(\.z), x = mesh.positions.map(\.x)
        return [x.min()!, x.max()!].flatMap { x in stride(from: z.min()!, through: z.max()!, by: 1).map { SIMD3(x, 0, $0) } }.compactMap { corner in
            let p = pose.position + pose.orientation.act(corner), place = SIMD2(Double(p.x), Double(-p.z))
            guard let near = route.nearest(east: place.x, north: place.y, limit: 12) else { return nil }
            let t = route.tangent(at: near.along)
            return simd_dot(place - route.point(at: near.along), SIMD2(t.y, -t.x))
        }
    }

    @Test func longVehiclesKeepToTheirLaneInBends() {
        let all = HeavyVehicles.meshes(wheels: true)
        #expect(all.count == HeavyVehicles.meshCount)
        let long = [(all[HeavyVehicles.meshIndex(.coach, look: 1)], 5.6), (all[HeavyVehicles.meshIndex(.timber, look: 2)], 4.2), (all[HeavyVehicles.trailerIndex(look: 0)], HeavyVehicles.trailerWheelbase)]
        func reach(_ mesh: MeshData, _ wheelbase: Double, _ route: LocalRoute) -> (low: Double, high: Double) {
            let sides = stride(from: 100.0, to: route.totalMeters - 100, by: 3).flatMap { Self.sides(mesh, along: $0, wheelbase: wheelbase, route: route) }
            return (sides.min()!, sides.max()!)
        }
        // The rider takes 1.1 ... 1.9 m on the right; the edge of the road is 3 m on the left, rails and posts are half a metre further. (With the mirrors.)
        for (mesh, wheelbase) in long {
            for (route, isBack) in [(Self.hairpin(33, length: 180), false), (Self.hairpin(33, length: 180), true)] {
                #expect(HeavyVehicles.fits(from: 0, to: route.totalMeters, route: route, surfaces: Self.road))
                let r = reach(mesh, wheelbase, isBack ? Self.route((0...Int(route.totalMeters / 5)).map { route.point(at: route.totalMeters - Double($0) * 5) }) : route)
                #expect(r.high < 0.55 && r.low > -3.45, "\(r)")
            }
        }
        #expect(!HeavyVehicles.fits(from: 0, to: 2000, route: Self.hairpin(18), surfaces: Self.road))
        #expect(!HeavyVehicles.fits(from: 0, to: 500, route: Self.straight, surfaces: RouteSurfaces(fallback: .gravel)))
        // The plough has to go round the hairpins of a mountain road.
        for route in [Self.hairpin(10, length: 180)] { let r = reach(all[0], 3.4, route); #expect(r.high < 0.95 && r.low > -3.6, "\(r)") }
    }

    @Test func theyLookTheWayTheyDriveAndStandOnTheirWheels() {
        let route = Self.straight, pose = HeavyVehicles.pose(HeavyVehicles.axles(along: 500, wheelbase: 5, route: route, surfaces: Self.road), front: 101, back: 100)
        #expect(simd_distance(pose.position, SIMD3(500, 100.5, -1.5)) < 0.05)
        let ahead = pose.orientation.act(SIMD3(0, 0, -1))
        #expect(ahead.x < -0.97 && ahead.y > 0.15 && pose.orientation.act(SIMD3(0, 1, 0)).y > 0.97)
        for (n, mesh) in HeavyVehicles.meshes(wheels: true).enumerated() {
            #expect(abs(mesh.positions.map(\.y).min()!) < 0.05 && mesh.positions.map(\.y).max()! < 3.6 && mesh.triangleCount < 2400, "\(n): \(mesh.triangleCount)")
            #expect(mesh.positions.allSatisfy { abs($0.x) < 1.65 })
        }
        // Each one is as long as the traffic believes.
        for kind in [RoadTraffic.Kind.plough, .timber, .coach] {
            let car = RoadTraffic.Car(number: 1, along: 0, speed: 0, age: 0, look: 0, kind: kind), z = HeavyVehicles.meshes(wheels: false)[HeavyVehicles.meshIndex(kind, look: 0)].positions.map { Double($0.z) }
            #expect(car.front > -z.min()! - 0.1 && car.front < -z.min()! + 0.5 && car.back > z.max()! - 0.1, "\(kind) \(z.min()!) \(z.max()!)")
        }
    }

    @Test func heavyTrafficIsRareKeepsItsDistanceAndChangesNothingWhenOff() {
        let route = Self.straight
        func run(_ heavy: Bool, takesLong: Bool = true, seconds: Int = 5000) -> (seen: [Int: RoadTraffic.Kind], closest: Double, cars: [RoadTraffic.Car]) {
            var traffic = RoadTraffic(), seen: [Int: RoadTraffic.Kind] = [:], closest = Double.infinity
            for _ in 0..<(seconds * 10) {
                traffic.step(0.1, rider: 400, stretch: 0...2900, open: 2900, route: route, limit: { _ in 22 }, tractors: true, ploughs: heavy, timber: heavy, coaches: heavy, takesLong: { _, _ in takesLong })
                let sorted = traffic.cars.sorted { $0.along < $1.along }
                for (a, b) in zip(sorted, sorted.dropFirst()) { closest = min(closest, b.along - b.front - a.along - a.back) }
                #expect(traffic.cars.count { $0.kind.isHeavy } <= 1)
                for car in traffic.cars { seen[car.number] = car.kind }
            }
            return (seen, closest, traffic.cars)
        }
        let with = run(true), without = run(false)
        for kind in [RoadTraffic.Kind.plough, .timber, .coach] { let n = with.seen.values.count { $0 == kind }; #expect(n >= 1 && n * 5 < with.seen.count, "\(kind) \(n) of \(with.seen.count)") }
        #expect(with.closest > 0.8 && !without.seen.values.contains { $0.isHeavy })
        #expect(run(true, takesLong: false).seen.values.allSatisfy { $0 != .timber && $0 != .coach })
        // Off: the same as if the new ones were not known at all.
        var plain = RoadTraffic()
        for _ in 0..<50_000 { plain.step(0.1, rider: 400, stretch: 0...2900, open: 2900, route: route, limit: { _ in 22 }, tractors: true) }
        #expect(plain.cars == without.cars)
        // Without cars they do not come more often.
        var alone = RoadTraffic(), numbers = Set<Int>()
        for _ in 0..<50_000 {
            alone.step(0.1, rider: 400, stretch: 0...2900, open: 2900, route: route, limit: { _ in 22 }, cars: false, ploughs: true, timber: true, coaches: true, takesLong: { _, _ in true })
            for car in alone.cars { #expect(car.kind.isHeavy); numbers.insert(car.number) }
        }
        let heavy = with.seen.values.count { $0.isHeavy }
        #expect(!numbers.isEmpty && numbers.count < heavy * 3 / 2 + 5, "\(numbers.count) and \(heavy)")
        #expect(RoadTraffic.wish(.plough, limit: 22, grade: 0) < 10 && RoadTraffic.wish(.timber, limit: 22, grade: 0.1) < 10 && RoadTraffic.wish(.coach, limit: 13.9, grade: 0) == 13.9)
    }

    @Test func onlyMainRoadsTakeThem() {
        let streets = [OSMStreet(kind: .secondary, points: [SIMD2(0, 3), SIMD2(1000, 3)]), OSMStreet(kind: .minor, points: [SIMD2(1000, 3), SIMD2(3000, 3)]), OSMStreet(kind: .primary, points: [SIMD2(2000, -300), SIMD2(2000, 300)])]
        let main = HeavyVehicles.mainRoad(streets, route: Self.straight, from: 0, to: 3000)
        #expect(HeavyVehicles.isMain(main, from: 0, to: 990) && !HeavyVehicles.isMain(main, from: 500, to: 1500) && !HeavyVehicles.isMain(main, from: 1800, to: 2200) && !HeavyVehicles.isMain([], from: 0, to: 10))
    }

    @Test func theOrangeLightsTurnAgainstEachOther() {
        let first = (0..<95).map { HeavyVehicles.beacon(0, time: Double($0) / 100) }, second = (0..<95).map { HeavyVehicles.beacon(1, time: Double($0) / 100) }
        #expect(first.max()! > 0.98 && first.min()! < 0.2 && zip(first, second).allSatisfy { min($0, $1) < 0.2 })
    }

    // MARK: Parked cars

    private static func ring(_ x: Double, _ y: Double, _ w: Double = 11, _ d: Double = 9) -> [SIMD2<Double>] { [SIMD2(x, y), SIMD2(x + w, y), SIMD2(x + w, y + d), SIMD2(x, y + d), SIMD2(x, y)] }

    @Test func carsAreParkedAlongStreetsAndAtHousesOnly() {
        // A village street 40 m beside the ride with houses on both sides, a side street, and the ride's own road in the map.
        let streets = [OSMStreet(kind: .secondary, points: [SIMD2(0, 0), SIMD2(3000, 0)]), OSMStreet(kind: .minor, points: [SIMD2(100, 40), SIMD2(900, 40)]), OSMStreet(kind: .minor, points: [SIMD2(500, 0), SIMD2(500, 40)])]
        let homes = (0..<26).flatMap { n in [Self.ring(110 + Double(n) * 30, 48), Self.ring(115 + Double(n) * 30, 20)] }.map { OSMBuilding(ring: $0, wallHeight: 5, roof: .gabled, isHome: true) }
        let wall = [SIMD2(100.0, 44.6), SIMD2(300, 44.6)], tree = SIMD2(655.0, 45.8)
        func spots(_ start: Double = 0, _ end: Double = 1000, slope: Double = 0.02, homes: [OSMBuilding] = homes) -> [ParkedCars.Spot] {
            ParkedCars.spots(route: Self.straight, from: start, to: end, on: .init(landClass: { _ in .urban }, buildings: homes, streets: streets, barriers: [wall], things: [tree], heightAt: { x, _ in 500 + x * slope }, drawnAt: { x, _ in 500 + x * slope }))
        }
        let all = spots(), street = all.filter { !$0.isYard }, yards = all.filter(\.isYard)
        #expect(!street.isEmpty && !yards.isEmpty && street.count <= ParkedCars.streetLimit && yards.count <= ParkedCars.yardLimit && Set(all.map(\.look)).count > 4)
        for spot in all {
            let p = SIMD2(Double(spot.place.x), Double(-spot.place.z)), forward = simd_normalize(SIMD2(Double(spot.forward.x), Double(-spot.forward.z))), corners = ParkedCars.outline(p, forward)
            #expect(abs(forward.x) > 0.99 && spot.up.y > 0.99 && abs(Double(spot.forward.y) - (forward.x > 0 ? 0.02 : -0.02)) < 0.002)
            #expect(abs(Double(spot.place.y) - (500 + p.x * 0.02 + (spot.isYard ? ParkedCars.yardLift : StreetMesh.streetLift))) < 0.01)
            for q in corners {
                #expect(q.y > 9 && !homes.contains { PolygonTriangulator.contains($0.ring, q) } && simd_distance(q, tree) > 1.6)
                #expect(spot.isYard ? abs(q.y - 40) > 3 : abs(q.y - 40) < 2.76)
                #expect(abs(q.y - 44.6) > 0.4 || q.x > 300)
            }
            #expect(spot.isYard || abs(p.x - 500) > 7)
            // On the right side of the street it looks along it.
            if !spot.isYard { #expect((p.y < 40) == (forward.x > 0)) }
        }
        for (n, a) in all.enumerated() { for b in all[(n + 1)...] { #expect(simd_distance(a.place, b.place) > 5.6) } }
        // Two pieces share no car, a second look finds the same, steep ground and empty land have none.
        #expect(all == spots() && spots(1000, 2000).isEmpty && spots(slope: 0.2).isEmpty && spots(homes: []).isEmpty)
    }

    @Test func theMeshOfParkedCarsHasNoLampsAndSnowOnlyInTheCold() {
        let spot = ParkedCars.Spot(place: SIMD3(100, 500, -40), forward: SIMD3(1, 0, 0), up: SIMD3(0, 1, 0), look: 4, isYard: true)
        let warm = ParkedCars.mesh([spot]) { _ in false }, cold = ParkedCars.mesh([spot]) { $0 > 400 }
        #expect(!warm.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.lampGlass)) && !warm.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.snow)) && cold.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.snow)))
        #expect(warm.triangleCount < 500 && cold.triangleCount < 520)
        let plate = zip(warm.positions, warm.uvs).filter { $0.1 == ObjectPalette.uv(ObjectPalette.Index.postRed) }
        #expect(plate.allSatisfy { $0.0.x < 98.5 } && !plate.isEmpty)
        for (p, n) in zip(cold.positions, cold.normals) { #expect(abs(simd_length(n) - 1) < 0.01 && p.y > 499.98) }
        for look in 0..<3 { let snow = RoadTraffic.snow(look: look), car = RoadTraffic.mesh(look: look); #expect(snow.positions.map(\.y).max()! < car.positions.map(\.y).max()! + 0.15 && snow.positions.map(\.z).max()! < car.positions.map(\.z).max()!) }
    }
}
