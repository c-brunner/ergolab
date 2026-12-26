// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// One lightning strike: when it flashes, how far away it hit and what the flash looks like.
public struct LightningStrike: Equatable, Sendable {
    /// Seconds since the storm began.
    public var time: Double
    /// Distance in metres; the thunder follows after `distance / 343` seconds.
    public var distance: Double
    /// Pulses of one flash: lightning flickers. `offset` from the strike time, `duration` and `strength` (0 ... 1).
    public var pulses: [Pulse]
    /// The direction of the strike as an angle in radians away from where the rider is looking when it flashes (positive = to the right).
    public var bearing: Double = 0

    public struct Pulse: Equatable, Sendable {
        public var offset: Double
        public var duration: Double
        public var strength: Double
    }

    public static let speedOfSound = 343.0
    public var thunderDelay: Double { distance / Self.speedOfSound }
    /// A strike far away is dimmer (1 for 1 km or less, 0.35 at 6 km).
    public var brightness: Double { 1 - 0.65 * min(max((distance - 1000) / 5000, 0), 1) }
}

/// The lightning of a thunderstorm: one strike roughly every 14 seconds (jittered by up to 4 s each way, so there are at least 6 s between
/// two), each with a flickering flash and, some seconds later, thunder. Everything follows from a seed and the time, so it is repeatable
/// and tested.
public enum Thunderstorm {
    public static let firstStrike = 4.0
    public static let spacing = 14.0

    /// The strike with a given number (0 is the first).
    public static func strike(index: Int, seed: UInt64 = 5) -> LightningStrike {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(index, 17, seed))
        let time = firstStrike + Double(index) * spacing + random.range(-4, 4)
        let distance = random.range(600, 6000)
        var pulses = [LightningStrike.Pulse(offset: 0, duration: random.range(0.07, 0.11), strength: 1)]
        var offset = random.range(0.10, 0.16)
        for _ in 0..<(1 + Int(random.unit() * 2.99)) {       // one to three more flickers
            let duration = random.range(0.05, 0.12)
            pulses.append(.init(offset: offset, duration: duration, strength: random.range(0.45, 0.9)))
            offset += duration + random.range(0.06, 0.14)
        }
        return LightningStrike(time: time, distance: distance, pulses: pulses, bearing: random.range(-0.8, 0.8))
    }

    /// The brightness of the flash (0 ... 1) at a time: each pulse rises in 15 ms and then fades out.
    public static func flash(at time: Double, seed: UInt64 = 5) -> Float {
        guard time >= 0 else { return 0 }
        let around = Int((time - firstStrike) / spacing)
        var total = 0.0
        for index in max(around - 1, 0)...max(around + 1, 0) {
            let strike = self.strike(index: index, seed: seed)
            for pulse in strike.pulses {
                let dt = time - strike.time - pulse.offset
                guard dt >= 0, dt < pulse.duration * 3 else { continue }
                let level = dt < 0.015 ? dt / 0.015 : exp(-(dt - 0.015) / (pulse.duration / 2.2))
                total += level * pulse.strength * strike.brightness
            }
        }
        return Float(min(total, 1))
    }

    /// The thunder of a strike as mono samples (-1 ... 1, at most 0.9): a sharp crack when the strike was close, then a low rumble of
    /// several swells that dies away. Farther strikes are quieter, longer and duller.
    public static func thunder(distance: Double, seed: UInt64 = 5, sampleRate: Double = 44_100) -> [Float] {
        let seconds = 2.5 + min(distance, 6000) / 1500
        let count = Int(seconds * sampleRate)
        var random = DeterministicRandom(seed: DeterministicRandom.seed(Int(distance), 29, seed))
        var out = [Float](repeating: 0, count: count)
        // Low rumble: leaky-integrated noise (brown noise) shaped by a few swells.
        let swells = 3 + Int(random.unit() * 3.99)
        var swellStart: [Double] = [0], swellLength: [Double] = [seconds * 0.35]
        for _ in 1..<swells {
            swellStart.append(random.range(0.2, seconds * 0.7))
            swellLength.append(random.range(0.6, 2.2))
        }
        let closeness = Float(1 - min(distance / 6000, 1))
        let leak: Float = 0.985 - 0.012 * (1 - closeness)       // farther: duller
        var brown: Float = 0
        for i in 0..<count {
            let t = Double(i) / sampleRate
            let white = Float(random.unit() * 2 - 1)
            brown = brown * leak + white * 0.12
            var envelope = 0.0
            for (start, length) in zip(swellStart, swellLength) where t >= start {
                let local = (t - start) / length
                envelope += min(local / 0.12, 1) * exp(-local * 2.4)
            }
            let tail = exp(-t / (seconds * 0.45))
            out[i] = brown * Float(min(envelope, 1.6) * tail)
        }
        // The crack of a close strike: a short burst of bright noise.
        if distance < 2500 {
            let crackLength = Int(0.12 * sampleRate)
            var previous: Float = 0
            for i in 0..<min(crackLength, count) {
                let white = Float(random.unit() * 2 - 1)
                let bright = white - previous * 0.6
                previous = white
                let fade = Float(exp(-Double(i) / (0.03 * sampleRate)))
                out[i] += bright * fade * 0.7 * Float(1 - distance / 2500)
            }
        }
        let peak = out.map { abs($0) }.max() ?? 0
        guard peak > 0 else { return out }
        let loudness = 0.35 + 0.55 * closeness
        let gain = loudness / peak
        // Smooth start (no click).
        for i in 0..<out.count {
            let fadeIn = min(Float(i) / Float(0.004 * sampleRate), 1)
            out[i] *= gain * fadeIn
        }
        return out
    }
}


