// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Reeds that stand in belts along the shores of lakes near the way: blades and brown cattails, in the shallow water and on its edge. The map does not
/// know where reeds grow, so the belts are made up, always the same ones for a lake.
public enum ReedBelt {
    /// A place on the shore of a lake (`WaterShine.addShore`): where the water begins, which way the lake is, and the height of the water.
    public struct Bank: Sendable, Equatable {
        public var place: SIMD2<Double>, inward: SIMD2<Double>, level: Double
    }
    /// Farthest from the rider (m), where they become simpler, metres after which they are made again, highest lake (m above the sea), blades for each bank place, farthest into the lake and onto the land (m).
    static let reach = 230.0, simple = 100.0, highest = 1300.0, blades = 60, deep = 3.2, dry = 0.7

    public static let renew = 25.0

    /// 0 ... 1: how thick the reeds are at a place; about a third of a shore has some.
    static func thickness(at p: SIMD2<Double>) -> Double {
        Double(smoothstep(0.52, 0.6, Float(ValueNoise.fbm(p.x / 70, p.y / 70, octaves: 2, seed: 77))))
    }

    /// The places that can have reeds; those that come with more than one window of the map only once.
    public static func useful(_ banks: [Bank]) -> [Bank] {
        var seen = Set<SIMD2<Int>>()
        return banks.filter { $0.level < highest && thickness(at: $0.place) > 0.05 && seen.insert(SIMD2(Int($0.place.x.rounded()), Int($0.place.y.rounded()))).inserted }
    }

    /// The reeds around the rider. `keepOut`: places that must stay free (buildings).
    public static func mesh(_ banks: [Bank], around rider: SIMD2<Double>, season: LiveSeason, heightAt: (_ east: Double, _ north: Double) -> Double?, wayDistance: (_ east: Double, _ north: Double) -> Double,
                            keepOut: (SIMD2<Double>) -> Bool = { _ in false }) -> MeshData {
        belt(banks, around: rider, season: season, heightAt: heightAt, wayDistance: wayDistance, keepOut: keepOut).mesh
    }

    /// The reeds with the vertices and the foot of every blade (`swaying`).
    public static func belt(_ banks: [Bank], around rider: SIMD2<Double>, season: LiveSeason, heightAt: (_ east: Double, _ north: Double) -> Double?, wayDistance: (_ east: Double, _ north: Double) -> Double,
                            keepOut: (SIMD2<Double>) -> Bool = { _ in false }) -> (mesh: MeshData, blades: [PlantDetail.Tree]) {
        typealias I = ObjectPalette.Index
        var mesh = MeshData(), stalks: [PlantDetail.Tree] = []
        let isGreen = season == .summer || season == .spring
        let colours = (isGreen ? [I.tuft, I.tuftLight, I.tuftLight] : [I.curtain, I.wallYellow, I.balconyWood]).map(ObjectPalette.uv), head = ObjectPalette.uv(I.shutterBrown)
        for bank in banks where bank.level < highest {
            let thick = thickness(at: bank.place)
            guard thick > 0.05 else { continue }
            let away = simd_distance(bank.place, rider)
            guard away < reach, wayDistance(bank.place.x, bank.place.y) > 6 else { continue }
            var random = DeterministicRandom(seed: DeterministicRandom.seed(Int((bank.place.x * 10).rounded()), Int((bank.place.y * 10).rounded()), 78))
            let along = SIMD2(-bank.inward.y, bank.inward.x)
            // (Far away only every third one, broader; the others are the same as near, so that nothing jumps when the form changes.)
            let far = away > simple
            for n in 0..<Int(Double(blades) * thick) {
                var random = DeterministicRandom(seed: random.next())
                let p = bank.place + along * random.range(-2.2, 2.2) + bank.inward * random.range(-dry, deep)
                guard let ground = heightAt(p.x, p.y), ground < bank.level + 0.9, !keepOut(p) else { continue }
                guard !far || n % 3 == 0 else { continue }
                let first = mesh.positions.count
                let foot = SIMD3(Float(p.x), Float(max(ground, bank.level - 0.1)) - 0.05, Float(-p.y)), height = Float(random.range(1.3, 2.4)), turn = Float(random.unit()) * 2 * .pi
                defer { stalks.append(PlantDetail.Tree(vertices: first..<mesh.positions.count, foot: foot.y)) }
                let across = SIMD3(cos(turn), 0, sin(turn)) * (far ? 0.09 : 0.035), lean = SIMD3(-sin(turn), 0, cos(turn)) * height * Float(random.range(0.02, 0.22))
                let middle = foot + SIMD3(0, height * 0.6, 0) + lean * 0.4, tip = foot + SIMD3(0, height, 0) + lean, uv = colours[Int(random.unit() * 3)]
                if far {
                    add([foot - across, foot + across, tip], uv, to: &mesh)
                    continue
                }
                add([foot - across, foot + across, middle + across * 0.8, middle - across * 0.8], uv, to: &mesh)
                add([middle - across * 0.8, middle + across * 0.8, tip], uv, to: &mesh)
                if random.unit() < 0.16 {
                    let low = middle + (tip - middle) * 0.68, high = low + SIMD3(0, 0.26, 0)
                    for side in [SIMD3<Float>(0.028, 0, 0), SIMD3<Float>(0, 0, 0.028)] { add([low - side, low + side, high + side, high - side], head, to: &mesh) }
                }
            }
        }
        return (mesh, stalks)
    }

    /// How strongly they sway compared with a tree of the same height.
    static let limber: Float = 3.4
    /// The texture coordinates for `PlantGraph`: the axis that a face looks along plus the height above the water, which the wind moves.
    public static func swaying(_ mesh: MeshData, blades: [PlantDetail.Tree]) -> [SIMD2<Float>] {
        var result = PlantDetail.coordinates(mesh, trees: [])
        for blade in blades { for index in blade.vertices { result[index].y += min(max((mesh.positions[index].y - blade.foot) * limber / PlantDetail.tallest, 0), 1) * 0.9 } }
        return result
    }

    /// A flat piece seen from both sides.
    private static func add(_ corners: [SIMD3<Float>], _ uv: SIMD2<Float>, to mesh: inout MeshData) {
        let normal = simd_normalize(simd_cross(corners[1] - corners[0], corners[2] - corners[0]))
        for side in [Float(1), -1] {
            let base = UInt32(mesh.positions.count)
            mesh.positions += corners
            mesh.normals += corners.map { _ in normal * side }
            mesh.uvs += corners.map { _ in uv }
            for k in 1..<UInt32(corners.count - 1) { mesh.indices += side > 0 ? [base, base + k, base + k + 1] : [base, base + k + 1, base + k] }
        }
    }
}
