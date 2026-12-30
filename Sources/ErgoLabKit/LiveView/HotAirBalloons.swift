// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Hot-air balloons that drift over the land on calm mornings and evenings. Made up, always the same for a course, plain gores without letters.
public enum HotAirBalloons {
    /// The way is cut into pieces of this length (m); most of them have a group. A group is shown as long as the rider is within `sight` of its piece.
    public static let spacing = 5000.0, sight = 2500.0
    /// Metres a second of the wind, and the seconds for which the way of a balloon is known to be free.
    public static let wind = 1.3, seconds = 900.0
    public static let gores = 12, looks = 4

    public struct Balloon: Sendable, Equatable {
        public var start: SIMD3<Float>, way: SIMD3<Float>
        /// Which colours it has (0 ..< `looks`), and a number of its own (0 ... 1).
        public var look: Int, own: Float
    }

    /// Only with a low sun, no fog, no rain and no closed sky.
    public static func fly(sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Bool {
        sunElevation > 1 && sunElevation < 24 && sky.cloudCover < 0.7 && !sky.hasObjectHaze && precipitation == .none
    }

    public static func pieces(at distance: Double, total: Double) -> [Int] {
        let first = max(Int(((distance - sight) / spacing).rounded(.down)), 0), last = Int((min(distance + sight, total) / spacing).rounded(.down))
        return first <= last ? Array(first...last) : []
    }

    /// The balloons of a piece. Each stays above the highest ground on its way; one that would have to fly far above the rider is left out.
    /// `nil` when the ground is not known yet.
    public static func balloons(piece: Int, route: LocalRoute, seed: UInt64 = 5, heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Balloon]? {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 9, seed &+ 4211))
        guard random.unit() < 0.8 else { return [] }
        let count = 3 + Int(random.unit() * 3), middle = min((Double(piece) + random.range(0.35, 0.65)) * spacing, route.totalMeters)
        let road = route.point(at: middle)
        guard let level = heightAt(road.x, road.y) else { return nil }
        // They all drift with the same wind: of sixteen directions the one over the lowest land.
        func highest(_ from: SIMD2<Double>, _ way: SIMD2<Double>) -> Double? {
            var top = -Double.infinity
            for step in 0...9 {
                let p = from + way * (wind * seconds * Double(step) / 9)
                guard let h = heightAt(p.x, p.y) else { return nil }
                top = max(top, h)
            }
            return top
        }
        var best: (way: SIMD2<Double>, top: Double)?
        for k in 0..<16 {
            let angle = Double(k) * .pi / 8, way = SIMD2(cos(angle), sin(angle))
            guard let top = highest(road, way) else { return nil }
            if best.map({ top < $0.top }) ?? true { best = (way, top) }
        }
        guard let way = best?.way else { return nil }
        var result: [Balloon] = []
        for _ in 0..<count {
            let s = min(max(middle + random.range(-900, 900), 0), route.totalMeters), t = route.tangent(at: s), side: Double = random.unit() < 0.5 ? -1 : 1
            let p = route.point(at: s) + SIMD2(t.y, -t.x) * (side * random.range(180, 1100)), above = random.range(70, 300), look = Int(random.unit() * Double(looks)), own = Float(random.unit())
            guard let top = highest(p, way) else { return nil }
            guard top - level < 600 else { continue }
            result.append(Balloon(start: SIMD3(Float(p.x), Float(top + above), Float(-p.y)), way: SIMD3(Float(way.x * wind), 0, Float(-way.y * wind)), look: look, own: own))
        }
        return result
    }

    public static func position(_ balloon: Balloon, time: Double) -> SIMD3<Float> {
        let t = Float(min(time, seconds))
        return balloon.start + balloon.way * t + SIMD3(0, 9 * sin(t * 0.02 + balloon.own * 6), 0)
    }

    /// It comes out of the haze and goes into it again.
    public static func clear(away: Float, age: Double = 60) -> Float { smoothstep(3300, 2700, away) * smoothstep(0, 3, Float(age)) }

    /// The colours of the gores of a look.
    static func colours(_ look: Int) -> [Int] {
        typealias I = ObjectPalette.Index
        return [[I.flowerRed, I.flowerWhite], [I.flowerBlue, I.flowerYellow], [I.roofOrange, I.flowerYellow, I.flowerRed], [I.shutterGreen, I.flowerWhite, I.flowerYellow]][look % looks]
    }

    /// The outline: height above the floor of the basket and radius (m).
    static let outline: [SIMD2<Float>] = [SIMD2(4.2, 1.3), SIMD2(7, 3.4), SIMD2(10, 5.9), SIMD2(13, 7.9), SIMD2(16, 9), SIMD2(18.6, 8.9), SIMD2(21, 7.6), SIMD2(22.8, 5.2), SIMD2(23.8, 2.5), SIMD2(24.1, 0)]

    /// A balloon with its basket; the floor of the basket is at the origin.
    public static func mesh(look: Int) -> MeshData {
        var mesh = MeshData()
        let colours = colours(look), parts = 2
        for gore in 0..<gores {
            let uv = ObjectPalette.uv(colours[gore % colours.count]), base = UInt32(mesh.positions.count)
            for (k, point) in outline.enumerated() {
                let before = outline[max(k - 1, 0)], after = outline[min(k + 1, outline.count - 1)], slope = simd_normalize(after - before)
                for part in 0...parts {
                    let angle = (Float(gore) + Float(part) / Float(parts)) / Float(gores) * 2 * .pi, bulge: Float = part == 1 ? 1.03 : 1
                    let out = SIMD3<Float>(cos(angle), 0, sin(angle))
                    mesh.positions.append(out * point.y * bulge + SIMD3(0, point.x, 0))
                    mesh.normals.append(simd_normalize(out * slope.x + SIMD3(0, -slope.y, 0)))
                    mesh.uvs.append(uv)
                }
            }
            let across = UInt32(parts + 1)
            for k in 0..<UInt32(outline.count - 1) {
                for part in 0..<UInt32(parts) {
                    let a = base + k * across + part
                    mesh.indices += [a, a + across, a + 1, a + 1, a + across, a + across + 1]
                }
            }
        }
        for x in [Float(-0.6), 0.6] { for z in [Float(-0.6), 0.6] { mesh.addBeam(from: SIMD3(x, 1.1, z), to: SIMD3(x * 1.5, 4.3, z * 1.5), width: 0.06, height: 0.06, paletteIndex: ObjectPalette.Index.tyre) } }
        mesh.addBeam(from: SIMD3(0, 0.55, -0.7), to: SIMD3(0, 0.55, 0.7), width: 1.4, height: 1.1, paletteIndex: ObjectPalette.Index.balconyWood)
        return mesh
    }
}
