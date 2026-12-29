// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Paper confetti that is shot from the two posts of the finish banner when the rider arrives. Where each piece is follows from the time alone, so
/// nothing has to be simulated: thrown up and inwards, slowed by the air, then fluttering down until it lies on the road.
public struct FinishConfetti: Sendable {
    public struct Piece: Sendable, Equatable {
        var start: SIMD3<Float>, velocity: SIMD3<Float>
        var fall: Float, sway: Float, phase: Float, spin: Float, delay: Float
        var axis: SIMD3<Float>
        /// Which of `colours` it has, and its size in metres (width, height).
        public var colour: Int
        public var size: SIMD2<Float>
    }

    public struct Pose: Sendable, Equatable {
        public var position: SIMD3<Float>
        public var orientation: simd_quatf
    }

    public static let count = 96
    /// Metres before the finish at which it is fired: the banner and what falls past it are in the picture then.
    public static let trigger = 26.0
    /// Seconds after which it is taken away.
    public static let duration = 14.0
    static let drag: Float = 1.7
    public static let colours: [SIMD3<Float>] = [SIMD3(0.90, 0.16, 0.18), SIMD3(0.98, 0.78, 0.12), SIMD3(0.14, 0.55, 0.90), SIMD3(0.20, 0.70, 0.35), SIMD3(0.95, 0.95, 0.95)]

    public let pieces: [Piece]
    let ground: Float

    /// `centre`: the middle of the road at the finish; `along`: the direction of travel (x, z); `halfRoad`: half the width of the road.
    public init(centre: SIMD3<Float>, along: SIMD2<Float>, halfRoad: Float, seed: UInt64 = 11) {
        let length = simd_length(along), a = length > 1e-4 ? along / length : SIMD2<Float>(0, -1)
        let forward = SIMD3<Float>(a.x, 0, a.y), right = SIMD3<Float>(-a.y, 0, a.x)
        let post = FinishGate.postOffset(halfRoad: halfRoad)
        var random = DeterministicRandom(seed: seed)
        func pick(_ low: Double, _ high: Double) -> Float { Float(random.range(low, high)) }
        ground = centre.y + 0.07
        pieces = (0..<Self.count).map { i in
            let side: Float = i.isMultiple(of: 2) ? 1 : -1
            let start = centre + right * side * post + SIMD3(0, FinishGate.clearance * 0.8, 0)
            // Inwards over the road and a little towards the rider.
            let velocity = right * -side * pick(2, 13) + SIMD3(0, pick(4, 11), 0) + forward * pick(-6, 3)
            let axis = simd_normalize(SIMD3(pick(-1, 1), pick(-0.4, 0.4), pick(-1, 1)) + SIMD3(0.01, 0, 0))
            return Piece(start: start, velocity: velocity, fall: pick(0.9, 1.6), sway: pick(0.1, 0.35), phase: pick(0, 6.28), spin: pick(3, 9), delay: pick(0, 0.5),
                         axis: axis, colour: i % Self.colours.count, size: SIMD2(pick(0.07, 0.11), pick(0.10, 0.16)))
        }
    }

    /// Where a piece is `time` seconds after the shot; `nil` before it has left.
    public func pose(_ index: Int, at time: Double) -> Pose? {
        let p = pieces[index], t = Float(time) - p.delay
        guard t > 0, time < Self.duration else { return nil }
        func place(_ t: Float) -> SIMD3<Float> {
            let thrown = (1 - exp(-Self.drag * t)) / Self.drag
            var q = p.start + p.velocity * thrown
            q.y -= p.fall * (t - thrown)
            let swing = p.sway * min(t, 1)
            return q + SIMD3(sin(t * 2.3 + p.phase) - sin(p.phase), 0, cos(t * 1.9 + p.phase) - cos(p.phase)) * swing
        }
        var q = place(t)
        guard q.y <= ground else { return Pose(position: q, orientation: simd_quatf(angle: p.phase + p.spin * t, axis: p.axis)) }
        // It lies where it came down (found by halving: the height only falls by then).
        var low = max(log(1 + max(p.velocity.y, 0) / p.fall) / Self.drag, 0), high = t
        for _ in 0..<16 { let middle = (low + high) / 2; if place(middle).y > ground { low = middle } else { high = middle } }
        q = place(high)
        q.y = ground + Float(index % 8) * 0.002
        return Pose(position: q, orientation: simd_quatf(angle: p.phase, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0)))
    }
}
