// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Animals above the tree line: marmots close to the way, which slip into their burrows when the rider comes, and small groups of chamois on the slopes.
/// Made up, always the same for a place. (The map knows nothing of them.)
public enum AlpineAnimals {
    /// (Doe and buck: `RoeDeer`.)
    public enum Kind: Sendable, Equatable { case marmot, chamois, doe, buck }
    public struct Animal: Sendable, Equatable {
        public var kind: Kind
        /// Its feet, which way it looks (a turn about the upright axis; the meshes look along -z), and a number of its own (0 ..< 1).
        public var foot: SIMD3<Float>, turn: Float, own: Double
    }

    /// Metres of the way that share one group, and how far before and behind the rider the groups exist.
    public static let length = 150.0
    static let chamoisAhead = 620.0, back = 160.0
    /// Drawn somewhat larger than real ones, so that a marmot can be made out.
    static let marmotSize: Float = 1.35

    public static func pieces(at distance: Double, total: Double) -> [Int] {
        guard total > 0 else { return [] }
        return Array(max(Int((distance - back) / length), 0)...max(Int(min(distance + chamoisAhead, total - 1) / length), 0))
    }

    /// The animals of a piece. `nil`: the heights are not there yet. `isOpen`: ground that they can stand on.
    public static func animals(piece: Int, route: LocalRoute, season: LiveSeason, isDay: Bool = true, treeline: Double, isOpen: (_ east: Double, _ north: Double) -> Bool,
                               heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Animal]? {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 11, 1777))
        let roll = random.unit(), along = (Double(piece) + random.range(0.2, 0.8)) * length
        guard along < route.totalMeters, roll < 0.62 else { return [] }
        let kind: Kind = roll < 0.36 ? .marmot : .chamois
        // (Marmots sleep in their burrows at night and through the winter.)
        guard kind == .chamois || (isDay && (season == .summer || season == .spring)) else { return [] }
        let p = route.point(at: along), t = route.tangent(at: along), side = random.unit() < 0.5 ? -1.0 : 1.0
        guard let ground = heightAt(p.x, p.y) else { return nil }
        guard ground > treeline + 30, ground < treeline + 950 else { return [] }
        let middle = p + SIMD2(t.y, -t.x) * side * (kind == .marmot ? random.range(7, 13) : random.range(38, 95)), count = kind == .marmot ? 2 + Int(random.unit() * 3) : 3 + Int(random.unit() * 4)
        var found: [Animal] = []
        for _ in 0..<count {
            let a = random.unit() * 2 * .pi, r = random.unit().squareRoot() * (kind == .marmot ? 4 : 14), place = middle + SIMD2(cos(a), sin(a)) * r, turn = random.unit() * 2 * .pi, own = random.unit()
            guard route.distanceToRoute(east: place.x, north: place.y) > (kind == .marmot ? 4.2 : 22), isOpen(place.x, place.y),
                  !found.contains(where: { hypot(Double($0.foot.x) - place.x, Double(-$0.foot.z) - place.y) < (kind == .marmot ? 0.9 : 2.5) }) else { continue }
            guard let h = heightAt(place.x, place.y) else { return nil }
            found.append(Animal(kind: kind, foot: SIMD3(Float(place.x), Float(h), Float(-place.y)), turn: Float(turn), own: own))
        }
        return found
    }

    public struct Pose: Sendable, Equatable {
        /// How far it is above its burrow (0 = gone), whether a marmot stands upright, the lift of a head from the grass (radians), 0 ... 1 out of the haze.
        public var up: Float, isUpright: Bool, head: Float, turn: Float, clear: Float
    }

    /// `away`: metres to the rider.
    public static func pose(_ animal: Animal, time: Double, away: Float) -> Pose {
        let clock = time + animal.own * 1000
        switch animal.kind {
        case .marmot:
            // On all fours, or upright on guard: all of them when somebody comes nearer.
            let period = 9 + 8 * animal.own, watches = Int((clock / period).rounded(.down)) % 3 == 0
            return Pose(up: smoothstep(13, 21, away), isUpright: watches || away < 55, head: 0, turn: animal.turn, clear: smoothstep(130, 100, away))
        case .chamois, .doe, .buck:
            let period = 14 + 9 * animal.own, t = clock - (clock / period).rounded(.down) * period
            let looks = smoothstep(0, 0.8, Float(t)) * smoothstep(Float(period * 0.4), Float(period * 0.4 - 0.8), Float(t)), alarm = smoothstep(75, 55, away)
            return Pose(up: 1, isUpright: false, head: max(looks, alarm) + 0.03 * Float(sin(clock * 1.7)), turn: animal.turn, clear: animal.kind == .chamois ? smoothstep(590, 440, away) : smoothstep(400, 290, away))
        }
    }

    // MARK: Meshes

    private typealias Index = ObjectPalette.Index

    public static func marmotMesh(isUpright: Bool) -> MeshData {
        var mesh = MeshData()
        let s = marmotSize, coat = Index.balconyWood, dark = Index.trunk, right = SIMD3<Float>(1, 0, 0)
        func blob(_ c: SIMD3<Float>, _ r: SIMD3<Float>, _ along: SIMD3<Float>, _ colour: Int) {
            mesh.addEllipsoid(center: c * s, radii: r * s, axisX: right, axisY: along, axisZ: simd_normalize(simd_cross(right, along)), sides: 9, rings: 6, paletteIndex: colour)
        }
        let up = SIMD3<Float>(0, 1, 0), ahead = SIMD3<Float>(0, 0, -1)
        if isUpright {
            blob(SIMD3(0, 0.2, 0), SIMD3(0.105, 0.22, 0.1), up, coat)
            blob(SIMD3(0, 0.2, -0.035), SIMD3(0.075, 0.17, 0.08), up, Index.wallWood)
            blob(SIMD3(0, 0.44, -0.03), SIMD3(0.06, 0.085, 0.065), simd_normalize(SIMD3(0, 0.45, -1)), coat)
            blob(SIMD3(0, 0.43, -0.1), SIMD3(0.034, 0.034, 0.03), ahead, Index.trimLight)
            for x: Float in [-1, 1] {
                blob(SIMD3(x * 0.085, 0.27, -0.07), SIMD3(0.024, 0.08, 0.024), simd_normalize(SIMD3(-x * 0.4, -1, -0.5)), dark)
                blob(SIMD3(x * 0.07, 0.02, -0.06), SIMD3(0.03, 0.065, 0.025), ahead, dark)
                blob(SIMD3(x * 0.048, 0.5, 0), SIMD3(0.016, 0.018, 0.012), up, dark)
            }
            blob(SIMD3(0, 0.05, 0.16), SIMD3(0.03, 0.11, 0.028), SIMD3(0, 0, 1), dark)
        } else {
            blob(SIMD3(0, 0.14, 0.03), SIMD3(0.12, 0.25, 0.105), ahead, coat)
            blob(SIMD3(0, 0.19, -0.26), SIMD3(0.062, 0.09, 0.062), simd_normalize(SIMD3(0, -0.15, -1)), coat)
            blob(SIMD3(0, 0.17, -0.34), SIMD3(0.034, 0.034, 0.03), ahead, Index.trimLight)
            for x: Float in [-1, 1] {
                for z: Float in [-0.13, 0.17] { blob(SIMD3(x * 0.09, 0.05, z), SIMD3(0.03, 0.06, 0.03), up, dark) }
                blob(SIMD3(x * 0.05, 0.25, -0.22), SIMD3(0.016, 0.018, 0.012), up, dark)
            }
            blob(SIMD3(0, 0.11, 0.33), SIMD3(0.032, 0.12, 0.028), SIMD3(0, 0, 1), dark)
        }
        return mesh
    }

    /// Where the neck of a chamois begins: its head is a mesh of its own around that place.
    public static let neck = SIMD3<Float>(0, 0.88, -0.4)
    /// Radians from a head that looks ahead down to the grass.
    public static let graze: Float = -2.1

    public static func chamoisBody() -> MeshData {
        var mesh = MeshData()
        FieldLife.addBody([(-0.52, 0.8, 0.13, 0.1), (-0.4, 0.8, 0.2, 0.16), (0, 0.77, 0.2, 0.17), (0.3, 0.79, 0.21, 0.15), (0.46, 0.84, 0.14, 0.1)], at: .zero, forward: SIMD3(0, 0, -1), side: SIMD3(1, 0, 0),
                          colours: (Index.trunk, Index.shutterBrown, Index.wallWood), into: &mesh)
        for x: Float in [-0.1, 0.1] { for z: Float in [-0.34, 0.36] { mesh.addBeam(from: SIMD3(x, 0.68, z), to: SIMD3(x, -0.06, z), width: 0.06, height: 0.06, paletteIndex: Index.tyre) } }
        mesh.addBeam(from: SIMD3(0, 0.88, 0.5), to: SIMD3(0, 0.74, 0.58), width: 0.05, height: 0.05, paletteIndex: Index.tyre)
        return mesh
    }

    public static func chamoisHead() -> MeshData {
        var mesh = MeshData()
        let nape = SIMD3<Float>(0, 0.42, -0.24), nose = nape + SIMD3(0, -0.08, -0.25)
        mesh.addBeam(from: SIMD3(0, -0.04, 0.06), to: nape, width: 0.14, height: 0.17, paletteIndex: Index.shutterBrown)
        mesh.addBeam(from: nape + SIMD3(0, 0, 0.05), to: nose, width: 0.115, height: 0.13, paletteIndex: Index.trimLight)
        for x: Float in [-1, 1] {
            // The dark stripe over the eye, the ears, the horns with their hooks.
            mesh.addBeam(from: nape + SIMD3(x * 0.052, 0.015, 0), to: nose + SIMD3(x * 0.05, 0.02, 0.05), width: 0.02, height: 0.045, paletteIndex: Index.tyre)
            mesh.addBeam(from: nape + SIMD3(x * 0.05, 0.05, 0.04), to: nape + SIMD3(x * 0.14, 0.13, 0.07), width: 0.05, height: 0.03, paletteIndex: Index.shutterBrown)
            mesh.addBeam(from: nape + SIMD3(x * 0.03, 0.05, -0.02), to: nape + SIMD3(x * 0.05, 0.27, -0.03), width: 0.024, height: 0.024, paletteIndex: Index.tyre)
            mesh.addBeam(from: nape + SIMD3(x * 0.05, 0.27, -0.03), to: nape + SIMD3(x * 0.055, 0.25, 0.05), width: 0.02, height: 0.02, paletteIndex: Index.tyre)
        }
        return mesh
    }
}
