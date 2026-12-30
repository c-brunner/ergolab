// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Satellites in the first hours after dusk and before dawn: a steady point that takes some minutes to cross the sky and goes out where it flies into
/// the shadow of the earth. The flights are made up, the shadow is worked out.
public enum Satellites {
    /// Seconds between two chances for one (longer than a crossing, so there is never more than one), and how often there is one.
    public static let slot = 600.0, share = 0.75
    static let earth = 6371.0
    /// Below this height it is lost in the air (degrees).
    static let lowest = 8.0

    public struct Pass: Sendable, Equatable {
        /// Kilometres above the ground; the direction of the compass where it stands highest and how high (degrees); which way it crosses there; seconds after the start of the slot.
        public var height: Double, azimuth: Double, highest: Double, isToTheRight: Bool, middle: Double
    }

    public static func fly(sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Bool {
        sunElevation > -27 && NightSky.stars(sunElevation: sunElevation) > 0.25 && precipitation == .none && !sky.hasObjectHaze && sky.cloudCover < 0.7
    }

    public static func number(time: Double) -> Int { Int((time / slot).rounded(.down)) }

    /// `ahead`: the direction that the ride looks in (degrees), so that most of them are seen from the saddle.
    static func pass(number: Int, ahead: Double) -> Pass? {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(number, 5, 1957))
        guard random.unit() < share else { return nil }
        return Pass(height: random.range(480, 760), azimuth: ahead + random.range(-55, 55), highest: random.range(24, 52), isToTheRight: random.unit() < 0.5, middle: random.range(285, 315))
    }

    /// Kilometres from the middle of the earth, some seconds after it stood highest (y points to the zenith of the rider).
    static func position(_ pass: Pass, after seconds: Double) -> SIMD3<Double> {
        let radius = earth + pass.height, e = pass.highest * .pi / 180, a = pass.azimuth * .pi / 180
        // The angle at the middle of the earth between the rider and the place below it.
        let away = acos(earth / radius * cos(e)) - e, side = SIMD3(sin(a), 0, -cos(a)), right = SIMD3(cos(a), 0, sin(a))
        let nearest = SIMD3(0, cos(away), 0) + side * sin(away), angle = (398_600 / (radius * radius * radius)).squareRoot() * seconds * (pass.isToTheRight ? 1 : -1)
        return (nearest * cos(angle) + right * sin(angle)) * radius
    }

    /// 1 in the sun, 0 in the shadow of the earth; the air at its edge makes it soft.
    static func sunlight(_ position: SIMD3<Double>, sun: SIMD3<Double>) -> Double {
        let along = simd_dot(position, sun)
        return along > 0 ? 1 : smoothstep(earth + 5, earth + 90, simd_length(position - sun * along))
    }

    /// Where it is now (from the eye) and how bright (0 ... 1); `nil` when none is seen.
    public static func sight(time: Double, ahead: Double, sun: SIMD3<Float>) -> (direction: SIMD3<Float>, light: Float)? {
        let k = number(time: time)
        guard let pass = pass(number: k, ahead: ahead) else { return nil }
        let place = position(pass, after: time - Double(k) * slot - pass.middle), sight = place - SIMD3(0, earth, 0), far = simd_length(sight), direction = sight / far
        let height = asin(direction.y) * 180 / .pi, light = smoothstep(lowest, lowest + 9, height) * sunlight(place, sun: SIMD3<Double>(sun)) * min(0.75 + 0.25 * (700 / far), 1)
        guard light > 0.01 else { return nil }
        return (SIMD3<Float>(direction), Float(light))
    }

    /// Half the size of the picture as an angle: like a bright star with a faint shine.
    public static let size: Float = 0.0042
    public static let pixelSize = 32
    public static func pixels() -> [UInt8] {
        var pixels: [UInt8] = []
        for row in 0..<pixelSize {
            for column in 0..<pixelSize {
                let x = (Float(column) + 0.5) / Float(pixelSize) * 2 - 1, y = (Float(row) + 0.5) / Float(pixelSize) * 2 - 1, r = (x * x + y * y).squareRoot()
                pixels += [255, 253, 246, UInt8(min(smoothstep(0.52, 0.3, r) + 0.22 * smoothstep(0.96, 0.3, r), 1) * 255)]
            }
        }
        return pixels
    }
}
