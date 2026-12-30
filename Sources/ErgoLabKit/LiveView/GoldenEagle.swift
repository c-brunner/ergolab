// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A single golden eagle that circles slowly over high ground. Made up, always at the same places of a course.
public enum GoldenEagle {
    public static let length = 1600.0, ahead = 1500.0, behind = 350.0
    static let share = 0.85, belowTrees = 150.0
    /// Seen up to this distance (m), full from `full` on.
    public static let range: Float = 1300, full: Float = 950
    static let speed: Float = 11.5, size: Float = 1.5

    public struct Eagle: Sendable, Equatable {
        /// The middle of its circle, the radius (m), the direction (1 or -1, seen from above against the clock) and a number of its own (0 ..< 1).
        public var centre: SIMD3<Float>, radius: Float, side: Float, own: Float
    }

    /// By day in all seasons; not in rain, snow and fog.
    public static func flies(sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Bool { sunElevation > 3 && precipitation == .none && !sky.hasObjectHaze }

    public static func pieces(at distance: Double, total: Double) -> [Int] {
        guard total > 0 else { return [] }
        let last = Int(min(distance + ahead, total - 1) / length)
        return Array(min(max(Int((distance - behind) / length), 0), last)...last)
    }

    /// None or one; `nil`: the heights are not there yet. `others`: the birds that circle over the valley.
    public static func eagle(piece: Int, route: LocalRoute, treeline: Double, others: [BirdFlight.Bird] = [], heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Eagle]? {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 43, 6_201))
        guard random.unit() < share else { return [] }
        let s = min((Double(piece) + random.range(0.15, 0.95)) * length, route.totalMeters), t = route.tangent(at: s), side = random.unit() < 0.5 ? -1.0 : 1.0
        let p = route.point(at: s), middle = p + SIMD2(t.y, -t.x) * side * random.range(70, 130), radius = random.range(42, 62), lift = random.range(38, 58), turn: Float = random.unit() < 0.5 ? -1 : 1, own = Float(random.unit())
        guard let road = heightAt(p.x, p.y), let ground = heightAt(middle.x, middle.y) else { return nil }
        guard max(road, ground) > treeline - belowTrees else { return [] }
        // Over the highest ground under and around its whole circle.
        var top = max(road, ground)
        for k in 0..<16 {
            for r in [0.5, 1.0, 1.35] {
                let a = Double(k) * .pi / 8
                guard let h = heightAt(middle.x + cos(a) * radius * r, middle.y + sin(a) * radius * r) else { return nil }
                top = max(top, h)
            }
        }
        var height = Float(top + lift)
        // (Not among the other birds.)
        for bird in others.sorted(by: { $0.centre.y < $1.centre.y }) where hypot(bird.centre.x - Float(middle.x), bird.centre.z + Float(middle.y)) < bird.radius + Float(radius) + 25 && abs(bird.centre.y - height) < 24 { height = bird.centre.y + 24 }
        return [Eagle(centre: SIMD3(Float(middle.x), height, Float(-middle.y)), radius: Float(radius), side: turn, own: own)]
    }

    public struct Pose: Sendable, Equatable { public var position: SIMD3<Float>, orientation: simd_quatf, frame: Int }
    /// The meshes: it glides, or a moment of a beat.
    public static let beats = 14, frames = beats + 1
    /// Two beats now and then: every so many seconds, and how long one takes.
    static let pause = 47.0, beat = 0.75

    /// Its circle drifts and breathes slowly, so that no two rounds are the same.
    static func place(_ eagle: Eagle, _ t: Double) -> SIMD3<Float> {
        let turn = Double(speed / eagle.radius * eagle.side), own = Double(eagle.own), a = Float((t * turn + own * 6).truncatingRemainder(dividingBy: 2 * .pi)), r = eagle.radius * (1 + 0.13 * Float(sin(t * 0.047 + own * 9)))
        let drift = SIMD3(8 * Float(sin(t * 0.031 + own * 12)), 5 * Float(sin(t * 0.058 + own * 7)), 8 * Float(cos(t * 0.027 + own * 5)))
        return eagle.centre + drift + SIMD3(cos(a), 0, -sin(a)) * r
    }

    public static func pose(_ eagle: Eagle, time: Double) -> Pose {
        let here = place(eagle, time), d = place(eagle, time + 0.1) - place(eagle, time - 0.1), t = time + Double(eagle.own) * 200, u = t - (t / pause).rounded(.down) * pause
        // It leans into the curve and corrects a little with its wings.
        let lean = eagle.side * 0.24 + 0.05 * Float(sin(t * 0.83)) + 0.03 * Float(sin(t * 1.9))
        return Pose(position: here, orientation: WildTrack.orientation(simd_normalize(d), roll: lean), frame: u < 2 * beat ? 1 + Int((u / beat).truncatingRemainder(dividingBy: 1) * Double(beats)) % beats : 0)
    }
    public static func clear(away: Float) -> Float { smoothstep(range, full, away) }

    // MARK: Mesh (it flies along -z, the middle of its body at the origin)

    static let wing = WildShape.Wing(front: [SIMD2(0, -0.16), SIMD2(0.2, -0.21), SIMD2(0.45, -0.25), SIMD2(0.62, -0.23), SIMD2(0.8, -0.16)],

                                     back: [SIMD2(0, 0.14), SIMD2(0.2, 0.2), SIMD2(0.42, 0.22), SIMD2(0.6, 0.17), SIMD2(0.76, 0.12)],
                                     joint: 0.45, root: SIMD3(0.07, 0.035, -0.02), inner: ObjectPalette.Index.shutterBrown, outer: ObjectPalette.Index.trunk, below: ObjectPalette.Index.trunk)

    /// 2.2 m from tip to tip, drawn half as large again so that it can be told from the other birds.
    public static func mesh(frame: Int) -> MeshData {
        typealias I = ObjectPalette.Index
        var mesh = MeshData()
        let stand = WildShape.stand(frame == 0 ? nil : Float(frame - 1) / Float(beats), high: 0.42, rest: 0.09)
        func at(_ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(0, y, z) }
        WildShape.body(&mesh, [(at(0, 0.33), 0, 0), (at(0, 0.27), 0.05, 0.035), (at(0, 0.1), 0.095, 0.08), (at(0, -0.1), 0.115, 0.1), (at(0.01, -0.24), 0.085, 0.08), (at(0.02, -0.31), 0.06, 0.06)], sides: 9, I.trunk)
        // The golden neck, the head, the hooked bill.
        WildShape.body(&mesh, [(at(0.012, -0.24), 0.083, 0.081), (at(0.025, -0.33), 0.058, 0.058), (at(0.025, -0.4), 0.05, 0.05), (at(0.015, -0.445), 0.03, 0.034), (at(0.01, -0.46), 0, 0)], sides: 8, I.balconyWood)
        WildShape.body(&mesh, [(at(0.01, -0.445), 0.022, 0.026), (at(0.004, -0.49), 0.014, 0.02), (at(-0.022, -0.515), 0, 0)], sides: 6, I.flowerYellow)
        WildShape.body(&mesh, [(at(0.006, -0.478), 0.016, 0.022), (at(-0.004, -0.507), 0.01, 0.017), (at(-0.034, -0.518), 0, 0)], sides: 6, I.tyre)
        // The tail: long and wide, lighter at its root, dark at its end.
        let fan: [Float] = [-0.17, -0.09, 0, 0.09, 0.17]
        for (a, b) in zip(fan, fan.dropFirst()) {
            func p(_ x: Float, _ share: Float) -> SIMD3<Float> { SIMD3(x * (0.3 + 0.7 * share), 0.005, 0.22 + (0.42 - abs(x) * 0.35) * share) }
            WildShape.sheet(&mesh, p(a, 0), p(b, 0), p(b, 0.62), p(a, 0.62), I.plinth)
            WildShape.sheet(&mesh, p(a, 0.62), p(b, 0.62), p(b, 1), p(a, 1), I.trunk)
        }
        WildShape.wings(&mesh, wing, stand)
        for side: Float in [-1, 1] {
            func p(_ q: SIMD2<Float>, up: Float = 0) -> SIMD3<Float> { WildShape.onWing(q, wing, side: side, stand) + SIMD3(0, up, 0) }
            // Six spread fingers, bent up at their ends.
            for (n, tip) in [SIMD2<Float>(1.0, -0.2), SIMD2(1.055, -0.13), SIMD2(1.07, -0.055), SIMD2(1.05, 0.02), SIMD2(1.0, 0.09), SIMD2(0.92, 0.15)].enumerated() {
                let root = SIMD2<Float>(0.74 - 0.004 * Float(n), -0.155 + 0.052 * Float(n)), half = root + (tip - root) * 0.6, wide = SIMD2<Float>(0, 0.026)
                WildShape.sheet(&mesh, p(root - wide), p(half - wide * 0.85, up: 0.01), p(half + wide * 0.85, up: 0.01), p(root + wide), I.trunk)
                WildShape.sheet(&mesh, p(half - wide * 0.85, up: 0.01), p(tip - wide * 0.3, up: 0.05), p(tip + wide * 0.3, up: 0.05), p(half + wide * 0.85, up: 0.01), I.tyre)
            }
            // A light band over the arm.
            for (a, b) in [(SIMD2<Float>(0.06, 0), SIMD2<Float>(0.24, -0.02)), (SIMD2(0.24, -0.02), SIMD2(0.43, -0.04))] { mesh.addFlatQuad(p(a - SIMD2(0, 0.045), up: 0.006), p(b - SIMD2(0, 0.045), up: 0.006), p(b + SIMD2(0, 0.045), up: 0.006), p(a + SIMD2(0, 0.045), up: 0.006), uv: ObjectPalette.uv(I.balconyWood), awayFrom: SIMD3(0, -9, 0)) }
        }
        mesh.positions = mesh.positions.map { $0 * size }
        return mesh
    }
}
