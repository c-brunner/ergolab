// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Where a meadow or field beside the way ends at a wood: the places for beehives, raised hides and log piles. All made up, always the same for a course.
public enum WoodEdge {
    /// What must be known about the land and what stands on it.
    public struct Ground {
        /// The land, houses, streets, rows of fruit and wine, and heights (`nil`: not loaded yet).
        public var yard: YardLife.Ground
        /// Whether trees may be guessed at a place (`LandCoverMap.allowsGuessedTrees`): then one could stand in the thing.
        public var hasTrees: (_ place: SIMD2<Double>) -> Bool
        /// Trees of the map, and tracks through the woods and fields.
        public var trees: [SIMD2<Double>], tracks: [[SIMD2<Double>]]
        /// Railways and streams (these are not in the land cover): nothing stands within 7 m of their middle.
        public var lines: [[SIMD2<Double>]]
        /// Half the width of the way at a distance, and whether it is a path or track there.
        public var halfWidth: (_ distance: Double) -> Double, isPath: (_ distance: Double) -> Bool
        /// Animals, bales, scarecrows and sprinklers with the room that they need (m).
        public var taken: [(place: SIMD2<Double>, room: Double)] = []
        public init(yard: YardLife.Ground, hasTrees: @escaping (_ place: SIMD2<Double>) -> Bool, trees: [SIMD2<Double>] = [], tracks: [[SIMD2<Double>]] = [], lines: [[SIMD2<Double>]] = [],
                    halfWidth: @escaping (_ distance: Double) -> Double = { _ in 3 }, isPath: @escaping (_ distance: Double) -> Bool = { _ in false }) {
            self.yard = yard; self.hasTrees = hasTrees; self.trees = trees; self.tracks = tracks; self.lines = lines; self.halfWidth = halfWidth; self.isPath = isPath
        }
        /// From what the map knows of a detail piece of the course (`data`) and of it and its neighbours (`around`). The wild animals ask too (`WildLand`): they walk around what stands here.
        public init(route: LocalRoute, index: Int, data: OSMData, around: [OSMData], cover: LandCoverMap, rivers: [[SIMD2<Double>]], halfWidth: @escaping (_ distance: Double) -> Double,
                    isPath: @escaping (_ distance: Double) -> Bool, heightAt: @escaping (_ east: Double, _ north: Double) -> Double?) {
            let box = OSMDetails.bounds(route: route, index: index, padding: 160), streets = around.flatMap(\.streets)
            self.init(yard: YardLife.Ground(landClass: { cover.landClass(east: $0.x, north: $0.y) }, houses: around.flatMap(\.buildings).map(\.ring), streets: streets.map(\.points),
                                            rows: data.polygons.filter { $0.crop != nil }.map(\.ring), heightAt: heightAt),
                      hasTrees: { cover.allowsGuessedTrees(east: $0.x, north: $0.y) },
                      trees: cover.trees.map(\.position).filter { $0.x > box.minEast && $0.x < box.maxEast && $0.y > box.minNorth && $0.y < box.maxNorth },
                      tracks: streets.filter { $0.kind == .track }.map(\.points), lines: around.flatMap(\.railways).map(\.points) + rivers, halfWidth: halfWidth, isPath: isPath)
        }
        /// Grass or a field, or ground that the map was asked about and calls nothing.
        func isOpen(_ p: SIMD2<Double>) -> Bool {
            switch yard.landClass(p) {
            case .meadow, .farmland: true
            case .unknown: !hasTrees(p)
            default: false
            }
        }
        func isWood(_ p: SIMD2<Double>) -> Bool { yard.landClass(p) == .forest }
        /// Room for a thing that covers these places. `houses`: metres to the next one.
        func isFree(_ places: [SIMD2<Double>], houses: Double, streets: Double = 4) -> Bool {
            // (Only the lines that come near at all.)
            guard let first = places.first else { return true }
            let reach = 7 + (places.map { simd_distance($0, first) }.max() ?? 0), beside = YardLife.Ground(landClass: { _ in .unknown }, streets: lines, heightAt: { _, _ in nil })
            if beside.hasStreet(near: first, reach), places.contains(where: { beside.hasStreet(near: $0, 7) }) { return false }
            return places.allSatisfy { p in
                !yard.rows.contains { PolygonTriangulator.contains($0, p) } && !yard.houses.contains { WaterBirds.isNear($0, p, houses) } && !yard.hasStreet(near: p, streets)
                    && !trees.contains { simd_distance($0, p) < 2.6 } && !taken.contains { simd_distance($0.place, p) < $0.room }
            }
        }
    }

    /// A place where the wood begins, seen from the way over open land.
    struct Edge { var place: SIMD2<Double>, toWood: SIMD2<Double>, along: Double }

    static func circle(_ middle: SIMD2<Double>, _ radius: Double, _ count: Int = 12) -> [SIMD2<Double>] {
        (0..<count).map { let a = Double($0) * 2 * .pi / Double(count); return middle + SIMD2(cos(a), sin(a)) * radius }
    }

