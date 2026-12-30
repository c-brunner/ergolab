// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Loose snow that the wind drives over the road in thin streaks, close to the ground, in gusts. High up and in snowfall, on open land.
public struct SnowDrift: Sendable {
    public struct Streak: Sendable, Equatable {
        /// Metres along the ride, metres from the middle of the way (to the right), height above the ground, seconds since it began.
        public var along: Double, across: Double, up: Float, age: Double
        var life: Double, speed: Double, strength: Float
        public var length: Float, width: Float
        public var isAlive: Bool { age < life }
        public var opacity: Float { isAlive ? strength * smoothstep(0, 0.35, Float(age / life)) * smoothstep(1, 0.6, Float(age / life)) : 0 }
    }
    public static let capacity = 52
    /// How far ahead of the rider they are (m), and how far beside the road they begin.
    static let behind = 3.0, ahead = 55.0, side = 7.0
    /// The way that a streak drifts besides crossing the road: metres along the ride for each metre across.
    public static let slant = 0.35

    public private(set) var streaks: [Streak] = []
    private var time = 0.0, wait = 0.0
    private var random = DeterministicRandom(seed: 8_081)
    public init() {}
    public mutating func reset() { self = SnowDrift() }

    /// 0 ... 1: how much drifts at a place.
    public static func amount(altitude: Double, snowLine: Double, treeline: Double, precipitation: PrecipitationKind, isOpen: Bool) -> Float {
        guard isOpen, altitude > snowLine, precipitation != .rain else { return 0 }
        return max(smoothstep(Float(treeline - 350), Float(treeline + 50), Float(altitude)), precipitation == .snow ? 0.75 : 0)
    }
    /// The gusts: 0 ... 1.
    static func gust(_ time: Double) -> Float { smoothstep(-0.35, 0.75, Float(0.6 * sin(time * 0.42) + 0.4 * sin(time * 0.93 + 1))) }

    public mutating func step(_ dt: Double, rider: Double, amount: Float) {
        let dt = min(max(dt, 0), 0.1)
        time += dt
        for i in streaks.indices where streaks[i].isAlive {
            streaks[i].age += dt
            streaks[i].across += streaks[i].speed * dt
            streaks[i].along += streaks[i].speed * Self.slant * dt
        }
        wait -= dt
        let now = amount * Self.gust(time)
        guard now > 0.05, wait <= 0 else { return }
        wait = 0.035 / Double(max(now, 0.3))
        let speed = random.range(5, 8), streak = Streak(along: rider + random.range(-Self.behind, Self.ahead), across: random.range(-Self.side, 1), up: Float(random.range(0.05, 0.28)), age: 0, life: random.range(1.1, 1.9),
                                                       speed: speed, strength: (0.55 + 0.45 * now) * Float(random.range(0.5, 1)), length: Float(random.range(2.6, 5.5)), width: Float(random.range(0.9, 2.3)))
        if let free = streaks.firstIndex(where: { !$0.isAlive }) { streaks[free] = streak } else if streaks.count < Self.capacity { streaks.append(streak) }
    }

    public static let columns = 128, rows = 32
    /// A torn streak, soft at all edges (RGBA, the alpha holds the shape).
    public static func pixels(light: Float) -> [UInt8] {
        let white = UInt8(min(max(light, 0), 1) * 250)
        return (0..<columns * rows).flatMap { k -> [UInt8] in
            let u = (Double(k % columns) + 0.5) / Double(columns), v = (Double(k / columns) + 0.5) / Double(rows)
            let torn = smoothstep(0.32, 0.7, Float(ValueNoise.fbm(u * 5, v * 7, octaves: 4, seed: 61))), x = Float(u) * 2 - 1, y = Float(v) * 2 - 1
            return [white, white, white, UInt8(min(torn * pow(1 - x * x, 1.2) * pow(1 - y * y, 1.6), 1) * 255)]
        }
    }
}