/// The shape of one lightning bolt: a jagged, upright ribbon from the cloud (y = `height`) down to the ground (y = 0) in the x-y plane,
/// with a few branches. The scene turns it towards the camera and puts it where the strike hit.
public enum LightningBolt {
    public static func build(seed: UInt64, height: Float, width: Float) -> MeshData {
        var mesh = MeshData()
        var random = DeterministicRandom(seed: seed)
        let steps = 16
        let jitter = height * 0.028
        var points: [SIMD2<Float>] = []
        var x: Float = 0
        for i in 0...steps {
            let y = height * (1 - Float(i) / Float(steps))
            if i > 0 && i < steps { x += Float(random.range(-1, 1)) * jitter }
            if i == steps { x *= 0.5 }
            points.append(SIMD2(x, y))
        }
        func ribbon(_ chain: [SIMD2<Float>], half: Float) {
            for (a, b) in zip(chain, chain.dropFirst()) {
                let base = UInt32(mesh.positions.count)
                mesh.positions += [SIMD3(a.x - half, a.y, 0), SIMD3(a.x + half, a.y, 0), SIMD3(b.x + half, b.y, 0), SIMD3(b.x - half, b.y, 0)]
                mesh.uvs += [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)]
                mesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
            }
        }
        ribbon(points, half: width / 2)
        // Two or three branches from the lower two thirds, running down and sideways and fading out before the ground.
        for _ in 0..<(2 + Int(random.unit() * 1.99)) {
            let start = points[3 + Int(random.unit() * Double(steps - 8))]
            let side: Float = random.unit() < 0.5 ? -1 : 1
            var chain = [start]
            var current = start
            for _ in 0..<4 {
                current += SIMD2(side * Float(random.range(0.2, 1)) * jitter * 1.6, -Float(random.range(0.5, 1)) * height / Float(steps) * 1.4)
                chain.append(SIMD2(current.x, max(current.y, height * 0.05)))
            }
            ribbon(chain, half: width / 4)
        }
        return mesh
    }
}

/// The steady sound of rain: filtered noise with a slow flutter, made so that the end blends into the start (it is played as a loop).
public enum RainSound {
    public static func loop(seconds: Double = 6, sampleRate: Double = 44_100, seed: UInt64 = 3) -> [Float] {
        let count = Int(seconds * sampleRate)
        let fade = Int(0.4 * sampleRate)
        var random = DeterministicRandom(seed: seed)
        var raw = [Float](repeating: 0, count: count + fade)
        var low: Float = 0, previous: Float = 0
        for i in 0..<raw.count {
            let white = Float(random.unit() * 2 - 1)
            // High-pass (white minus a slow average) keeps the hiss, drops the rumble; a little low-pass takes the harshest top off.
            low += (white - low) * 0.04
            let hiss = white - low
            previous += (hiss - previous) * 0.6
            raw[i] = previous
        }
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / sampleRate
            let flutter = Float(0.85 + 0.15 * sin(t * 2 * .pi / seconds * 3) * sin(t * 2 * .pi / seconds * 5))
            var value = raw[i]
            if i < fade {                                  // blend the extra tail over the start
                let weight = Float(i) / Float(fade)
                value = raw[i] * weight + raw[count + i] * (1 - weight)
            }
            out[i] = value * flutter * 0.22
        }
        return out
    }
}
