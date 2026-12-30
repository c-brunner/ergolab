// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Roe deer that step out of the wood onto a meadow in the evening and the early morning. Made up, always the same for a piece of the way, like `AlpineAnimals`,
/// whose pose they share.
public enum RoeDeer {
    /// Around sunrise and sunset and by night.
    public static func areOut(sunElevation: Double) -> Bool { sunElevation < 9 }

    /// The deer of a piece of the way (`AlpineAnimals.length`). `nil`: the heights are not there yet.
    public static func animals(piece: Int, route: LocalRoute, treeline: Double, isMeadow: (_ east: Double, _ north: Double) -> Bool, isWood: (_ east: Double, _ north: Double) -> Bool,
                               heightAt: (_ east: Double, _ north: Double) -> Double?) -> [AlpineAnimals.Animal]? {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 23, 2_903))
        guard random.unit() < 0.6 else { return [] }
        // The edge of a wood near the way: some places are tried.
        for _ in 0..<14 {
            let along = (Double(piece) + random.unit()) * AlpineAnimals.length, side = random.unit() < 0.5 ? -1.0 : 1.0, off = random.range(24, 85)
            guard along < route.totalMeters else { continue }
            let t = route.tangent(at: along), middle = route.point(at: along) + SIMD2(t.y, -t.x) * side * off
            guard isMeadow(middle.x, middle.y), (0..<8).contains(where: { k in let a = Double(k) * .pi / 4; return isWood(middle.x + cos(a) * 24, middle.y + sin(a) * 24) }) else { continue }
            guard let ground = heightAt(middle.x, middle.y) else { return nil }
            guard ground < treeline - 100 else { return [] }
            var found: [AlpineAnimals.Animal] = []
            for _ in 0..<(1 + Int(random.unit() * 3)) {
                let a = random.unit() * 2 * .pi, p = middle + SIMD2(cos(a), sin(a)) * random.range(1.5, 7), turn = random.unit() * 2 * .pi, own = random.unit()
                guard isMeadow(p.x, p.y), route.distanceToRoute(east: p.x, north: p.y) > 15, !found.contains(where: { hypot(Double($0.foot.x) - p.x, Double(-$0.foot.z) - p.y) < 2 }) else { continue }
                guard let h = heightAt(p.x, p.y) else { return nil }
                // (At most one buck.)
                found.append(.init(kind: found.isEmpty && own < 0.5 ? .buck : .doe, foot: SIMD3(Float(p.x), Float(h), Float(-p.y)), turn: Float(turn), own: own))
            }
            return found
        }
        return []
    }

    // MARK: Meshes (they look along -z)

    private typealias Index = ObjectPalette.Index
    public static let neck = SIMD3<Float>(0, 0.76, -0.36), graze: Float = -2.15

    public static func body() -> MeshData {
        var mesh = MeshData()
        FieldLife.addBody([(-0.46, 0.7, 0.1, 0.09), (-0.34, 0.7, 0.155, 0.14), (0, 0.67, 0.155, 0.145), (0.28, 0.71, 0.165, 0.14), (0.42, 0.75, 0.1, 0.09)], at: .zero, forward: SIMD3(0, 0, -1), side: SIMD3(1, 0, 0),
                          colours: (Index.balconyWood, Index.balconyWood, Index.wallWood), into: &mesh)
        for x: Float in [-0.075, 0.075] { for z: Float in [-0.29, 0.31] { mesh.addBeam(from: SIMD3(x, 0.6, z), to: SIMD3(x, -0.06, z), width: 0.042, height: 0.042, paletteIndex: Index.shutterBrown) } }
        // The light patch behind.
        mesh.addEllipsoid(center: SIMD3(0, 0.72, 0.43), radii: SIMD3(0.085, 0.1, 0.05), axisX: SIMD3(1, 0, 0), axisY: SIMD3(0, 1, 0), axisZ: SIMD3(0, 0, 1), sides: 8, rings: 6, paletteIndex: Index.frameWhite)
        return mesh
    }

    public static func head(isBuck: Bool) -> MeshData {
        var mesh = MeshData()
        let nape = SIMD3<Float>(0, 0.4, -0.2), nose = nape + SIMD3(0, -0.07, -0.2)
        mesh.addBeam(from: SIMD3(0, -0.05, 0.06), to: nape, width: 0.095, height: 0.12, paletteIndex: Index.balconyWood)
        mesh.addBeam(from: nape + SIMD3(0, 0.01, 0.04), to: nose, width: 0.095, height: 0.1, paletteIndex: Index.balconyWood)
        mesh.addBeam(from: nose, to: nose + SIMD3(0, -0.012, -0.035), width: 0.06, height: 0.06, paletteIndex: Index.tyre)
        for x: Float in [-1, 1] {
            mesh.addBeam(from: nape + SIMD3(x * 0.04, 0.04, 0.03), to: nape + SIMD3(x * 0.13, 0.16, 0.05), width: 0.055, height: 0.025, paletteIndex: Index.shutterBrown)
            guard isBuck else { continue }
            let top = nape + SIMD3(x * 0.07, 0.25, 0.01)
            mesh.addBeam(from: nape + SIMD3(x * 0.03, 0.04, -0.01), to: top, width: 0.02, height: 0.02, paletteIndex: Index.trunk)
            mesh.addBeam(from: nape + SIMD3(x * 0.055, 0.15, 0), to: nape + SIMD3(x * 0.065, 0.21, -0.07), width: 0.014, height: 0.014, paletteIndex: Index.trunk)
        }
        return mesh
    }
}
