// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Grey herons that stand in the shallow water of lakes and fly off over the lake when the rider comes near. Made up, always the same for a lake.
public enum Herons {
    public struct Heron: Sendable, Equatable {
        /// The cell of the world: the same lake comes with more than one window of the map.
        public var cell: SIMD2<Int>
        /// Where it stands (the ground under the water or its surface), the direction over the lake, and a number of its own (0 ..< 1).
        public var foot: SIMD3<Float>, inward: SIMD3<Float>, own: Float
    }
    static let cell = 90.0, away = 9.0...110.0, houseMargin = 12.0
    /// From this distance it flies off (m); seconds until it is gone; how fast it flies (m/s) and how high it gets (m).
    public static let shy: Float = 26, flight = 11.0
    static let speed: Float = 8.5, height: Float = 13

    /// By day and at dusk; not in winter (the lakes are frozen in the live view then) and not in a storm or snowfall.
    public static func stand(sunElevation: Double, season: LiveSeason, precipitation: PrecipitationKind) -> Bool { sunElevation > -4 && season != .winter && precipitation != .snow }

    /// One at most in a cell. `birds`: groups on the water, from which it keeps away. As with these: nothing in a cell as long as the map or the ground is not known there.
    public static func herons(banks: [ReedBelt.Bank], birds: [WaterBirds.Group], houses: [[SIMD2<Double>]] = [], isKnown: (_ place: SIMD2<Double>) -> Bool = { _ in true },
                              heightAt: (_ east: Double, _ north: Double) -> Double?, wayDistance: (_ east: Double, _ north: Double) -> Double) -> [Heron] {
        var done = Set<SIMD2<Int>>(), found: [Heron] = []
        for bank in banks {
            let key = SIMD2(Int((bank.place.x / cell).rounded(.down)), Int((bank.place.y / cell).rounded(.down)))
            guard !done.contains(key) else { continue }
            var random = DeterministicRandom(seed: DeterministicRandom.seed(key.x, key.y, 3_511))
            guard random.unit() < 0.6 else { done.insert(key); continue }
            let p = bank.place + bank.inward * 1.3
            guard isKnown(p), let ground = heightAt(p.x, p.y) else { done.insert(key); continue }
            // (The next place of the shore may do better.)
            guard away.contains(wayDistance(p.x, p.y)), ReedBelt.thickness(at: bank.place) < 0.05, ground < bank.level + 0.1, !houses.contains(where: { WaterBirds.isNear($0, p, houseMargin) }),
                  !birds.contains(where: { $0.birds.contains { hypot(Double($0.centre.x) - p.x, Double(-$0.centre.z) - p.y) < 9 } }) else { continue }
            done.insert(key)
            // (The heights under a lake are often metres too low; the shore is shallow.)
            let foot = max(ground, bank.level - 0.14)
            found.append(Heron(cell: key, foot: SIMD3(Float(p.x), Float(foot), Float(-p.y)), inward: SIMD3(Float(bank.inward.x), 0, Float(-bank.inward.y)), own: Float(random.unit())))
        }
        return found
    }

    /// Herons are known up to this distance (m); from `fades` on they cannot be seen. One that turns up nearer than `tooNear` is not shown: it would come out of nothing.
    public static let range: Float = 340, fades: Float = 300, tooNear: Float = 40

    /// What becomes of a heron that is there when its lake has been built again, which happens often during a ride. `next`: the heron of its cell now.
    /// One that flies or has flown off (`hasLeft`) stays so until the rider is far away; one that stands stays where it is, on the ground as it is known now.
    public static func after(_ heron: Heron, next: Heron?, hasLeft: Bool, away: Float) -> Heron? {
        if away >= range { return nil }
        if hasLeft { return heron }
        if away >= fades { return next }
        guard let next, hypot(next.foot.x - heron.foot.x, next.foot.z - heron.foot.z) < 1 else { return heron }
        return next
    }

    public struct Pose: Sendable, Equatable {
        public var position: SIMD3<Float>, orientation: simd_quatf
        /// How the wings stand (radians, up); `nil`: it stands, with folded wings.
        public var wings: Float?
        public var clear: Float
    }

