// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Cars that stand at the edge of village streets (never of the ride's own way) and in front of houses. Made up, always the same for a course.
public enum ParkedCars {
    public struct Spot: Sendable, Equatable {
        /// The middle on the ground, the way the car looks, and what is up for it.
        public var place: SIMD3<Float>, forward: SIMD3<Float>, up: SIMD3<Float>
        public var look: Int
        /// In front of a house it stands on a small gravel yard.
        public var isYard: Bool
    }
    /// How far from the ride they are seen (m), and how many stand along a piece of the course (1 km) at streets and at houses at most.
    static let reach = 85.0, streetLimit = 9, yardLimit = 7
    /// Half of the largest car.
    static let half = SIMD2<Double>(0.98, 2.55)

    /// What must be known about the land and what stands on it.
    public struct Land {
        public var landClass: (_ place: SIMD2<Double>) -> LandClass, buildings: [OSMBuilding], streets: [OSMStreet], barriers: [[SIMD2<Double>]]
        /// Trees, benches, lamps ... and lines with laundry.
        public var things: [SIMD2<Double>], laundry: [YardLife.Line], bridges: [[SIMD2<Double>]]
        /// The ground without what is dug for the ride's road (streets lie on it), and as it is drawn; `nil`: not loaded yet.
        public var heightAt: (_ east: Double, _ north: Double) -> Double?, drawnAt: (_ east: Double, _ north: Double) -> Double?
        public init(landClass: @escaping (_ place: SIMD2<Double>) -> LandClass, buildings: [OSMBuilding], streets: [OSMStreet], barriers: [[SIMD2<Double>]] = [], things: [SIMD2<Double>] = [], laundry: [YardLife.Line] = [], bridges: [[SIMD2<Double>]] = [],
                    heightAt: @escaping (_ east: Double, _ north: Double) -> Double?, drawnAt: @escaping (_ east: Double, _ north: Double) -> Double?) {
            self.landClass = landClass; self.buildings = buildings; self.streets = streets; self.barriers = barriers; self.things = things; self.laundry = laundry; self.bridges = bridges
            self.heightAt = heightAt; self.drawnAt = drawnAt
        }
    }

