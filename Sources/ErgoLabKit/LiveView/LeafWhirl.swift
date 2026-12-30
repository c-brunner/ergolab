// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Dry leaves that a passing wheel throws up in autumn where broadleaf trees stand beside the way.
public struct LeafWhirl: Sendable {
    public struct Leaf: Sendable, Equatable {
        public var position: SIMD3<Float>
        var velocity: SIMD3<Float>, axis: SIMD3<Float>, spin: Float, ground: Float
        public var age: Float = 0
        public var colour: Int
        public var isAlive: Bool { age < LeafWhirl.life }
        public var orientation: simd_quatf { simd_quatf(angle: spin * age, axis: axis) }
        /// (It shrinks away at the end, when the picture has long passed it.)
        public var size: Float { 0.085 * smoothstep(LeafWhirl.life, LeafWhirl.life - 0.25, age) }
    }
    public static let capacity = 28, colours = [ObjectPalette.Index.leaf, ObjectPalette.Index.leafLight, ObjectPalette.Index.flowerYellow, ObjectPalette.Index.shutterBrown]
    static let life: Float = 1.8, slowest = 3.0, reach: Float = 16

    public private(set) var leaves: [Leaf] = []
    private var travelled = 0.0, next = 0
    private var random = DeterministicRandom(seed: 733)
    public init() {}
    public mutating func reset() { self = LeafWhirl() }

    /// 0 ... 1: how many leaves lie on the way: by the broadleaf trees close by.
    public static func amount(season: LiveSeason, precipitation: PrecipitationKind, trees: Int) -> Double { season == .autumn && precipitation == .none ? min(Double(trees) / 3, 1) : 0 }
    public static func isNear(_ tree: SIMD3<Float>, _ place: SIMD3<Float>) -> Bool { hypot(tree.x - place.x, tree.z - place.z) < reach }

    /// Moves the leaves, and throws up new ones at `wheel` (on the ground) after `meters` of way.
    public mutating func step(_ dt: Double, meters: Double, speed: Double, amount: Double, wheel: SIMD3<Float>, forward: SIMD3<Float>) {
        let dt = Float(min(max(dt, 0), 0.1))
        for i in leaves.indices where leaves[i].isAlive {
            leaves[i].age += dt
            // (Light things: the air stops them soon, and they sink slowly.)
            leaves[i].velocity *= max(1 - 1.6 * dt, 0)
            leaves[i].velocity.y -= 2.4 * dt
            leaves[i].position += leaves[i].velocity * dt
            if leaves[i].position.y < leaves[i].ground { leaves[i].position.y = leaves[i].ground; leaves[i].velocity = .zero; leaves[i].spin *= max(1 - 8 * dt, 0) }
        }
        guard amount > 0.05, speed > Self.slowest, meters < 20 else { travelled = 0; return }
        travelled += meters * amount
        guard travelled > 0.55 else { return }
        travelled = 0
        let across = SIMD3<Float>(-forward.z, 0, forward.x), side: Float = random.unit() < 0.5 ? -1 : 1, axis = simd_normalize(SIMD3(Float(random.range(-1, 1)), Float(random.range(-0.4, 0.4)), Float(random.range(-1, 1)) + 0.01))
        let leaf = Leaf(position: wheel + across * side * Float(random.range(0.03, 0.4)) + SIMD3(0, 0.03, 0),
                        velocity: forward * Float(speed * random.range(0.45, 0.8)) + across * side * Float(random.range(0.3, 1.3)) + SIMD3(0, Float(random.range(0.9, 2)), 0),
                        axis: axis, spin: Float(random.range(5, 14)), ground: wheel.y + 0.02, colour: Int(random.unit() * Double(Self.colours.count)) % Self.colours.count)
        if leaves.count < Self.capacity { leaves.append(leaf) } else { leaves[next] = leaf }
        next = (next + 1) % Self.capacity
    }
}