    /// `flying`: seconds since it flew off.
    public static func pose(_ heron: Heron, time: Double, flying: Double?, away: Float) -> Pose {
        let out = simd_normalize(heron.inward), side = SIMD3(-out.z, 0, out.x) * (heron.own < 0.5 ? -1 : 1), near = smoothstep(fades, 220, away)
        guard let flying else {
            // It stands still and turns a little now and then; it looks along the shore.
            let look = side + out * 0.5, slow = Float(time.truncatingRemainder(dividingBy: 10_000)), turn = 0.35 * tanh(4 * sin(slow * 0.11 + heron.own * 30))
            return Pose(position: heron.foot, orientation: simd_quatf(angle: atan2(-look.x, -look.z) + turn, axis: [0, 1, 0]), wings: nil, clear: near)
        }
        // Up and out over the lake, then along it.
        let t = Float(min(max(flying, 0), flight)), way = speed * (t - 1.2 * (1 - exp(-t / 1.2))), bend = min(t / 7, 1) * 0.9, up = height * smoothstep(-0.8, 7, t) - height * smoothstep(-0.8, 7, 0)
        let ahead = simd_normalize(out * cos(bend) + side * (0.35 + sin(bend))), first = simd_normalize(out + side * 0.35), path = first * way * (1 - bend * 0.35) + ahead * way * bend * 0.35
        // (It looks where it goes.)
        let q = simd_quatf(angle: atan2(-ahead.x, -ahead.z), axis: [0, 1, 0]) * simd_quatf(angle: 0.3 * smoothstep(5, 0, t), axis: [1, 0, 0])
        return Pose(position: heron.foot + SIMD3(0, 0.55 + up, 0) + path, orientation: q, wings: 0.12 + (0.5 + 0.25 * smoothstep(3, 0, t)) * sin(t * 2 * .pi * (1.7 + 0.7 * smoothstep(3, 0, t))), clear: near * smoothstep(Float(flight), Float(flight) - 3, t))
    }

    // MARK: Meshes (they look along -z)

    private typealias I = ObjectPalette.Index
    /// Where the wings are fastened in flight (from the middle of the body).
    public static let shoulder = SIMD3<Float>(0.07, 0.05, -0.1)

    private static func blob(_ mesh: inout MeshData, _ c: SIMD3<Float>, _ r: SIMD3<Float>, _ along: SIMD3<Float>, _ colour: Int) {
        let axis = simd_normalize(along), right = SIMD3<Float>(1, 0, 0)
        mesh.addEllipsoid(center: c, radii: r, axisX: right, axisY: axis, axisZ: simd_normalize(simd_cross(right, axis)), sides: 9, rings: 7, paletteIndex: colour)
    }
    private static func line(_ mesh: inout MeshData, _ points: [SIMD3<Float>], _ radii: [Float], _ colour: Int) {
        for (n, (a, b)) in zip(points, points.dropFirst()).enumerated() { mesh.addCapsule(from: a, to: b, radius: radii[min(n, radii.count - 1)], sides: 7, paletteIndex: colour) }
    }
    private static func head(_ mesh: inout MeshData, at c: SIMD3<Float>) {
        blob(&mesh, c, SIMD3(0.032, 0.06, 0.034), SIMD3(0, 0, -1), I.frameWhite)
        blob(&mesh, c + SIMD3(0, 0.018, 0.02), SIMD3(0.026, 0.07, 0.02), SIMD3(0, 0.1, 1), I.tyre)
        mesh.addCapsule(from: c + SIMD3(0, 0.015, 0.06), to: c + SIMD3(0, -0.02, 0.19), radius: 0.007, sides: 5, paletteIndex: I.tyre)
        mesh.addCapsule(from: c + SIMD3(0, -0.005, -0.05), to: c + SIMD3(0, -0.02, -0.19), radius: 0.012, sides: 6, paletteIndex: I.flowerYellow)
    }

