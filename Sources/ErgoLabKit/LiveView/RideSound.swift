// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// The synthesised sounds of the ride: tyres on every kind of ground, footsteps and the wind. Nothing is recorded; all of it is filtered noise and
/// short knocks, the same for the same seed. Mono samples, -1 ... 1.
public enum RideSound {
    /// A band-pass filter (second order) for noise.
    struct Band {
        private var b0: Float, a1: Float, a2: Float
        private var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0
        init(_ frequency: Double, q: Double, sampleRate: Double) {
            let w = 2 * Double.pi * min(frequency, sampleRate * 0.45) / sampleRate
            let alpha = sin(w) / (2 * q)
            b0 = Float(alpha / (1 + alpha))
            a1 = Float(-2 * cos(w) / (1 + alpha))
            a2 = Float((1 - alpha) / (1 + alpha))
        }
        mutating func filter(_ x: Float) -> Float {
            let y = b0 * (x - x2) - a1 * y1 - a2 * y2
            (x2, x1, y2, y1) = (x1, x, y1, y)
            return y
        }
    }

    /// What a ground sounds like: bands of noise, and grains (little stones, twigs, planks) that knock at a pitch and die away.
    private struct Recipe {
        var bands: [(frequency: Double, q: Double, level: Float)]
        var grainsPerSecond: Double
        var pitch: ClosedRange<Double>
        /// Seconds in which a grain dies away.
        var decay: ClosedRange<Double>
        var grainLevel: Float
        /// How much the noise swells and sinks.
        var flutter: Float
    }

    private static func recipe(_ ground: GroundContact) -> Recipe {
        switch ground {
        case .asphalt:
            Recipe(bands: [(180, 0.6, 1), (520, 0.6, 0.55), (1400, 0.7, 0.12)], grainsPerSecond: 4, pitch: 900...2200, decay: 0.001...0.003,
                   grainLevel: 0.05, flutter: 0.1)
        case .wetAsphalt:
            Recipe(bands: [(220, 0.6, 0.6), (1900, 0.6, 0.7), (4200, 0.6, 0.8)], grainsPerSecond: 40, pitch: 2500...6000, decay: 0.001...0.004,
                   grainLevel: 0.12, flutter: 0.18)
        case .gravel:
            Recipe(bands: [(260, 0.6, 0.5), (1500, 0.6, 0.5), (3200, 0.7, 0.45)], grainsPerSecond: 170, pitch: 900...5200, decay: 0.002...0.008,
                   grainLevel: 0.55, flutter: 0.3)
        case .earth:
            Recipe(bands: [(130, 0.6, 1), (380, 0.7, 0.5)], grainsPerSecond: 22, pitch: 300...1600, decay: 0.002...0.007, grainLevel: 0.22, flutter: 0.25)
        case .rock:
            Recipe(bands: [(170, 0.6, 0.8), (900, 0.7, 0.4)], grainsPerSecond: 55, pitch: 350...2600, decay: 0.003...0.012, grainLevel: 0.6, flutter: 0.35)
        case .wood:
            Recipe(bands: [(150, 0.8, 0.7), (420, 0.8, 0.3)], grainsPerSecond: 0, pitch: 170...330, decay: 0.018...0.035, grainLevel: 0.9, flutter: 0.1)
        case .sand:
            Recipe(bands: [(300, 0.6, 0.4), (1700, 0.6, 0.6), (3600, 0.7, 0.35)], grainsPerSecond: 30, pitch: 1800...5000, decay: 0.001...0.003,
                   grainLevel: 0.08, flutter: 0.4)
        case .mud:
            Recipe(bands: [(150, 0.6, 1), (480, 0.8, 0.5), (1300, 0.8, 0.22)], grainsPerSecond: 45, pitch: 250...900, decay: 0.004...0.014, grainLevel: 0.4,
                   flutter: 0.45)
        case .snow:
            Recipe(bands: [(420, 0.6, 0.5), (1100, 0.6, 0.6), (2300, 0.8, 0.3)], grainsPerSecond: 90, pitch: 500...2000, decay: 0.002...0.006,
                   grainLevel: 0.25, flutter: 0.55)
        }
    }