    /// The edges beside a stretch of the way, at most `reach` metres from it. Only those that belong to no other part of the course.
    static func edges(route: LocalRoute, from start: Double, to end: Double, reach: Double, on ground: Ground) -> [Edge] {
        var found: [Edge] = []
        for s in stride(from: start, to: min(end, route.totalMeters), by: 11) {
            let t = route.tangent(at: s), middle = route.point(at: s)
            for side in [-1.0, 1.0] {
                let out = SIMD2(t.y, -t.x) * side
                var before = false
                for away in stride(from: ground.halfWidth(s) + 3, to: reach + 12, by: 3) {
                    let p = middle + out * away
                    if ground.isWood(p) {
                        guard before else { break }          // (nothing behind the first trees can be seen)
                        // The land is known in squares only: the direction comes from what is around.
                        let sum = [8.0, 16, 24].flatMap { circle(p, $0, 16) }.filter(ground.isWood).reduce(SIMD2<Double>()) { $0 + simd_normalize($1 - p) } / 48
                        if simd_length(sum) > 0.12, let near = route.nearest(east: p.x, north: p.y, limit: reach + 15), near.along >= start, near.along < end {
                            found.append(Edge(place: p, toWood: simd_normalize(sum), along: s))
                        }
                        break
                    }
                    before = ground.isOpen(p)
                }
            }
        }
        return found
    }

    /// The first place in front of an edge that has `clear` metres of open land around it.
    static func before(_ edge: Edge, clear: Double, on ground: Ground) -> SIMD2<Double>? {
        for step in 0..<28 {
            let p = edge.place - edge.toWood * (clear + Double(step))
            if ground.isOpen(p), circle(p, clear).allSatisfy(ground.isOpen) { return p }
        }
        return nil
    }

    /// Herds and bales of all seasons (a thing does not move when the season changes), sprinklers and scarecrows.
    static func taken(route: LocalRoute, from start: Double, to end: Double, seed: UInt64, on ground: Ground) -> [(place: SIMD2<Double>, room: Double)] {
        var found: [(place: SIMD2<Double>, room: Double)] = []
        for piece in max(Int((start - 200) / FieldLife.spacing), 0)...max(Int((end + 100) / FieldLife.spacing), 0) {
            for side in 0...1 {
                // (As in `SceneryChunk`.)
                var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, side, seed &+ 500))
                let s = min(Double(piece) * FieldLife.spacing + random.range(10, 90), route.totalMeters), t = route.tangent(at: s)
                let middle = route.point(at: s) + SIMD2(t.y, -t.x) * ((side == 0 ? -1 : 1) * (ground.halfWidth(s) + random.range(24, 62))), land = ground.yard.landClass(middle)
                for kind in Set([LiveSeason.spring, .summer, .autumn].compactMap { FieldLife.kind(piece: piece, side: side, land: land, season: $0, seed: seed) }) {
                    found += FieldLife.places(kind, middle: middle, piece: piece, side: side, seed: seed).map { ($0.position, 4.5) }
                }
            }
        }
        let feet = WaterJets.sprinklers(route: route, from: start, to: end, seed: seed, isFree: { ground.yard.isField($0) }, heightAt: ground.yard.heightAt)
        found += feet.map { (SIMD2(Double($0.x), Double(-$0.z)), WaterJets.reach + 2) }
        found += YardLife.scarecrows(route: route, from: start, to: end, season: .summer, seed: seed, on: ground.yard).map { (SIMD2(Double($0.x), Double(-$0.z)), 5) }
        return found
    }
}