    /// Standing, about 95 cm high, its feet at y = 0.
    public static func standing() -> MeshData {
        var mesh = MeshData()
        blob(&mesh, SIMD3(0, 0.55, 0.05), SIMD3(0.1, 0.24, 0.1), SIMD3(0, 0.42, -1), I.metal)
        for x: Float in [-1, 1] {
            blob(&mesh, SIMD3(x * 0.075, 0.55, 0.11), SIMD3(0.04, 0.23, 0.085), SIMD3(-x * 0.1, 0.42, -1), I.roofGrey)
            blob(&mesh, SIMD3(x * 0.05, 0.45, 0.27), SIMD3(0.03, 0.12, 0.04), SIMD3(0, -0.5, 1), I.post)
            line(&mesh, [SIMD3(x * 0.04, 0.45, 0.06), SIMD3(x * 0.045, 0.25, 0.09), SIMD3(x * 0.045, 0, 0.05)], [0.017, 0.011], I.balconyWood)
            mesh.addCapsule(from: SIMD3(x * 0.045, 0.01, 0.06), to: SIMD3(x * 0.05, 0.01, -0.04), radius: 0.01, sides: 5, paletteIndex: I.balconyWood)
        }
        line(&mesh, [SIMD3(0, 0.63, -0.13), SIMD3(0, 0.72, -0.21), SIMD3(0, 0.81, -0.17), SIMD3(0, 0.89, -0.14), SIMD3(0, 0.95, -0.17)], [0.045, 0.037, 0.031, 0.027], I.frameWhite)
        head(&mesh, at: SIMD3(0, 0.96, -0.2))
        return mesh
    }

    /// In flight around the middle of the body: the neck drawn in, the legs stretched out behind.
    public static func flying() -> MeshData {
        var mesh = MeshData()
        blob(&mesh, .zero, SIMD3(0.095, 0.27, 0.09), SIMD3(0, 0, -1), I.metal)
        blob(&mesh, SIMD3(0, 0.01, 0.32), SIMD3(0.06, 0.12, 0.02), SIMD3(0, 0, 1), I.roofGrey)
        line(&mesh, [SIMD3(0, 0.03, -0.22), SIMD3(0, -0.06, -0.33), SIMD3(0, 0.03, -0.3), SIMD3(0, 0.07, -0.36)], [0.048, 0.04, 0.034], I.frameWhite)
        head(&mesh, at: SIMD3(0, 0.075, -0.41))
        for x: Float in [-1, 1] { line(&mesh, [SIMD3(x * 0.03, -0.03, 0.22), SIMD3(x * 0.03, -0.02, 0.62)], [0.013], I.balconyWood) }
        return mesh
    }

    /// The right wing (`side` 1) or the left one (-1), stretched out from the shoulder at the origin; grey, the long feathers dark. Seen from both sides.
    public static func wing(side x: Float) -> MeshData {
        var mesh = MeshData()
        let grey = ObjectPalette.uv(I.metal), dark = ObjectPalette.uv(I.post), below = SIMD3<Float>(0, -5, 0)
        let front: [SIMD3<Float>] = [SIMD3(0, 0, -0.06), SIMD3(0.38 * x, 0.05, -0.13), SIMD3(0.72 * x, 0.03, -0.05), SIMD3(0.92 * x, 0, 0.1)]
        let middle: [SIMD3<Float>] = [SIMD3(0, 0, 0.1), SIMD3(0.38 * x, 0.045, 0.06), SIMD3(0.7 * x, 0.025, 0.09), SIMD3(0.88 * x, 0, 0.15)]
        let back: [SIMD3<Float>] = [SIMD3(0, 0, 0.27), SIMD3(0.36 * x, 0.03, 0.27), SIMD3(0.62 * x, 0.015, 0.25), SIMD3(0.8 * x, 0, 0.23)]
        for k in 0..<3 {
            mesh.addFlatQuad(front[k], front[k + 1], middle[k + 1], middle[k], uv: k == 2 ? dark : grey, awayFrom: below)
            mesh.addFlatQuad(middle[k], middle[k + 1], back[k + 1], back[k], uv: dark, awayFrom: below)
        }
        return mesh
    }
}
