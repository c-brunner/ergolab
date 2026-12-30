// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Raised hides of hunters: a ladder with a seat, or a small box with a roof on legs, at the edge of a wood, looking over the meadow or field.
public enum RaisedHide {
    public struct Hide: Sendable, Equatable {
        public var place: SIMD2<Double>, height: Double, facing: SIMD2<Double>, low: Double
        public var isBox: Bool, own: Int
    }
    /// One at most in a piece of this length (m); how far from the way; open land in front of it; metres to the next house.
    static let spacing = 700.0, away = 30.0...120.0, view = [12.0, 25, 40], houses = 60.0, clear = 2.8, share = 0.6

    static func hides(route: LocalRoute, from start: Double, to end: Double, on ground: WoodEdge.Ground) -> [Hide] {
        var found: [Hide] = []
        for piece in Int((start / spacing).rounded(.up))..<max(Int((end / spacing).rounded(.up)), Int((start / spacing).rounded(.up))) {
            var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 2, 8_101))
            guard random.unit() < share else { continue }
            let from = Double(piece) * spacing, isBox = random.unit() < 0.55, own = Int(random.unit() * 1000)
            let edges = WoodEdge.edges(route: route, from: max(from, start) + 12, to: min(from + spacing, end) - 12, reach: away.upperBound, on: ground)
            guard !edges.isEmpty else { continue }
            let first = Int(random.unit() * Double(edges.count))
            for k in edges.indices {
                let edge = edges[(first + k) % edges.count], facing = -edge.toWood, side = SIMD2(facing.y, -facing.x)
                guard let place = WoodEdge.before(edge, clear: clear, on: ground), away.contains(route.distanceToRoute(east: place.x, north: place.y, limit: 150)),
                      view.allSatisfy({ ground.isOpen(place + facing * $0) }) else { continue }
                let feet = [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { place + side * $0.0 + facing * $0.1 * 1.2 }
                // (Also the foot of the ladder; and no street right in front of it.)
                guard ground.isFree([place, place + facing * 6], houses: houses, streets: 10), ground.isFree(feet + [place + facing * 2.4, place - side * 2], houses: houses) else { continue }
                let heights = (feet + [place]).map { ground.yard.heightAt($0.x, $0.y) }
                guard heights.allSatisfy({ $0 != nil }) else { break }
                let known = heights.compactMap { $0 }
                guard known.max()! - known.min()! < 1.3 else { continue }
                found.append(Hide(place: place, height: known.last!, facing: facing, low: known.min()!, isBox: isBox, own: own))
                break
            }
        }
        return found
    }

    private typealias I = ObjectPalette.Index

    static func add(_ hide: Hide, hasSnow: Bool, into mesh: inout MeshData) {
        let p = Placement(at: hide.place, height: hide.height, facing: hide.facing), foot = Float(hide.low - hide.height) - 0.4, floor: Float = hide.isBox ? 3.1 : 2.6
        func pole(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ thick: Float, _ colour: Int) { mesh.addBeam(from: a, to: b, width: thick, height: thick, paletteIndex: colour) }
        // Four legs that stand wider below, and struts between them.
        let wide: Float = hide.isBox ? 0.62 : 0.5, deep: Float = hide.isBox ? 0.6 : 0.45
        func leg(_ x: Float, _ z: Float, _ y: Float) -> SIMD3<Float> { let out = 1 + 0.38 * (1 - (y - foot) / (floor - foot)); return p.point(x * wide * out, y, z * deep * out) }
        for (x, z) in [(Float(-1), Float(-1)), (1, -1), (1, 1), (-1, 1)] { pole(leg(x, z, foot), leg(x, z, floor), 0.13, I.trunk) }
        for x: Float in [-1, 1] { pole(leg(x, -1, 0.5), leg(x, 1, floor - 0.5), 0.07, I.balconyWood) }
        pole(leg(-1, 1, 0.5), leg(1, 1, floor - 0.5), 0.07, I.balconyWood)
        mesh.addBox(p, x: (-wide - 0.1)...(wide + 0.1), y: floor...(floor + 0.09), z: (-deep - 0.08)...(deep + 0.08), front: I.balconyWood, side: I.balconyWood, top: hasSnow && !hide.isBox ? I.snow : I.wallWood, bottom: true)
        // The ladder: at the side of the box, in front of the open seat.
        let slope: Float = 0.8
        func rung(_ side: Float, _ t: Float) -> SIMD3<Float> {
            let y = foot + (floor + 0.7 - foot) * t, out = slope * (1 - t)
            return hide.isBox ? p.point(-wide - 0.14 - out, y, side * 0.24) : p.point(side * 0.24, y, -deep - 0.12 - out)
        }
        for side: Float in [-1, 1] { pole(rung(side, 0), rung(side, 1), 0.075, I.trunk) }
        for k in 1...9 { let t = 0.06 + Float(k) * 0.088; pole(rung(-1, t), rung(1, t), 0.055, I.wallWood) }
        let base = floor + 0.09, eaves = base + 1.75
        if hide.isBox {
            let w = wide + 0.06, d = deep + 0.06
            // Walls of boards up to the sill; above it posts, and dark openings to the front and the sides.
            mesh.addBox(p, x: -w...w, y: base...(base + 0.95), z: -d...d, front: I.wallWood, side: I.balconyWood, top: I.trunk)
            mesh.addBox(p, x: (-w + 0.05)...(w - 0.05), y: (base + 0.95)...(base + 1.45), z: (-d + 0.05)...(d - 0.05), front: I.tyre, side: I.tyre, top: I.tyre)
            mesh.addBox(p, x: -w...w, y: (base + 1.42)...(eaves), z: -d...d, front: I.wallWood, side: I.balconyWood, top: I.trunk, bottom: true)
            for (x, z) in [(-w, -d), (w, -d), (w, d), (-w, d)] { pole(p.point(x, base, z), p.point(x, eaves, z), 0.09, I.trunk) }
            for k in 1...4 { let y = base + Float(k) * 0.19; mesh.addBox(p, x: (-w - 0.008)...(w + 0.008), y: y...(y + 0.018), z: (-d - 0.008)...(d + 0.008), front: I.trunk, side: I.trunk, top: I.trunk) }
            mesh.addBox(p, x: -w...w, y: (base + 0.95)...(base + 1.42), z: (d - 0.04)...d, front: I.balconyWood, side: I.balconyWood, top: I.trunk)
        } else {
            mesh.addBox(p, x: (-wide + 0.05)...(wide - 0.05), y: (base + 0.4)...(base + 0.46), z: 0.02...(deep - 0.02), front: I.wallWood, side: I.balconyWood, top: hasSnow ? I.snow : I.wallWood, bottom: true)
            for x: Float in [-1, 1] {
                pole(p.point(x * wide, base, deep), p.point(x * wide, eaves + 0.1, deep), 0.09, I.trunk)
                pole(p.point(x * wide, base, -deep), p.point(x * wide, hide.own % 2 == 0 ? eaves + 0.28 : base + 0.9, -deep), 0.09, I.trunk)
                pole(p.point(x * wide, base + 0.88, -deep), p.point(x * wide, base + 0.88, deep), 0.07, I.balconyWood)
            }
            pole(p.point(-wide, base + 0.88, -deep), p.point(wide, base + 0.88, -deep), 0.07, I.balconyWood)
            for y in [Float(0.65), 0.88] { mesh.addBox(p, x: -wide...wide, y: (base + y)...(base + y + 0.15), z: (deep - 0.02)...(deep + 0.02), front: I.wallWood, side: I.balconyWood, top: I.wallWood) }
            guard hide.own % 2 == 0 else { return }
        }
        // The roof falls to the back.
        let reach = wide + 0.24, front = -deep - 0.32, back = deep + 0.3, high = eaves + 0.3, low = eaves + 0.03
        func roof(_ lift: Float, _ thick: Float, _ colour: Int, _ edge: Int) {
            let top = [p.point(-reach, high + lift + thick, front), p.point(reach, high + lift + thick, front), p.point(reach, low + lift + thick, back), p.point(-reach, low + lift + thick, back)], under = top.map { $0 - SIMD3(0, thick, 0) }
            let inside = (top[0] + under[2]) / 2
            mesh.addFlatQuad(top[0], top[1], top[2], top[3], uv: ObjectPalette.uv(colour), awayFrom: inside)
            mesh.addFlatQuad(under[0], under[1], under[2], under[3], uv: ObjectPalette.uv(I.trunk), awayFrom: inside)
            for k in 0..<4 { mesh.addFlatQuad(top[k], top[(k + 1) % 4], under[(k + 1) % 4], under[k], uv: ObjectPalette.uv(edge), awayFrom: inside) }
        }
        roof(0, 0.07, I.plinth, I.trunk)
        if hasSnow { roof(0.07, 0.14, I.snow, I.snow) }
    }
}
