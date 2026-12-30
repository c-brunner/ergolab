// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Large birds that circle over the valley beside the way. The flights are made up, always the same for a course.
public enum BirdFlight {
    /// The way is cut into pieces of this length (m); two of three have a flight.
    public static let spacing = 700.0
    /// How far ahead of and behind the rider flights are shown (m).
    public static let ahead = 1500.0, behind = 300.0

    public struct Bird: Sendable, Equatable {
        /// The middle of the circle, its radius (m), the angle at the start, how fast it goes round (radians a second, the sign is the direction), a
        /// number of its own (0 ... 1) and its size (1 = 1.5 m from tip to tip).
        public var centre: SIMD3<Float>
        public var radius: Float, start: Float, turn: Float, own: Float, size: Float
    }

    /// Whether they fly: not by night, in fog, in rain or in a storm.
    public static func flies(sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Bool {
        sunElevation > 0 && !sky.hasObjectHaze && precipitation == .none
    }

    /// The pieces around a place of the way.
    public static func pieces(at distance: Double, total: Double) -> [Int] {
        let first = max(Int(((distance - behind) / spacing).rounded(.down)), 0), last = Int((min(distance + ahead, total) / spacing).rounded(.down))
        return first <= last ? Array(first...last) : []
    }

    /// The birds of a piece: none, one alone, or a group of up to seven that circle around nearly the same place. `nil` when the ground is not known yet.
    public static func birds(piece: Int, route: LocalRoute, seed: UInt64 = 5, heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Bird]? {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 3, seed &+ 811))
        guard random.unit() < 0.67 else { return [] }
        let s = min((Double(piece) + random.unit()) * spacing, route.totalMeters), p = route.point(at: s), t = route.tangent(at: s)
        let middle = p + SIMD2(t.y, -t.x) * (random.range(50, 190) * (random.unit() < 0.5 ? -1 : 1))
        guard let ground = heightAt(middle.x, middle.y), let road = heightAt(p.x, p.y) else { return nil }
        // (Over the higher of the two, so that they do not fly into the slope beside the way.)
        let base = max(ground, road) + random.range(28, 70), side: Float = random.unit() < 0.5 ? -1 : 1, count = random.unit() < 0.35 ? 1 : 2 + Int(random.unit() * 6)
        return (0..<count).map { _ in
            let radius = Float(random.range(14, 34)), speed = Float(random.range(7, 10))
            return Bird(centre: SIMD3(Float(middle.x + random.range(-9, 9)), Float(base + random.range(-9, 9)), Float(-middle.y + random.range(-9, 9))), radius: radius,
                        start: Float(random.unit()) * 2 * .pi, turn: side * speed / radius, own: Float(random.unit()), size: Float(random.range(1.2, 1.7)))
        }
    }

    /// Where a bird is, how it is turned and how its wings stand (a factor for the height of the mesh: 1 = held up a little as in gliding).
    public static func pose(_ bird: Bird, time: Double) -> (position: SIMD3<Float>, orientation: simd_quatf, wings: Float) {
        let t = Float(time.truncatingRemainder(dividingBy: 36_000)), a = bird.start + bird.turn * t, side: Float = bird.turn < 0 ? -1 : 1
        let position = bird.centre + SIMD3(cos(a), 0, sin(a)) * bird.radius + SIMD3(0, 2.5 * sin(t * 0.21 + bird.own * 20), 0)
        // The mesh flies along -z; on the circle it goes to (-sin a, cos a) times the direction, and leans inwards.
        let ahead = SIMD3(-sin(a), 0, cos(a)) * side, yaw = atan2(-ahead.x, -ahead.z)
        let orientation = simd_quatf(angle: yaw, axis: [0, 1, 0]) * simd_quatf(angle: side * -0.32, axis: [0, 0, 1])
        // It glides, and beats its wings a few times now and then.
        let beat = (t / 7 + bird.own * 5).truncatingRemainder(dividingBy: 1)
        return (position, orientation, beat < 0.24 ? 1 - 2.4 * sin(beat / 0.24 * 4 * 2 * .pi).magnitude * (1 - beat / 0.3) : 1)
    }

    /// A bird of 1.5 m from tip to tip that flies along -z: two wings with a bend, a body and a tail.
    public static func mesh() -> MeshData {
        var mesh = MeshData()
        let dark = ObjectPalette.uv(ObjectPalette.Index.tyre), brown = ObjectPalette.uv(ObjectPalette.Index.plinth), below = SIMD3<Float>(0, -5, 0)
        for x in [Float(-1), 1] {
            let shoulder = SIMD3<Float>(0.05 * x, 0, -0.14), back = SIMD3<Float>(0.05 * x, 0, 0.12), bend = SIMD3<Float>(0.36 * x, 0.09, -0.2), bendBack = SIMD3<Float>(0.36 * x, 0.08, 0.1)
            let tip = SIMD3<Float>(0.76 * x, 0.12, 0), tipBack = SIMD3<Float>(0.7 * x, 0.12, 0.12)
            mesh.addFlatQuad(shoulder, bend, bendBack, back, uv: brown, awayFrom: below)
            mesh.addFlatQuad(bend, tip, tipBack, bendBack, uv: dark, awayFrom: below)
        }
        let nose = SIMD3<Float>(0, 0.01, -0.32), rump = SIMD3<Float>(0, 0, 0.2)
        for (a, b) in [(SIMD3<Float>(0.07, 0, -0.06), SIMD3<Float>(0, 0.06, -0.04)), (SIMD3(0, 0.06, -0.04), SIMD3(-0.07, 0, -0.06)), (SIMD3(-0.07, 0, -0.06), SIMD3(0, -0.06, -0.04)), (SIMD3(0, -0.06, -0.04), SIMD3(0.07, 0, -0.06))] {
            mesh.addFlatTriangle(nose, a, b, uv: dark, awayFrom: .zero)
            mesh.addFlatTriangle(rump, a, b, uv: dark, awayFrom: .zero)
        }
        mesh.addFlatTriangle(SIMD3(0, 0, 0.12), SIMD3(0.12, 0, 0.36), SIMD3(-0.12, 0, 0.36), uv: brown, awayFrom: below)
        return mesh
    }
}
