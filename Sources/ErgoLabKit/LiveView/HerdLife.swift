// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// How cows and sheep move: they graze, look up now and then, and walk a few steps to the next place. Everything follows from the clock and a number of
/// the animal, so nothing has to be remembered.
public enum HerdLife {
    /// How far from its place an animal goes (m), its speed (m/s), and the seconds it takes to turn.
    static let roam = 2.4, speed = 0.55, turning = 4.0

    public struct Pose: Sendable, Equatable {
        /// Where it stands, seen from its place (m east and north), and which way it looks (like `FieldLife.Animal.turn`).
        public var offset: SIMD2<Double>, turn: Float
        /// How far the head is lifted from the grass (radians), and how far the legs swing (radians, 0 = it stands).
        public var head: Float, stride: Float
    }

    private static func own(_ animal: FieldLife.Animal) -> (seed: Int, share: Double) {
        let seed = Int((animal.foot.x * 20).rounded()) &* 7919 &+ Int((animal.foot.z * 20).rounded())
        var random = DeterministicRandom(seed: DeterministicRandom.seed(seed, 4, 1201))
        return (seed, random.unit())
    }

    /// The place it has gone to in its period `n`, seen from the middle.
    private static func stop(_ seed: Int, _ n: Int) -> SIMD2<Double> {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(seed, n, 1202))
        let a = random.unit() * 2 * .pi
        return SIMD2(cos(a), sin(a)) * roam * random.unit().squareRoot()
    }

    public static func pose(_ animal: FieldLife.Animal, time: Double) -> Pose {
        let (seed, share) = own(animal), period = 26 + 16 * share, clock = time + share * 4000, n = Int((clock / period).rounded(.down)), t = clock - Double(n) * period
        let before = stop(seed, n - 2), from = stop(seed, n - 1), to = stop(seed, n), way = to - from, last = from - before
        // (`turn` counts from east towards south, as the scene does.)
        func heading(_ d: SIMD2<Double>) -> Double { simd_length(d) > 0.01 ? atan2(-d.y, d.x) : Double(animal.turn) }
        let old = heading(last), new = heading(way), walk = simd_length(way) / speed
        let turned = Double(smoothstep(0, Float(turning), Float(t))), done = min(max((t - turning) / walk, 0), 1)
        let isMoving = t < turning + walk, pace = isMoving ? smoothstep(0, 0.6, Float(t)) * smoothstep(0, 0.6, Float(turning + walk - t)) : 0
        // Up while it walks, down to graze, and up again for a look round. Those that do not graze keep it up.
        let look = t > period * 0.66 && n % 3 != 0 ? smoothstep(0, 1, Float(t - period * 0.66)) * smoothstep(5.5, 4.5, Float(t - period * 0.66)) : 0
        let rests: Float = FieldLife.grazes(isCow: animal.isCow, pick: animal.pick) ? 0 : 0.85, lifted = max(rests, max(0.6 * pace, look))
        let nod = (1 - lifted) * 0.07 * Float(sin(clock * 1.9)) + lifted * 0.04 * Float(sin(clock * 0.7))
        return Pose(offset: from + way * done, turn: Float(old + RiderMotion.angleDifference(from: old, to: new) * turned), head: lifted + nod,
                    stride: pace * 0.34 * Float(sin(clock * (animal.isCow ? 4.2 : 6.5))))
    }

    // MARK: Meshes

    /// The kinds that look different: three coats of cows, sheep with a dark or a light head.
    public static let looks = 5
    public static func look(_ animal: FieldLife.Animal) -> Int { animal.isCow ? min(Int(animal.pick * 3), 2) : animal.pick < 0.3 ? 3 : 4 }

    /// Body, head (its origin is where the neck begins) and one leg (its origin is the top of it), looking along +x.
    public static func meshes(look: Int) -> (body: MeshData, head: MeshData, leg: MeshData) {
        let isCow = look < 3, pick: Float = isCow ? (Float(look) + 0.5) / 3 : look == 3 ? 0.1 : 0.6
        func part(_ parts: FieldLife.Parts) -> MeshData {
            var mesh = MeshData()
            if isCow { FieldLife.addPartsOfCow(at: .zero, turn: 0, pick: pick, isLying: false, parts: parts, grazes: true, into: &mesh) } else {
                FieldLife.addPartsOfSheep(at: .zero, turn: 0, pick: pick, isLying: false, parts: parts, grazes: true, into: &mesh)
            }
            return mesh
        }
        var head = part(.head), leg = part(.legs)
        head.positions = head.positions.map { $0 - neck(isCow: isCow) }
        // (All legs are the same: the first quarter of the mesh is the first one.)
        let count = leg.positions.count / 4, top = leg0(isCow: isCow)
        leg.positions = leg.positions.prefix(count).map { $0 - top }
        leg.normals = Array(leg.normals.prefix(count))
        leg.uvs = Array(leg.uvs.prefix(count))
        leg.indices = Array(leg.indices.prefix(leg.indices.count / 4))
        return (part(.body), head, leg)
    }
    public static func neck(isCow: Bool) -> SIMD3<Float> { isCow ? FieldLife.cowNeck : FieldLife.sheepNeck }
    /// Where the legs begin, and whether a leg swings with the first one or against it.
    public static func legs(isCow: Bool) -> [(place: SIMD3<Float>, side: Float)] {
        zip(isCow ? FieldLife.cowLegs : FieldLife.sheepLegs, [Float(1), -1, -1, 1]).map { (SIMD3($0.x, isCow ? 0.8 : 0.4, $0.y), $1) }
    }
    private static func leg0(isCow: Bool) -> SIMD3<Float> { legs(isCow: isCow)[0].place }
}