    /// Adds a knock: a decaying tone with some noise in it. `wraps`: what runs over the end goes on at the start (for loops).
    private static func addGrain(to out: inout [Float], at start: Int, pitch: Double, decay: Double, level: Float, wraps: Bool, sampleRate: Double,
                                 random: inout DeterministicRandom) {
        let length = Int(decay * 6 * sampleRate)
        let step = 2 * Double.pi * pitch / sampleRate
        let rough = Float(random.range(0.2, 0.7))
        for i in 0..<length {
            var index = start + i
            if index >= out.count {
                guard wraps else { return }
                index %= out.count
            }
            let fade = exp(-Double(i) / (decay * sampleRate)) * min(Double(i) / 12, 1)
            let tone = Float(sin(Double(i) * step)) * (1 - rough) + Float(random.unit() * 2 - 1) * rough
            out[index] += tone * Float(fade) * level
        }
    }

    /// Noise of some bands whose end goes over into its start (it is played as a loop).
    private static func loopedNoise(_ bands: [(frequency: Double, q: Double, level: Float)], count: Int, sampleRate: Double,
                                    random: inout DeterministicRandom) -> [Float] {
        let fade = Int(0.3 * sampleRate), lead = Int(0.05 * sampleRate)
        var filters = bands.map { Band($0.frequency, q: $0.q, sampleRate: sampleRate) }
        var raw = [Float](repeating: 0, count: count + fade)
        for i in -lead..<raw.count {
            let white = Float(random.unit() * 2 - 1)
            var sum: Float = 0
            for b in filters.indices { sum += filters[b].filter(white) * bands[b].level }
            if i >= 0 { raw[i] = sum }
        }
        return (0..<count).map { i in
            guard i < fade else { return raw[i] }
            // Equal power: the two parts have nothing to do with each other, so their squares add up.
            let t = Float(i) / Float(fade)
            return raw[i] * t.squareRoot() + raw[count + i] * (1 - t).squareRoot()
        }
    }

    /// Brings the average loudness to `level`, and the few loudest peaks below 0.9 (softly).
    private static func levelled(_ samples: [Float], to level: Float) -> [Float] {
        let power = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(max(samples.count, 1))
        guard power > 0 else { return samples }
        let gain = level / power.squareRoot()
        return samples.map { 0.9 * tanh($0 * gain / 0.9) }
    }

    /// The tyres of a bike rolling on a ground.
    public static func rolling(_ ground: GroundContact, seconds: Double = 4, sampleRate: Double = 44_100, seed: UInt64 = 21) -> [Float] {
        let count = Int(seconds * sampleRate)
        let recipe = recipe(ground)
        var random = DeterministicRandom(seed: seed)
        var out = loopedNoise(recipe.bands, count: count, sampleRate: sampleRate, random: &random)
        // Swells that repeat with the loop.
        let turns = [2, 5, 11].map { (Double($0) / Double(count) * 2 * .pi, random.range(0, 2 * .pi)) }
        for i in 0..<count {
            let swell = turns.reduce(0.0) { $0 + sin(Double(i) * $1.0 + $1.1) } / 3
            out[i] *= 1 + recipe.flutter * Float(swell)
        }
        let loud = (out.reduce(Float(0)) { $0 + $1 * $1 } / Float(max(count, 1))).squareRoot() * 5
        func grain(at place: Double, _ random: inout DeterministicRandom) {
            // Many small ones, few big ones; the big ones are lower.
            let size = pow(random.unit(), 2)
            let pitch = recipe.pitch.upperBound + (recipe.pitch.lowerBound - recipe.pitch.upperBound) * (size * 0.7 + random.unit() * 0.3)
            let decay = recipe.decay.lowerBound + (recipe.decay.upperBound - recipe.decay.lowerBound) * size
            addGrain(to: &out, at: Int(place * sampleRate) % count, pitch: pitch, decay: decay, level: loud * recipe.grainLevel * Float(0.3 + 0.7 * size),
                     wraps: true, sampleRate: sampleRate, random: &random)
        }
        if ground == .wood {
            // One plank after the other, both wheels.
            let planks = Int(seconds * 14)
            for i in 0..<planks { grain(at: (Double(i) + random.range(-0.12, 0.12) + 0.2) * seconds / Double(planks), &random) }
        } else {
            for _ in 0..<Int(recipe.grainsPerSecond * seconds) { grain(at: random.unit() * seconds, &random) }
        }
        return levelled(out, to: 0.14)
    }

