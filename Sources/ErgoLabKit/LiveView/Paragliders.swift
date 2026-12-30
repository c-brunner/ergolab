// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Paragliders that circle over the slopes on fair days. Made up, always the same for a course; plain wings without letters.
public enum Paragliders {
    public static let spacing = 2600.0, looks = 4
    static let sight = 2100.0
    /// Metres a second, and the least difference in height of the land around.
    static let speed = 9.5, relief = 260.0

    public struct Glider: Sendable, Equatable {
        /// The middle of its circles, the circle (m), where it starts and which way round (radians a second).
        public var centre: SIMD3<Float>, radius: Float, start: Float, turn: Float
        public var look: Int
    }

    public static func fly(sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind, season: LiveSeason) -> Bool {
        sunElevation > 12 && season != .winter && sky.cloudCover < 0.8 && sky.sunVisibility > 0.4 && !sky.hasObjectHaze && precipitation == .none
    }

    public static func pieces(at distance: Double, total: Double) -> [Int] {
        guard total > 0 else { return [] }
        return Array(max(Int((distance - sight) / spacing), 0)...max(Int(min(distance + sight, total - 1) / spacing), 0))
    }

    /// `nil`: the heights are not known yet.
    public static func gliders(piece: Int, route: LocalRoute, heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Glider]? {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 17, 6_607))
        guard random.unit() < 0.7 else { return [] }
        let along = min((Double(piece) + random.range(0.3, 0.7)) * spacing, route.totalMeters), road = route.point(at: along)
        var heights: [Double] = []
        for k in 0..<12 {
            let a = Double(k) * .pi / 6
            guard let h = heightAt(road.x + cos(a) * 1100, road.y + sin(a) * 1100) else { return nil }
            heights.append(h)
        }
        guard let low = heights.min(), let high = heights.max(), high - low > relief, let level = heightAt(road.x, road.y) else { return [] }
        // They fly where the land rises.
        let uphill = Double(heights.firstIndex(of: high) ?? 0) * .pi / 6
        var found: [Glider] = []
        for _ in 0..<(1 + Int(random.unit() * 2.99)) {
            let a = uphill + random.range(-0.9, 0.9), p = road + SIMD2(cos(a), sin(a)) * random.range(260, 720), radius = random.range(38, 62)
            var top = -Double.infinity
            for k in 0..<12 {
                let b = Double(k) * .pi / 6
                for r in [radius * 0.5, radius + 12] {
                    guard let h = heightAt(p.x + cos(b) * r, p.y + sin(b) * r) else { return nil }
                    top = max(top, h)
                }
            }
            let y = max(top + random.range(55, 130), level + 60)
            guard y - level < 480, !found.contains(where: { simd_distance(SIMD2($0.centre.x, $0.centre.z), SIMD2(Float(p.x), Float(-p.y))) < 150 }) else { continue }
            found.append(Glider(centre: SIMD3(Float(p.x), Float(y), Float(-p.y)), radius: Float(radius), start: Float(random.unit() * 2 * .pi), turn: Float((random.unit() < 0.5 ? -1 : 1) * speed / radius),
                                look: Int(random.unit() * Double(looks)) % looks))
        }
        return found
    }

    /// The seat of the pilot is the origin of the mesh, which looks along -z. It leans into its circle and rises and sinks slowly.
    public static func pose(_ glider: Glider, time: Double) -> (position: SIMD3<Float>, orientation: simd_quatf) {
        let t = Float(time.truncatingRemainder(dividingBy: 36_000)), a = glider.start + glider.turn * t, side: Float = glider.turn < 0 ? -1 : 1
        let ahead = SIMD3(-sin(a), 0, cos(a)) * side, lean = atan(Float(speed * speed) / (glider.radius * 9.81))
        let position = glider.centre + SIMD3(cos(a) * glider.radius, 22 * sin(t * 0.021 + glider.start), sin(a) * glider.radius)
        // (The middle of the circle lies to the right for a positive turn: the top of the wing leans that way.)
        return (position, simd_quatf(angle: atan2(-ahead.x, -ahead.z), axis: [0, 1, 0]) * simd_quatf(angle: -side * lean, axis: [0, 0, 1]))
    }
    /// Out of the haze by the distance to the rider.
    public static func clear(away: Float) -> Float { smoothstep(2000, 1500, away) }

    public static func mesh(look: Int) -> MeshData {
        typealias I = ObjectPalette.Index
        var mesh = MeshData()
        let colours = [[I.flowerRed, I.flowerWhite], [I.flowerBlue, I.flowerYellow], [I.roofOrange, I.flowerWhite], [I.flowerYellow, I.flowerRed]][look % looks], cells = 14, above: Float = 6.2
        // The wing: an arch from tip to tip, thick in front, thin behind.
        func section(_ k: Int) -> [SIMD3<Float>] {
            let u = Float(k) / Float(cells) * 2 - 1, a = u * 0.95, middle = SIMD3<Float>(sin(a) * 5.6, above - (1 - cos(a)) * 5.4, 0), out = SIMD3<Float>(sin(a), cos(a), 0)
            let chord = 2.5 * (1 - 0.62 * pow(abs(u), 3)), thick = 0.3 * (1 - 0.7 * pow(abs(u), 3))
            return [middle + SIMD3(0, 0, -0.45 * chord), middle + out * thick + SIMD3(0, 0, -0.25 * chord), middle + out * thick * 0.7 + SIMD3(0, 0, 0.15 * chord), middle + SIMD3(0, 0, 0.55 * chord)]
        }
        for k in 0..<cells {
            let a = section(k), b = section(k + 1), uv = ObjectPalette.uv(colours[k / 2 % 2]), inside = (a[0] + a[3] + b[0] + b[3]) / 4 + (a[1] - a[0]) * SIMD3(0.2, 0.2, 0)
            for n in 0..<3 { mesh.addFlatQuad(a[n], b[n], b[n + 1], a[n + 1], uv: uv, awayFrom: inside) }
            mesh.addFlatQuad(a[0], b[0], b[3], a[3], uv: uv, awayFrom: inside)
        }
        // The lines, the pilot in the seat with the legs in front.
        for x: Float in [-1, 1] {
            for k in [1, 3, 5] {
                let s = section(x < 0 ? k : cells - k)
                mesh.addBeam(from: SIMD3(x * 0.25, 0.55, 0), to: s[0] + SIMD3(0, 0, 0.4), width: 0.03, height: 0.03, paletteIndex: I.tyre)
                mesh.addBeam(from: SIMD3(x * 0.25, 0.55, 0), to: s[3] - SIMD3(0, 0, 0.6), width: 0.03, height: 0.03, paletteIndex: I.tyre)
            }
            mesh.addBeam(from: SIMD3(x * 0.12, -0.05, -0.1), to: SIMD3(x * 0.12, 0.02, -0.95), width: 0.16, height: 0.16, paletteIndex: I.post)
            mesh.addBeam(from: SIMD3(x * 0.24, 0.42, -0.02), to: SIMD3(x * 0.3, 0.75, -0.12), width: 0.1, height: 0.1, paletteIndex: colours[0])
        }
        mesh.addBeam(from: SIMD3(0, -0.12, 0.05), to: SIMD3(0, 0.52, 0.12), width: 0.46, height: 0.34, paletteIndex: colours[0])
        mesh.addEllipsoid(center: SIMD3(0, 0.7, 0.05), radii: SIMD3(0.13, 0.15, 0.14), axisX: SIMD3(1, 0, 0), axisY: SIMD3(0, 1, 0), axisZ: SIMD3(0, 0, 1), sides: 8, rings: 6, paletteIndex: I.flowerWhite)
        return mesh
    }
}