    /// The middle and the corners of a car, `more` metres larger all round.
    static func outline(_ p: SIMD2<Double>, _ forward: SIMD2<Double>, more: Double = 0) -> [SIMD2<Double>] {
        let side = SIMD2(forward.y, -forward.x)
        return [p] + [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1), (-1, 0), (1, 0)].map { p + side * $0.0 * (half.x + more) + forward * $0.1 * (half.y + more) }
    }

    /// On its four wheels, from the heights under them; `nil` where a height is missing, it is too steep, or the ground is not even.
    private static func stand(_ p: SIMD2<Double>, _ forward: SIMD2<Double>, look: Int, isYard: Bool, lift: Double, steepest: Double, height: (SIMD2<Double>) -> Double?) -> Spot? {
        let side = SIMD2(forward.y, -forward.x), l = 1.5, w = 0.8
        guard let a = height(p + forward * l - side * w), let b = height(p + forward * l + side * w), let c = height(p - forward * l + side * w), let d = height(p - forward * l - side * w) else { return nil }
        let along = (a + b - c - d) / 2, across = (b + c - a - d) / 2
        guard abs(along) / (2 * l) < steepest, abs(across) / (2 * w) < steepest, abs(a + c - b - d) < 0.16 else { return nil }
        let ahead = simd_normalize(SIMD3(Float(forward.x), Float(along / (2 * l)), Float(-forward.y))), right = simd_normalize(SIMD3(Float(side.x), Float(across / (2 * w)), Float(-side.y)))
        return Spot(place: SIMD3(Float(p.x), Float((a + b + c + d) / 4 + lift), Float(-p.y)), forward: ahead, up: simd_normalize(simd_cross(right, ahead)), look: look, isYard: isYard)
    }

    /// The parked cars of the piece of the ride between two distances (each belongs to the piece with the nearest part of the ride).
    public static func spots(route: LocalRoute, from start: Double, to end: Double, on land: Land) -> [Spot] {
        var found: [Spot] = []
        func isHere(_ p: SIMD2<Double>) -> Bool { route.nearest(east: p.x, north: p.y, limit: reach).map { $0.along >= start && $0.along < end } ?? false }
        func isFree(_ corners: [SIMD2<Double>], wall: Double) -> Bool {
            corners.allSatisfy { q in
                land.landClass(q) != .water && route.distanceToRoute(east: q.x, north: q.y) > 9
                    && !land.barriers.contains { RoadPosts.nearest(on: $0, to: q).map { $0.distance < 0.5 } ?? false }
                    && !land.things.contains { simd_distance_squared($0, q) < 1.7 * 1.7 }
                    && !land.laundry.contains { RoadPosts.nearest(on: [SIMD2(Double($0.a.x), Double(-$0.a.z)), SIMD2(Double($0.b.x), Double(-$0.b.z))], to: q).map { $0.distance < 1.6 } ?? false }
                    && !land.buildings.contains { WaterBirds.isNear($0.ring, q, wall) }
            } && !found.contains { simd_distance(SIMD2(Double($0.place.x), Double(-$0.place.z)), corners[0]) < 5.7 }
        }
        func random(_ p: SIMD2<Double>, _ own: Int) -> DeterministicRandom { DeterministicRandom(seed: DeterministicRandom.seed(Int((p.x * 2).rounded()), Int((p.y * 2).rounded()), UInt64(8_300 + own))) }

        // At the edge of the streets where people live: on one side of each, between two of the points that the street is drawn with.
        let placed = StreetMesh.snapped(land.streets, route: route), homes = land.buildings.filter(\.isHome)
        for (n, street) in placed.enumerated() where street.kind == .minor && !street.isRoundabout && found.count < streetLimit && StreetMesh.isNear(street.points, route: route, reach: reach) {
            let points = StreetMesh.resample(street.points, spacing: 6)
            guard points.count > 6, let first = points.first, let last = points.last else { continue }
            var own = random(land.streets[n].points[0], 1)
            let side = own.unit() < 0.5 ? 1.0 : -1
            for i in 0..<(points.count - 1) where found.count < streetLimit {
                let a = points[i], b = points[i + 1], length = simd_distance(a, b)
                guard length > 5.5 else { continue }
                let t = (b - a) / length, p = (a + b) / 2 + SIMD2(t.y, -t.x) * side * (street.kind.width / 2 - half.x - 0.05)
                // (They stand in small groups.)
                var group = random(points[i / 5 * 5], 2), roll = random(p, 3)
                guard group.unit() < 0.4, roll.unit() < 0.62, isHere(p), simd_distance(p, first) > 13, simd_distance(p, last) > 13,
                      i > 0, i + 2 < points.count, abs(simd_dot(simd_normalize(points[i + 2] - b), t)) > 0.985, abs(simd_dot(simd_normalize(a - points[i - 1]), t)) > 0.985,
                      homes.contains(where: { WaterBirds.isNear($0.ring, p, 24) }) else { continue }
                // Not in a junction, and not where a street climbs to a bridge.
                guard !placed.indices.contains(where: { m in m != n && RoadPosts.nearest(on: placed[m].points, to: p).map { $0.distance < placed[m].kind.width / 2 + 9 } ?? false }),
                      !land.bridges.contains(where: { RoadPosts.nearest(on: $0, to: p).map { $0.distance < 75 } ?? false }) else { continue }
                // On the right it looks along the street, on the left against it.
                let forward = t * side
                guard isFree(outline(p, forward), wall: 0.35) else { continue }
                let left = StreetMesh.edges(points, i, width: street.kind.width, offset: 0), right = StreetMesh.edges(points, i + 1, width: street.kind.width, offset: 0)
                guard let la = land.heightAt(left.left.x, left.left.y), let ra = land.heightAt(left.right.x, left.right.y), let lb = land.heightAt(right.left.x, right.left.y), let rb = land.heightAt(right.right.x, right.right.y) else { continue }
                let look = Int(roll.unit() * Double(RoadTraffic.looks)) % RoadTraffic.looks
                // (The surface is straight between the edges at both points.)
                if let spot = stand(p, forward, look: look, isYard: false, lift: StreetMesh.streetLift, steepest: 0.11, height: { q in
                    let along = simd_dot(q - a, t) / length, across = simd_dot(q - a, SIMD2(t.y, -t.x)) / street.kind.width + 0.5
                    let from = la + (ra - la) * across, to = lb + (rb - lb) * across
                    return from + (to - from) * along
                }) { found.append(spot) }
            }
        }

        // In front of houses, along the wall that looks to the street, on level ground.
        let atStreets = found.count
        for home in homes where found.count - atStreets < yardLimit && home.ring.count >= 4 {
            let middle = home.ring.dropLast().reduce(SIMD2<Double>(), +) / Double(home.ring.count - 1)
            var own = random(middle, 4)
            guard own.unit() < 0.4, isHere(middle) else { continue }
            let near = land.streets.filter { $0.kind != .path && $0.kind != .motorway }.compactMap { RoadPosts.nearest(on: $0.points, to: middle) }.min { $0.distance < $1.distance }
            guard let near, near.distance > 3, near.distance < 40 else { continue }
            let to = (near.point - middle) / near.distance, look = Int(own.unit() * Double(RoadTraffic.looks)) % RoadTraffic.looks, turned = own.unit() < 0.5, shift = own.unit() - 0.5
            let walls = zip(home.ring, home.ring.dropFirst()).compactMap { a, b -> (p: SIMD2<Double>, along: SIMD2<Double>, facing: Double)? in
                let length = simd_distance(a, b)
                guard length > 5.4 else { return nil }
                let along = (b - a) / length
                var out = SIMD2(along.y, -along.x)
                if PolygonTriangulator.contains(home.ring, (a + b) / 2 + out * 0.3) { out = -out }
                return ((a + b) / 2 + along * shift * (length - 5) + out * (half.x + 1.15), along, simd_dot(out, to))
            }.filter { $0.facing > 0.4 }.sorted { $0.facing > $1.facing }
            for wall in walls {
                let forward = turned ? -wall.along : wall.along, corners = outline(wall.p, forward, more: 0.15)
                guard corners.allSatisfy({ q in
                    let kind = land.landClass(q)
                    return kind == .urban || kind == .meadow || kind == .unknown
                }), !land.streets.contains(where: { street in corners.contains { q in RoadPosts.nearest(on: street.points, to: q).map { $0.distance < street.kind.width / 2 + 0.4 } ?? false } }), isFree(corners, wall: 0.7) else { continue }
                guard let spot = stand(wall.p, forward, look: look, isYard: true, lift: yardLift, steepest: 0.06, height: { land.drawnAt($0.x, $0.y) }) else { continue }
                found.append(spot)
                break
            }
        }
        return found
    }
    /// The same from what the map knows of a piece (`data`) and its neighbours (`around`). The village asks too (`VillageGroup`): nothing of it stands where a car is parked.
    /// The laundry counts whether it hangs out today or not, so that the cars stay where they are.
    public static func spots(route: LocalRoute, from start: Double, to end: Double, data: OSMData, around: [OSMData], landClass: @escaping (_ place: SIMD2<Double>) -> LandClass,
                             heightAt: @escaping (_ east: Double, _ north: Double) -> Double?, drawnAt: @escaping (_ east: Double, _ north: Double) -> Double?) -> [Spot] {
        let buildings = around.flatMap(\.buildings)
        let lines = YardLife.lines(homes: data.buildings.filter(\.isHome).map(\.ring), route: route, from: start, to: end,
                                   on: .init(landClass: landClass, houses: buildings.map(\.ring), streets: data.streets.map(\.points), heightAt: drawnAt))
        return spots(route: route, from: start, to: end, on: .init(landClass: landClass, buildings: buildings, streets: data.streets, barriers: around.flatMap(\.barriers).map(\.points),
                                                                   things: around.flatMap(\.trees).map(\.position) + around.flatMap(\.furniture).map(\.position), laundry: lines,
                                                                   bridges: around.flatMap(\.bridges).map(\.points), heightAt: heightAt, drawnAt: drawnAt))
    }
    static let yardLift = 0.06

    /// All of them in one mesh with places of the world. `hasSnow`: whether snow lies at a height: then it lies on the cars too, and hides the gravel.
    public static func mesh(_ spots: [Spot], hasSnow: (_ height: Double) -> Bool) -> MeshData {
        var mesh = MeshData()
        // (Nobody is in them: their lamps stay dark at night.)
        let lamp = ObjectPalette.uv(ObjectPalette.Index.lampGlass), dark = ObjectPalette.uv(ObjectPalette.Index.postWhite)
        for spot in spots {
            let back = -spot.forward, right = simd_normalize(simd_cross(spot.up, back)), snowy = hasSnow(Double(spot.place.y))
            var car = RoadTraffic.mesh(look: spot.look)
            if snowy { car.append(RoadTraffic.snow(look: spot.look)) }
            for k in car.positions.indices {
                let p = car.positions[k], n = car.normals[k]
                car.positions[k] = spot.place + right * p.x + spot.up * p.y + back * p.z
                car.normals[k] = right * n.x + spot.up * n.y + back * n.z
                if car.uvs[k] == lamp { car.uvs[k] = dark }
            }
            mesh.append(car)
            if spot.isYard, !snowy {
                func at(_ x: Float, _ z: Float) -> SIMD3<Float> { spot.place + right * x + back * z }
                mesh.addFlatQuad(at(-1.5, -3), at(1.5, -3), at(1.5, 3), at(-1.5, 3), uv: ObjectPalette.uv(ObjectPalette.Index.gravelRoad), awayFrom: spot.place - spot.up)
            }
        }
        return mesh
    }
}