    /// The wind in the rider's ears.
    public static func wind(seconds: Double = 7, sampleRate: Double = 44_100, seed: UInt64 = 22) -> [Float] {
        let count = Int(seconds * sampleRate)
        var random = DeterministicRandom(seed: seed)
        var out = loopedNoise([(140, 0.5, 1), (420, 0.6, 0.5), (900, 0.8, 0.12)], count: count, sampleRate: sampleRate, random: &random)
        for i in 0..<count {
            let t = Double(i) / Double(count) * 2 * .pi
            out[i] *= Float(0.75 + 0.15 * sin(t * 2 + 1) + 0.1 * sin(t * 5))
        }
        return levelled(out, to: 0.14)
    }

    /// How many different steps there are for each ground, so that a run does not sound like a machine.
    public static let stepVariants = 6

    /// One footstep of a running shoe: a dull knock of the foot and the ground giving way under heel and toes.
    public static func footstep(_ ground: GroundContact, variant: Int, sampleRate: Double = 44_100) -> [Float] {
        let count = Int(0.24 * sampleRate)
        let recipe = recipe(ground)
        var random = DeterministicRandom(seed: DeterministicRandom.seed(variant, 31, 23))
        var filters = recipe.bands.map { Band($0.frequency * random.range(0.85, 1.15), q: $0.q, sampleRate: sampleRate) }
        var out = [Float](repeating: 0, count: count)
        // How long the ground gives way, and how much of it is heard against the knock.
        let (length, share): (Double, Float) = switch ground {
        case .asphalt: (0.016, 0.8)
        case .wetAsphalt: (0.040, 1.5)
        case .gravel: (0.045, 1.6)
        case .earth: (0.026, 0.9)
        case .rock: (0.020, 1.1)
        case .wood: (0.022, 0.8)
        case .snow: (0.042, 1.7)
        case .sand: (0.040, 1.6)
        case .mud: (0.040, 1.4)
        }
        let toes = random.range(0.035, 0.055)
        for i in 0..<count {
            let t = Double(i) / sampleRate
            let white = Float(random.unit() * 2 - 1)
            var noise: Float = 0
            for b in filters.indices { noise += filters[b].filter(white) * recipe.bands[b].level }
            func press(_ since: Double) -> Double { since < 0 ? 0 : min(since / 0.004, 1) * exp(-since / length) }
            out[i] = noise * share * 3 * Float(press(t) + 0.6 * press(t - toes))
        }
        let thud = ground == .wood ? random.range(125, 150) : random.range(70, 90)
        addGrain(to: &out, at: 0, pitch: thud, decay: ground == .wood ? 0.035 : 0.02, level: [.snow, .gravel, .sand].contains(ground) ? 0.35 : 0.6, wraps: false,
                 sampleRate: sampleRate, random: &random)
        let stones = ground == .wood ? 1 : Int(recipe.grainsPerSecond * 0.1)
        for _ in 0..<stones {
            addGrain(to: &out, at: Int(random.range(0, toes + length) * sampleRate), pitch: random.range(recipe.pitch.lowerBound, recipe.pitch.upperBound),
                     decay: random.range(recipe.decay.lowerBound, recipe.decay.upperBound), level: recipe.grainLevel * Float(random.range(0.1, 0.5)),
                     wraps: false, sampleRate: sampleRate, random: &random)
        }
        let peak = out.reduce(Float(0)) { max($0, abs($1)) }
        guard peak > 0 else { return out }
        let level = 0.7 * Float(random.range(0.85, 1)), tail = Int(0.03 * sampleRate)
        return out.enumerated().map { $1 / peak * level * min(Float(count - 1 - $0) / Float(tail), 1) }
    }
}
