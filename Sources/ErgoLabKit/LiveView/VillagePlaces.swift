// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Where there is room for something beside a house: free, fairly level ground, off the way, the streets, the fields and the laundry (`YardLife`).
public struct VillagePlaces {
    public var landClass: (_ place: SIMD2<Double>) -> LandClass
    public var houses: [[SIMD2<Double>]], streets: [OSMStreet] = [], streams: [OSMWaterway] = []
    /// Fences, walls and hedges; railways; vineyards and orchards.
    public var barriers: [[SIMD2<Double>]] = [], rails: [[SIMD2<Double>]] = [], crops: [[SIMD2<Double>]] = []
    /// Trees, benches, crosses ..., and what was placed already: the middle and how much room it takes.
    public var things: [(place: SIMD2<Double>, room: Double)] = []
    public var laundry: [YardLife.Line] = []
    public var route: LocalRoute, wayWidth: (_ distance: Double) -> Double
    /// The ground as it is drawn; `nil`: not loaded yet.
    public var heightAt: (_ east: Double, _ north: Double) -> Double?

    public init(landClass: @escaping (_ place: SIMD2<Double>) -> LandClass, houses: [[SIMD2<Double>]], route: LocalRoute, wayWidth: @escaping (_ distance: Double) -> Double = { _ in 7 }, heightAt: @escaping (_ east: Double, _ north: Double) -> Double?) {
        self.landClass = landClass; self.houses = houses; self.route = route; self.wayWidth = wayWidth; self.heightAt = heightAt
    }

    /// The direction from a place to the way, if it is near and the place belongs to the piece between two distances.
    static func towardsWay(_ p: SIMD2<Double>, route: LocalRoute, from start: Double, to end: Double, within reach: Double) -> SIMD2<Double>? {
        guard let near = route.nearest(east: p.x, north: p.y, limit: reach), near.distance < reach, near.along >= start, near.along < end else { return nil }
        let d = route.point(at: near.along) - p, length = simd_length(d)
        return length > 0.1 ? d / length : nil
    }

    private static func isNear(_ line: [SIMD2<Double>], _ p: SIMD2<Double>, _ width: Double) -> Bool {
        zip(line, line.dropFirst()).contains { a, b in
            let d = b - a, length = simd_length_squared(d), t = length > 0 ? min(max(simd_dot(p - a, d) / length, 0), 1) : 0
            return simd_distance_squared(a + d * t, p) < width * width
        }
    }

    /// Only what lies around a place: a village has thousands of walls.
    func around(_ p: SIMD2<Double>, _ reach: Double = 30) -> VillagePlaces {
        var near = self
        near.houses = houses.filter { WaterBirds.isNear($0, p, reach) }
        near.streets = streets.filter { Self.isNear($0.points, p, reach + 8) }
        near.streams = streams.filter { !$0.isCovered && Self.isNear($0.points, p, reach + $0.width) }
        near.barriers = barriers.filter { Self.isNear($0, p, reach) }
        near.rails = rails.filter { Self.isNear($0, p, reach) }
        near.things = things.filter { simd_distance($0.place, p) < reach + $0.room }
        return near
    }

    /// Whether a round thing has room. To walls it keeps `wall` metres.
    func isFree(_ p: SIMD2<Double>, radius: Double, wall: Double = 0.1) -> Bool {
        switch landClass(p) { case .water, .forest, .farmland, .glacier, .rock, .scree: return false; default: break }
        // (A pavement beside the way is not always known.)
        if let near = route.nearest(east: p.x, north: p.y, limit: 24), near.distance < wayWidth(near.along) / 2 + 2.3 + radius { return false }
        return !houses.contains { WaterBirds.isNear($0, p, radius + wall) }
            && !streets.contains { Self.isNear($0.points, p, $0.kind.width / 2 + ($0.sidewalks.any ? 2.1 : 0.4) + radius) }
            && !streams.contains { !$0.isCovered && Self.isNear($0.points, p, $0.width / 2 + 0.6 + radius) }
            && !barriers.contains { Self.isNear($0, p, radius + 0.4) } && !rails.contains { Self.isNear($0, p, radius + 4) }
            && !crops.contains { PolygonTriangulator.contains($0, p) } && !things.contains { simd_distance($0.place, p) < radius + $0.room }
            && !laundry.contains { Self.isNear([SIMD2(Double($0.a.x), Double(-$0.a.z)), SIMD2(Double($0.b.x), Double(-$0.b.z))], p, radius + 0.8) }
    }

