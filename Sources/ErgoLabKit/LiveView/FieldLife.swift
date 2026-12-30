// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// What stands on meadows and fields beside the way: herds of cows and sheep, and bales after the harvest. Only on land that the map calls meadow or
/// farmland; the map does not know where animals are, so the places are made up, always the same ones for a course.
public enum FieldLife {
    enum Kind: CaseIterable { case cows, sheep, bales }
    /// The way is cut into pieces of this length (m); each side of a piece has one herd, one group of bales, or nothing.
    static let spacing = 170.0
    /// How far from the edge of the way the nearest one stands, and the steepest ground (degrees).
    static let clearance = 7.0, steepest = 24.0

    /// An animal that stands: it is drawn on its own near the rider and moves (`HerdLife`).
    public struct Animal: Sendable, Equatable {
        public var isCow: Bool, foot: SIMD3<Float>, turn: Float, pick: Float
    }
    /// The parts of the mesh of an animal; the legs are only left out or in.
    struct Parts: OptionSet { var rawValue: Int; static let body = Parts(rawValue: 1), legs = Parts(rawValue: 2), head = Parts(rawValue: 4), all: Parts = [.body, .legs, .head] }

    /// Two of three graze.
    static func grazes(isCow: Bool, pick: Float) -> Bool { isCow ? Int(pick * 97) % 3 != 0 : pick < 0.75 }
    /// The four legs (forward, sideways), and where the neck begins.
    static let cowLegs: [SIMD2<Float>] = [SIMD2(-0.78, 0.2), SIMD2(-0.78, -0.2), SIMD2(0.55, 0.18), SIMD2(0.55, -0.18)], cowNeck = SIMD3<Float>(0.72, 1.12, 0)
    static let sheepLegs: [SIMD2<Float>] = [SIMD2(-0.32, 0.12), SIMD2(-0.32, -0.12), SIMD2(0.28, 0.11), SIMD2(0.28, -0.11)], sheepNeck = SIMD3<Float>(0.38, 0.66, 0)

    struct Place { var position: SIMD2<Double>; var turn: Float; var pick: Float; var isLying: Bool }