/// A place with a direction, for meshes of boxes: x to the right, y up, -z ahead.
struct Placement {
    var origin: SIMD3<Float>, ahead: SIMD3<Float>
    /// `facing`: east and north.
    init(at place: SIMD2<Double>, height: Double, facing: SIMD2<Double>) {
        origin = SIMD3(Float(place.x), Float(height), Float(-place.y))
        ahead = simd_normalize(SIMD3(Float(facing.x), 0, Float(-facing.y)))
    }
    var right: SIMD3<Float> { SIMD3(-ahead.z, 0, ahead.x) }
    func point(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { origin + right * x + SIMD3(0, y, 0) - ahead * z }
}

extension MeshData {
    /// A box in a placement. Things that stand have no shading of their own without the shadows of the sun, so the sides and the top have colours of their own.
    mutating func addBox(_ p: Placement, x: ClosedRange<Float>, y: ClosedRange<Float>, z: ClosedRange<Float>, front: Int, side: Int, top: Int, bottom: Bool = false) {
        func corner(_ i: Int, _ j: Int, _ k: Int) -> SIMD3<Float> { p.point(i == 0 ? x.lowerBound : x.upperBound, j == 0 ? y.lowerBound : y.upperBound, k == 0 ? z.lowerBound : z.upperBound) }
        let inside = (corner(0, 0, 0) + corner(1, 1, 1)) / 2
        for k in 0...1 {
            addFlatQuad(corner(0, 0, k), corner(1, 0, k), corner(1, 1, k), corner(0, 1, k), uv: ObjectPalette.uv(front), awayFrom: inside)
            addFlatQuad(corner(k, 0, 0), corner(k, 0, 1), corner(k, 1, 1), corner(k, 1, 0), uv: ObjectPalette.uv(side), awayFrom: inside)
        }
        addFlatQuad(corner(0, 1, 0), corner(1, 1, 0), corner(1, 1, 1), corner(0, 1, 1), uv: ObjectPalette.uv(top), awayFrom: inside)
        if bottom { addFlatQuad(corner(0, 0, 0), corner(1, 0, 0), corner(1, 0, 1), corner(0, 0, 1), uv: ObjectPalette.uv(side), awayFrom: inside) }
    }
}

/// What stands at the woods along a piece of the course: beehives, raised hides and log piles.
public enum LandLife {
    public struct Wishes: Sendable { public var hives: Bool, hides: Bool, logs: Bool; public init(hives: Bool, hides: Bool, logs: Bool) { self.hives = hives; self.hides = hides; self.logs = logs } }
    public struct Piece: Sendable {
        /// What stands, and the bees (for `BeeGraph`).
        public var mesh = MeshData(), bees = MeshData()
        /// The middle of each thing.
        public var hives: [SIMD3<Float>] = [], hides: [SIMD3<Float>] = [], logs: [SIMD3<Float>] = []
        /// A height was missing: it has to be made again.
        public var isOpen = false
        public init() {}
    }

    /// `isSouth`: the sun stands in the north at midday. `snowLine`: snow lies on things above it.
    public static func piece(route: LocalRoute, from start: Double, to end: Double, seed: UInt64, wishes: Wishes, isSouth: Bool = false, isWinter: Bool, snowLine: Double, on ground: WoodEdge.Ground) -> Piece {
        var piece = Piece()
        let (hives, hides, piles, isOpen) = places(route: route, from: start, to: end, seed: seed, isSouth: isSouth, on: ground)
        func middle(_ place: SIMD2<Double>, _ height: Double, _ up: Float) -> SIMD3<Float> { SIMD3(Float(place.x), Float(height) + up, Float(-place.y)) }
        func isWhite(_ height: Double) -> Bool { isWinter || height > snowLine }
        if wishes.hives {
            for row in hives {
                Beehives.add(row, hasSnow: isWhite(row.height), into: &piece.mesh)
                piece.bees.append(Beehives.bees(row))
                piece.hives.append(middle(row.place, row.height, 0.6))
            }
        }
        if wishes.hides { for hide in hides { RaisedHide.add(hide, hasSnow: isWhite(hide.height), into: &piece.mesh); piece.hides.append(middle(hide.place, hide.height, 2.6)) } }
        if wishes.logs { for pile in piles { LogPiles.add(pile, hasSnow: isWhite(pile.height), into: &piece.mesh); piece.logs.append(middle(pile.place, pile.height, 0.6)) } }
        piece.isOpen = isOpen
        return piece
    }

    /// Where they stand. All places are looked for in the same order whatever is wanted: a switch moves nothing. `isOpen`: a height was missing.
    static func places(route: LocalRoute, from start: Double, to end: Double, seed: UInt64, isSouth: Bool, on ground: WoodEdge.Ground) -> (hives: [Beehives.Row], hides: [RaisedHide.Hide], piles: [LogPiles.Pile], isOpen: Bool) {
        var isOpen = false, ground = ground
        let heightAt = ground.yard.heightAt, end = min(end, route.totalMeters)
        guard end - start > 60 else { return ([], [], [], false) }
        ground.yard.heightAt = { east, north in let h = heightAt(east, north); if h == nil { isOpen = true }; return h }
        ground.taken = WoodEdge.taken(route: route, from: start, to: end, seed: seed, on: ground)
        isOpen = false          // (what the sprinklers did not know does not matter here)
        let hives = Beehives.rows(route: route, from: start, to: end, isSouth: isSouth, on: ground)
        ground.taken += hives.map { ($0.place, 9) }
        let hides = RaisedHide.hides(route: route, from: start, to: end, on: ground)
        ground.taken += hides.map { ($0.place, 9) }
        let piles = LogPiles.piles(route: route, from: start, to: end, on: ground)
        return (hives, hides, piles, isOpen)
    }

    /// The room that they take, for those who walk there. `isTall`: also in the way of those who fly low.
    public static func taken(route: LocalRoute, from start: Double, to end: Double, seed: UInt64, isSouth: Bool, on ground: WoodEdge.Ground) -> [(middle: SIMD2<Double>, radius: Double, isTall: Bool)] {
        let all = places(route: route, from: start, to: end, seed: seed, isSouth: isSouth, on: ground)
        return all.hives.map { ($0.place, 4, false) } + all.hides.map { ($0.place, 2.5, true) } + all.piles.map { ($0.place, 4, false) }
    }
}