    /// Fairly level ground: the height in the middle and how it rises towards the east and the north.
    public struct Plane: Sendable, Equatable {
        public var height: Double, slope: SIMD2<Double>
        /// Height of the ground at an offset (x east, y north).
        public func at(_ offset: SIMD2<Double>) -> Double { height + simd_dot(slope, offset) }
    }
    /// The ground of a round place, if it rises by no more than `steep` and has no steps.
    func plane(_ p: SIMD2<Double>, radius: Double, steep: Double, rough: Double = 0.1) -> Plane? {
        guard let middle = heightAt(p.x, p.y), let e = heightAt(p.x + radius, p.y), let w = heightAt(p.x - radius, p.y), let n = heightAt(p.x, p.y + radius), let s = heightAt(p.x, p.y - radius) else { return nil }
        let plane = Plane(height: (middle * 2 + e + w + n + s) / 6, slope: SIMD2(e - w, n - s) / (2 * radius))
        guard simd_length(plane.slope) < steep, abs(middle - plane.height) < rough, abs(e - plane.at(SIMD2(radius, 0))) < rough, abs(w - plane.at(SIMD2(-radius, 0))) < rough,
              abs(n - plane.at(SIMD2(0, radius))) < rough, abs(s - plane.at(SIMD2(0, -radius))) < rough else { return nil }
        return plane
    }
}

/// What stands and lives beside the houses of one piece of the map. Made up, always the same for a course.
public struct VillageYards: Sendable {
    public struct Wishes: Sendable {
        public var cats: Bool, chickens: Bool, tables: Bool, areOpen: Bool
        public init(cats: Bool, chickens: Bool, tables: Bool, areOpen: Bool) { self.cats = cats; self.chickens = chickens; self.tables = tables; self.areOpen = areOpen }
    }
    public var tables: [GardenTables.Table] = [], mesh = MeshData()
    public var cats: [HouseCat] = [], flocks: [Chickens.Yard] = [], farms = 0
    /// A height was missing: it has to be made again.
    public var isOpen = false

    /// Every feature chooses its places as if the others were there too, so a switch or the hour never moves anything.
    public static func make(homes: [BuildingMesh.Home], farms: [OSMBuilding], from start: Double, to end: Double, snowLine: Double, wishes: Wishes, places: VillagePlaces) -> VillageYards {
        var yards = VillageYards(), isOpen = false, places = places
        let heightAt = places.heightAt
        places.heightAt = { east, north in let h = heightAt(east, north); if h == nil { isOpen = true }; return h }
        let rings = farms.filter { !BuildingMesh.touchesRoute($0, route: places.route, clearance: 4) }.map { Array($0.ring.dropLast()) }
        yards.farms = rings.count
        let flocks = Chickens.yards(farms: rings, homes: homes, from: start, to: end, snowLine: snowLine, places: &places)
        let tables = GardenTables.tables(homes: homes, from: start, to: end, places: &places), cats = HouseCat.cats(homes: homes, from: start, to: end, places: places)
        if wishes.chickens { yards.flocks = flocks }
        if wishes.cats { yards.cats = cats }
        if wishes.tables {
            yards.tables = tables
            for table in tables { GardenTables.add(table, isOpen: wishes.areOpen, into: &yards.mesh) }
        }
        yards.isOpen = isOpen
        return yards
    }
}