    /// What is on a side of a piece.
    static func kind(piece: Int, side: Int, land: LandClass, season: LiveSeason, seed: UInt64) -> Kind? {
        guard season != .winter else { return nil }
        var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, side, seed &+ 501))
        let roll = random.unit()
        switch land {
        case .meadow: return roll < 0.34 ? .cows : roll < 0.48 ? .sheep : roll < 0.62 && season == .summer ? .bales : nil
        case .farmland: return roll < 0.5 && season != .spring ? .bales : nil
        default: return nil
        }
    }

    /// Where the members of a group stand, around its middle. Bales lie in rows, all turned the same way.
    static func places(_ kind: Kind, middle: SIMD2<Double>, piece: Int, side: Int, seed: UInt64) -> [Place] {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, side, seed &+ 502))
        let turn = Float(random.unit()) * 2 * .pi
        if kind == .bales {
            let along = SIMD2(Double(cos(turn)), Double(sin(turn))), across = SIMD2(-along.y, along.x)
            return (0..<(6 + Int(random.unit() * 7))).map { n in
                let row = Double(n % 3) - 1, step = Double(n / 3) - 1.5
                return Place(position: middle + along * (step * 15 + random.range(-3, 3)) + across * (row * 13 + random.range(-1.5, 1.5)), turn: turn + Float(random.range(-0.15, 0.15)),
                             pick: Float(random.unit()), isLying: false)
            }
        }
        // Most of a herd looks the same way.
        return (0..<(kind == .cows ? 4 + Int(random.unit() * 6) : 7 + Int(random.unit() * 8))).map { _ in
            let away = (kind == .cows ? 20.0 : 13) * random.unit().squareRoot(), a = random.unit() * 2 * .pi
            return Place(position: middle + SIMD2(cos(a), sin(a)) * away, turn: turn + Float(random.range(-1.1, 1.1)), pick: Float(random.unit()), isLying: random.unit() < 0.3)
        }
    }

    // MARK: Meshes

    private typealias Index = ObjectPalette.Index

    /// A body along `forward`: rings of eight corners, light on the back, dark on the belly (things of the colour table have no light of their own).
    private static func addBody(_ rings: [(x: Float, y: Float, high: Float, wide: Float)], at foot: SIMD3<Float>, forward: SIMD3<Float>, side: SIMD3<Float>,
                                colours: (back: Int, flank: Int, belly: Int), into mesh: inout MeshData) {
        let corners = 8
        func point(_ r: Int, _ k: Int) -> SIMD3<Float> {
            let ring = rings[r], a = (Float(k) + 0.5) / Float(corners) * 2 * .pi
            return foot + forward * ring.x + SIMD3(0, ring.y + sin(a) * ring.high, 0) + side * (cos(a) * ring.wide)
        }
        func middle(_ r: Int) -> SIMD3<Float> { foot + forward * rings[r].x + SIMD3(0, rings[r].y, 0) }
        for k in 0..<corners {
            let height = sin((Float(k) + 1) / Float(corners) * 2 * .pi), next = (k + 1) % corners
            let uv = ObjectPalette.uv(height > 0.6 ? colours.back : height < -0.6 ? colours.belly : colours.flank)
            for r in 0..<rings.count - 1 {
                mesh.addFlatQuad(point(r, k), point(r + 1, k), point(r + 1, next), point(r, next), uv: uv, awayFrom: (middle(r) + middle(r + 1)) / 2)
            }
            mesh.addFlatTriangle(middle(0), point(0, k), point(0, next), uv: ObjectPalette.uv(colours.flank), awayFrom: middle(1))
            mesh.addFlatTriangle(middle(rings.count - 1), point(rings.count - 1, k), point(rings.count - 1, next), uv: ObjectPalette.uv(colours.flank), awayFrom: middle(rings.count - 2))
        }
    }

    static func addCow(at ground: SIMD3<Float>, turn: Float, pick: Float, isLying: Bool, into mesh: inout MeshData) { addPartsOfCow(at: ground, turn: turn, pick: pick, isLying: isLying, parts: .all, grazes: nil, into: &mesh) }

    static func addPartsOfCow(at ground: SIMD3<Float>, turn: Float, pick: Float, isLying: Bool, parts: Parts, grazes: Bool?, into mesh: inout MeshData) {
        let forward = SIMD3<Float>(cos(turn), 0, sin(turn)), side = SIMD3<Float>(-sin(turn), 0, cos(turn)), foot = ground - SIMD3(0, isLying ? 0.55 : 0, 0)
        // Brown ones with a white back, light brown ones, and white ones with brown patches.
        let coats = [(Index.trimLight, Index.shutterBrown, Index.shutterBrown), (Index.wallWood, Index.balconyWood, Index.shutterBrown), (Index.frameWhite, Index.trimLight, Index.plinth)]
        let coat = coats[min(Int(pick * 3), 2)], head = coat.1 == Index.trimLight ? Index.balconyWood : coat.1
        if parts.contains(.body) {
            addBody([(-1.0, 1.08, 0.24, 0.2), (-0.85, 1.05, 0.38, 0.3), (-0.2, 0.98, 0.42, 0.36), (0.45, 1.0, 0.4, 0.31), (0.8, 1.06, 0.3, 0.2)], at: foot, forward: forward, side: side,
                    colours: (coat.0, coat.1, coat.2), into: &mesh)
            mesh.addBeam(from: foot + forward * -1.0 + SIMD3(0, 1.2, 0), to: foot + forward * -1.08 + SIMD3(0, 0.6, 0), width: 0.05, height: 0.05, paletteIndex: coat.2)
        }
        if !isLying, parts.contains(.legs) {
            for leg in cowLegs {
                let top = foot + forward * leg.x + side * leg.y
                mesh.addBeam(from: top + SIMD3(0, 0.8, 0), to: top - SIMD3(0, 0.05, 0), width: 0.12, height: 0.12, paletteIndex: coat.2)
            }
        }
        guard parts.contains(.head) else { return }
        let grazes = !isLying && (grazes ?? Self.grazes(isCow: true, pick: pick)), neck = foot + forward * cowNeck.x + SIMD3(0, cowNeck.y, 0)
        let nape = foot + (grazes ? forward * 1.15 + SIMD3(0, 0.5, 0) : forward * 1.1 + SIMD3(0, 1.42, 0)), nose = nape + (grazes ? forward * 0.14 - SIMD3(0, 0.4, 0) : forward * 0.44 - SIMD3(0, 0.16, 0))
        mesh.addBeam(from: neck, to: nape, width: 0.24, height: 0.34, paletteIndex: coat.1)
        mesh.addBeam(from: nape, to: nose, width: 0.21, height: 0.22, paletteIndex: head)
        mesh.addBeam(from: nose, to: nose + (nose - nape) * 0.18, width: 0.19, height: 0.18, paletteIndex: Index.curtain)
        for z in [Float(-1), 1] {
            mesh.addBeam(from: nape + side * (0.08 * z), to: nape + side * (0.27 * z) + SIMD3(0, 0.02, 0), width: 0.1, height: 0.05, paletteIndex: head)
            mesh.addBeam(from: nape + side * (0.07 * z) + SIMD3(0, 0.08, 0), to: nape + side * (0.17 * z) + SIMD3(0, 0.24, 0), width: 0.035, height: 0.035, paletteIndex: Index.trimLight)
        }
    }

    static func addSheep(at ground: SIMD3<Float>, turn: Float, pick: Float, isLying: Bool, into mesh: inout MeshData) { addPartsOfSheep(at: ground, turn: turn, pick: pick, isLying: isLying, parts: .all, grazes: nil, into: &mesh) }

    static func addPartsOfSheep(at ground: SIMD3<Float>, turn: Float, pick: Float, isLying: Bool, parts: Parts, grazes: Bool?, into mesh: inout MeshData) {
        let forward = SIMD3<Float>(cos(turn), 0, sin(turn)), side = SIMD3<Float>(-sin(turn), 0, cos(turn)), foot = ground - SIMD3(0, isLying ? 0.28 : 0, 0)
        if parts.contains(.body) {
            addBody([(-0.5, 0.58, 0.14, 0.13), (-0.38, 0.58, 0.25, 0.23), (0.05, 0.57, 0.28, 0.27), (0.35, 0.6, 0.22, 0.2), (0.48, 0.62, 0.12, 0.11)], at: foot, forward: forward, side: side,
                    colours: (Index.frameWhite, Index.trimLight, Index.curtain), into: &mesh)
        }
        let head = pick < 0.3 ? Index.tyre : Index.trimLight, grazes = !isLying && (grazes ?? Self.grazes(isCow: false, pick: pick))
        if parts.contains(.head) {
            let nape = foot + forward * 0.5 + SIMD3(0, grazes ? 0.42 : 0.82, 0), nose = nape + (grazes ? forward * 0.12 - SIMD3(0, 0.25, 0) : forward * 0.25 - SIMD3(0, 0.08, 0))
            mesh.addBeam(from: foot + forward * 0.38 + SIMD3(0, 0.66, 0), to: nape, width: 0.16, height: 0.18, paletteIndex: Index.trimLight)
            mesh.addBeam(from: nape, to: nose, width: 0.13, height: 0.14, paletteIndex: head)
        }
        guard !isLying, parts.contains(.legs) else { return }
        for leg in sheepLegs {
            let top = foot + forward * leg.x + side * leg.y
            mesh.addBeam(from: top + SIMD3(0, 0.4, 0), to: top - SIMD3(0, 0.05, 0), width: 0.06, height: 0.06, paletteIndex: head)
        }
    }

    /// A round bale of 1.5 m: straw, or hay wrapped in white foil.
    static func addBale(at ground: SIMD3<Float>, turn: Float, isWrapped: Bool, into mesh: inout MeshData) {
        let axis = SIMD3<Float>(-sin(turn), 0, cos(turn)), out = SIMD3<Float>(cos(turn), 0, sin(turn)), radius: Float = 0.75, middle = ground + SIMD3(0, radius - 0.06, 0), corners = 14
        func point(_ k: Int, _ end: Float) -> SIMD3<Float> {
            let a = Float(k) / Float(corners) * 2 * .pi
            return middle + axis * (0.62 * end) + (out * cos(a) + SIMD3(0, sin(a), 0)) * radius
        }
        for k in 0..<corners {
            let height = sin((Float(k) + 0.5) / Float(corners) * 2 * .pi)
            let colour = isWrapped ? (height > 0.3 ? Index.frameWhite : height > -0.4 ? Index.trimLight : Index.plinth) : (height > 0.3 ? Index.wallYellow : height > -0.4 ? Index.curtain : Index.balconyWood)
            mesh.addFlatQuad(point(k, -1), point(k, 1), point(k + 1, 1), point(k + 1, -1), uv: ObjectPalette.uv(colour), awayFrom: middle)
            for end in [Float(-1), 1] {
                mesh.addFlatTriangle(middle + axis * (0.62 * end), point(k, end), point(k + 1, end), uv: ObjectPalette.uv(isWrapped ? Index.trimLight : k % 2 == 0 ? Index.curtain : Index.wallBeige), awayFrom: middle)
            }
        }
    }

    // MARK: Fallen leaves

    /// Leaves around the foot of a tree: places relative to it, thinner further out.
    static func fallen(height: Float, seed: UInt64) -> [(offset: SIMD2<Double>, turn: Float, size: Float, lift: Float, isLight: Bool)] {
        var random = DeterministicRandom(seed: seed)
        let reach = Double(height) * 0.55
        return (0..<min(Int(height * 15), 170)).map { n in
            // (The wind has carried every fourth one further.)
            let away = reach * pow(random.unit(), 0.7) * (n % 4 == 0 ? 2.2 : 1), a = random.unit() * 2 * .pi
            return (SIMD2(cos(a), sin(a)) * away, Float(random.unit()) * 2 * .pi, Float(random.range(0.08, 0.14)), Float(random.unit()), random.unit() < 0.5)
        }
    }

    static func addLeaf(at p: SIMD3<Float>, turn: Float, size: Float, tilt: Float, isLight: Bool, into mesh: inout MeshData) {
        let a = SIMD3<Float>(cos(turn), tilt, sin(turn)) * size, b = SIMD3<Float>(-sin(turn), -tilt * 0.5, cos(turn)) * (size * 0.62)
        mesh.addFlatQuad(p - a, p - b, p + a, p + b, uv: ObjectPalette.uv(isLight ? Index.leafLight : Index.leaf), awayFrom: p - SIMD3(0, 1, 0))
    }
}
