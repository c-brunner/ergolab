// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Sailing and rowing boats on larger lakes in fair weather. Made up, always the same for a lake; each goes round a circle of water that is free.
public enum LakeBoats {
    /// The outline of a lake with its islands and the height of the water.
    public struct Lake: Sendable, Equatable {
        public var ring: [SIMD2<Double>], holes: [[SIMD2<Double>]], level: Double
        /// Which lake it is, for the level that all windows of the map share.
        public var key: LakeKey?
    }
    public enum Kind: Sendable, Equatable { case sailing, rowing }
    public struct Boat: Sendable, Equatable {
        /// The cell of the world that it belongs to: the same lake comes with more than one window of the map.
        public var cell: SIMD2<Int>
        public var kind: Kind
        /// The middle of its circle on the water, its radius (m), the angle at the start, and how fast it goes round (radians a second).
        public var centre: SIMD3<Float>
        public var radius: Float, start: Float, turn: Float
    }
    /// Metres between two boats (a cell), free water kept around the circle, smallest lake (square metres), farthest from the way.
    static let cell = 230.0, margin = 22.0, smallest = 40_000.0, reach = 900.0

    /// By day, with no rain, no fog and no ice.
    public static func sail(sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind, season: LiveSeason) -> Bool {
        sunElevation > 1 && !sky.hasObjectHaze && precipitation == .none && season != .winter
    }

    /// The boats of a lake inside a box (local metres).
    public static func boats(on lake: Lake, clip: (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double), wayDistance: (_ east: Double, _ north: Double) -> Double) -> [Boat] {
        guard lake.ring.count >= 3, abs(PolygonTriangulator.signedArea(lake.ring)) > smallest else { return [] }
        let low = SIMD2(max(lake.ring.map(\.x).min()!, clip.minEast), max(lake.ring.map(\.y).min()!, clip.minNorth))
        let high = SIMD2(min(lake.ring.map(\.x).max()!, clip.maxEast), min(lake.ring.map(\.y).max()!, clip.maxNorth))
        guard low.x < high.x, low.y < high.y else { return [] }
        func isWater(_ p: SIMD2<Double>) -> Bool {
            PolygonTriangulator.contains(lake.ring, p) && !lake.holes.contains { PolygonTriangulator.contains($0, p) }
        }
        var boats: [Boat] = []
        for i in Int((low.x / cell).rounded(.down))...Int((high.x / cell).rounded(.down)) {
            for j in Int((low.y / cell).rounded(.down))...Int((high.y / cell).rounded(.down)) {
                var random = DeterministicRandom(seed: DeterministicRandom.seed(i, j, 641))
                guard random.unit() < 0.3 else { continue }
                let isSailing = random.unit() < 0.65, radius = isSailing ? random.range(38, 62) : random.range(14, 30), free = radius + margin
                // (The circle and its margin stay inside the cell, so that two boats never meet.)
                let space = cell / 2 - free, centre = SIMD2((Double(i) + 0.5) * cell + random.range(-1, 1) * space, (Double(j) + 0.5) * cell + random.range(-1, 1) * space)
                let start = Float(random.unit()) * 2 * .pi, side: Float = random.unit() < 0.5 ? -1 : 1, speed = Float(isSailing ? random.range(1.6, 2.6) : random.range(0.7, 1.1))
                guard wayDistance(centre.x, centre.y) < reach, isWater(centre) else { continue }
                // Every shore that comes near the circle crosses one of these places or lies between two of them (at most 14 m apart).
                let isFree = [free, free * 0.7, free * 0.35].allSatisfy { r in (0..<38).allSatisfy { k in isWater(centre + SIMD2(cos(Double(k) / 38 * 2 * .pi), sin(Double(k) / 38 * 2 * .pi)) * r) } }
                guard isFree else { continue }
                boats.append(Boat(cell: SIMD2(i, j), kind: isSailing ? .sailing : .rowing, centre: SIMD3(Float(centre.x), Float(lake.level), Float(-centre.y)), radius: Float(radius),
                                  start: start, turn: side * speed / Float(radius)))
            }
        }
        return boats
    }

    /// Where a boat is and how it is turned. The meshes point along -z.
    public static func pose(_ boat: Boat, time: Double) -> (position: SIMD3<Float>, orientation: simd_quatf) {
        let t = Float(time.truncatingRemainder(dividingBy: 36_000)), a = boat.start + boat.turn * t, side: Float = boat.turn < 0 ? -1 : 1
        let ahead = SIMD3(-sin(a), 0, cos(a)) * side, yaw = atan2(-ahead.x, -ahead.z)
        // A sailing boat leans over, away from the wind; a rowing boat goes in small pushes and rocks.
        let lean = boat.kind == .sailing ? 0.13 + 0.03 * sin(t * 0.7 + boat.start) : 0.02 * sin(t * 1.3), rock = (boat.kind == .sailing ? 0.012 : 0.018) * sin(t * 1.1 + boat.start * 3)
        let position = boat.centre + SIMD3(cos(a), 0, sin(a)) * boat.radius + SIMD3(0, 0.04 * sin(t * 0.9 + boat.start), 0)
        return (position, simd_quatf(angle: yaw, axis: [0, 1, 0]) * simd_quatf(angle: rock, axis: [1, 0, 0]) * simd_quatf(angle: side * lean, axis: [0, 0, 1]))
    }

    /// How far the oars are turned (radians) at a time: a stroke every 2.6 s.
    public static func stroke(time: Double) -> Float { Float(sin(time * 2 * .pi / 2.6)) * 0.55 }

