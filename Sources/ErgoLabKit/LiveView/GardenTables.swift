// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A table with chairs under a parasol beside some homes in summer. Plain colours.
public enum GardenTables {
    public struct Table: Sendable, Equatable {
        /// The foot of the parasol, how the ground rises (x east, y north), and a number of its own.
        public var foot: SIMD3<Float>, slope: SIMD2<Float>, own: Int
    }
    static let radius = 1.6, reach = 55.0, limit = 8

    /// On dry summer days; they stay outside for the night.
    public static func standOutside(season: LiveSeason, precipitation: PrecipitationKind) -> Bool { season == .summer && precipitation == .none }
    /// Open while the sun is up, closed in the evening.
    public static func areOpen(sunElevation: Double) -> Bool { sunElevation > 7 }

    /// One of four homes near the way has one, mostly on the side that is seen from there.
    static func tables(homes: [BuildingMesh.Home], from start: Double, to end: Double, places: inout VillagePlaces) -> [Table] {
        var found: [Table] = []
        for home in homes where home.ring.count >= 3 && found.count < limit {
            var random = home.random(9_107)
            let middle = home.middle
            guard random.unit() < 0.27, let toWay = VillagePlaces.towardsWay(middle, route: places.route, from: start, to: end, within: reach) else { continue }
            let own = Int(random.unit() * 1000), first = atan2(toWay.y, toWay.x) + random.range(-0.5, 0.5), near = places.around(middle)
            for turn in [0.0, 0.7, -0.7, 1.3, -1.3, 1.8, -1.8] {
                let out = SIMD2(cos(first + turn), sin(first + turn)), edge = home.ring.map { simd_dot($0 - middle, out) }.max() ?? 0, p = middle + out * (edge + radius + 0.8)
                guard near.isFree(p, radius: radius, wall: 0.3), let plane = near.plane(p, radius: radius, steep: 0.12) else { continue }
                found.append(Table(foot: SIMD3(Float(p.x), Float(plane.height), Float(-p.y)), slope: SIMD2(Float(plane.slope.x), Float(plane.slope.y)), own: own))
                places.things.append((p, radius + 0.3))
                break
            }
        }
        return found
    }

    private typealias I = ObjectPalette.Index
    /// The cloth from above and, darker, from below.
    private static let cloths = [(I.frameWhite, I.trimLight), (I.wallYellow, I.wallBeige), (I.shutterGreen, I.roofGreen), (I.shutterRed, I.wallBrick), (I.wallBeige, I.curtain)]

    static func add(_ table: Table, isOpen: Bool, into mesh: inout MeshData) {
        let foot = table.foot, up = SIMD3<Float>(0, 1, 0), cloth = cloths[table.own % cloths.count], isWood = table.own / 7 % 2 == 0, stuff = isWood ? I.balconyWood : I.frameWhite, turn = Float(table.own % 63) * 0.1
        func ground(_ x: Float, _ z: Float) -> Float { table.slope.x * x - table.slope.y * z }
        mesh.addBeam(from: foot - up * 0.1, to: foot + up * 2.5, width: 0.045, height: 0.045, paletteIndex: isWood ? I.wallWood : I.metal)
        let sides = 8
        func round(_ k: Int, _ radius: Float, _ height: Float) -> SIMD3<Float> { let a = Float(k) / Float(sides) * 2 * .pi + turn; return foot + SIMD3(cos(a) * radius, height, sin(a) * radius) }
        let inside = foot + up * 1.9, far = foot + up * 9
        for k in 0..<sides {
            if isOpen {
                let top = foot + up * 2.5, a = round(k, 1.4, 2.08), b = round(k + 1, 1.4, 2.08), a2 = a - up * 0.13, b2 = b - up * 0.13
                mesh.addFlatTriangle(top, a, b, uv: ObjectPalette.uv(cloth.0), awayFrom: inside)
                mesh.addFlatTriangle(top - up * 0.02, a, b, uv: ObjectPalette.uv(cloth.1), awayFrom: far)
                mesh.addFlatQuad(a, b, b2, a2, uv: ObjectPalette.uv(cloth.1), awayFrom: inside)
                mesh.addFlatQuad(a, b, b2, a2, uv: ObjectPalette.uv(cloth.1), awayFrom: (a + b) - inside)
            } else {
                // Folded: a slim bundle, held together in the middle.
                let rings: [(Float, Float)] = [(0.13, 1.12), (0.085, 1.5), (0.12, 1.75), (0.03, 2.52)]
                for (low, high) in zip(rings, rings.dropFirst()) { mesh.addFlatQuad(round(k, low.0, low.1), round(k + 1, low.0, low.1), round(k + 1, high.0, high.1), round(k, high.0, high.1), uv: ObjectPalette.uv(k % 2 == 0 ? cloth.0 : cloth.1), awayFrom: inside) }
                mesh.addFlatTriangle(foot + up * 1.12, round(k, 0.13, 1.12), round(k + 1, 0.13, 1.12), uv: ObjectPalette.uv(cloth.1), awayFrom: inside)
            }
            // The table: a round top; the pole goes through it.
            let c = foot + up * 0.72, a = round(k, 0.5, 0.72), b = round(k + 1, 0.5, 0.72), a2 = a - up * 0.04, b2 = b - up * 0.04
            mesh.addFlatTriangle(c, a, b, uv: ObjectPalette.uv(stuff), awayFrom: foot)
            mesh.addFlatTriangle(c - up * 0.04, a2, b2, uv: ObjectPalette.uv(I.shutterBrown), awayFrom: far)
            mesh.addFlatQuad(a, b, b2, a2, uv: ObjectPalette.uv(isWood ? I.wallWood : I.trimLight), awayFrom: c)
        }
        mesh.addBeam(from: foot - up * 0.1, to: foot + up * 0.09, width: 0.42, height: 0.42, paletteIndex: I.wallConcrete)
        for k in 0..<3 {
            let a = Float(k) * 2.1 + turn + 0.4, chairs = 2 + table.own / 3 % 2
            guard k < chairs else { continue }
            let out = SIMD3(cos(a), 0, sin(a)), side = SIMD3(-out.z, 0, out.x), away = 0.86 + Float((table.own + k * 5) % 4) * 0.05, base = foot + out * away + up * ground(out.x * away, out.z * away)
            mesh.addBeam(from: base - out * 0.2 + up * 0.44, to: base + out * 0.2 + up * 0.44, width: 0.42, height: 0.04, paletteIndex: stuff)
            mesh.addBeam(from: base + out * 0.22 - side * 0.21 + up * 0.75, to: base + out * 0.22 + side * 0.21 + up * 0.75, width: 0.03, height: 0.26, paletteIndex: stuff)
            for x: Float in [-0.18, 0.18] {
                for z: Float in [-0.17, 0.21] { mesh.addBeam(from: base + side * x + out * z - up * 0.12, to: base + side * x + out * z + up * (z > 0 ? 0.8 : 0.43), width: 0.03, height: 0.03, paletteIndex: isWood ? I.wallWood : I.trimLight) }
            }
        }
    }
}