    // MARK: Meshes

    private typealias Index = ObjectPalette.Index

    /// A hull: pointed in front, open or with a deck, `below` metres under the water.
    private static func addHull(length: Float, wide: Float, high: Float, below: Float, hull: Int, deck: Int, into mesh: inout MeshData) {
        let half = length / 2, shape: [(z: Float, w: Float)] = [(-1, 0), (-0.72, 0.5), (-0.3, 0.92), (0.2, 1), (0.7, 0.88), (1, 0.62)]
        let hullUV = ObjectPalette.uv(hull), deckUV = ObjectPalette.uv(deck), inside = SIMD3<Float>(0, high * 0.3, 0)
        for (a, b) in zip(shape, shape.dropFirst()) {
            for x in [Float(-1), 1] {
                func top(_ s: (z: Float, w: Float)) -> SIMD3<Float> { SIMD3(x * s.w * wide / 2, high + (s.z < -0.5 ? 0.12 : 0), s.z * half) }
                func low(_ s: (z: Float, w: Float)) -> SIMD3<Float> { SIMD3(x * s.w * wide * 0.3, -below, s.z * half * 0.92) }
                mesh.addFlatQuad(top(a), top(b), low(b), low(a), uv: hullUV, awayFrom: inside)
                mesh.addFlatQuad(top(a), top(b), SIMD3(0, high - 0.08, b.z * half), SIMD3(0, high - 0.08, a.z * half), uv: deckUV, awayFrom: SIMD3(0, -5, 0))
            }
        }
        let end = shape[shape.count - 1]
        mesh.addFlatQuad(SIMD3(-end.w * wide / 2, high, half), SIMD3(end.w * wide / 2, high, half), SIMD3(end.w * wide * 0.3, -below, half * 0.92), SIMD3(-end.w * wide * 0.3, -below, half * 0.92), uv: hullUV, awayFrom: inside)
    }

    private static func addPerson(at foot: SIMD3<Float>, jacket: Int, into mesh: inout MeshData) {
        mesh.addBeam(from: foot, to: foot + SIMD3(0, 0.62, 0), width: 0.36, height: 0.26, paletteIndex: jacket)
        mesh.addBeam(from: foot + SIMD3(0, 0.66, 0), to: foot + SIMD3(0, 0.9, 0), width: 0.2, height: 0.2, paletteIndex: Index.skin)
    }

    /// The boat: a sloop of 6.5 m with two sails, or a rowing boat of 4 m with one person (its oars are `oarMesh`).
    public static func mesh(_ kind: Kind) -> MeshData {
        var mesh = MeshData()
        guard kind == .sailing else {
            addHull(length: 4, wide: 1.4, high: 0.42, below: 0.2, hull: Index.balconyWood, deck: Index.wallWood, into: &mesh)
            addPerson(at: SIMD3(0, 0.35, 0.2), jacket: Index.flowerRed, into: &mesh)
            return mesh
        }
        addHull(length: 6.5, wide: 2.1, high: 0.62, below: 0.35, hull: Index.frameWhite, deck: Index.balconyWood, into: &mesh)
        mesh.addBeam(from: SIMD3(0, 0.5, -0.5), to: SIMD3(0, 8.4, -0.35), width: 0.1, height: 0.1, paletteIndex: Index.metal)
        // The sails stand a little to the lee side and are seen from both sides.
        let boom = SIMD3<Float>(-0.75, 1.35, 2.55), sails: [[SIMD3<Float>]] = [
            [SIMD3(0, 1.3, -0.4), boom, SIMD3(-0.35, 4.3, 1.35), SIMD3(0, 4.4, -0.42)], [SIMD3(0, 4.4, -0.42), SIMD3(-0.35, 4.3, 1.35), SIMD3(0, 8.2, -0.35)],
            [SIMD3(0, 0.85, -3.1), SIMD3(-0.45, 1.1, -0.65), SIMD3(-0.1, 6.6, -0.5)]]
        for sail in sails {
            let middle = sail.reduce(.zero, +) / Float(sail.count)
            for x in [Float(-1), 1] {
                for k in 1..<sail.count - 1 { mesh.addFlatTriangle(sail[0], sail[k], sail[k + 1], uv: ObjectPalette.uv(Index.frameWhite), awayFrom: middle + SIMD3(x * 5, 0, 0)) }
            }
        }
        mesh.addBeam(from: SIMD3(0, 1.3, -0.4), to: boom, width: 0.08, height: 0.08, paletteIndex: Index.metal)
        addPerson(at: SIMD3(0.45, 0.55, 1.9), jacket: Index.flowerBlue, into: &mesh)
        return mesh
    }

    /// Both oars of a rowing boat, to be turned about the upright axis (one of them the other way round: `side` -1 or 1).
    public static func oarMesh(side: Float) -> MeshData {
        var mesh = MeshData()
        mesh.addBeam(from: SIMD3(-0.35 * side, 0.12, 0), to: SIMD3(1.45 * side, -0.38, 0), width: 0.06, height: 0.05, paletteIndex: Index.wallWood)
        mesh.addBeam(from: SIMD3(1.45 * side, -0.38, 0), to: SIMD3(1.85 * side, -0.5, 0), width: 0.16, height: 0.04, paletteIndex: Index.wallWood)
        return mesh
    }
    public static func oarPlace(side: Float) -> SIMD3<Float> { SIMD3(0.68 * side, 0.45, -0.1) }
}
