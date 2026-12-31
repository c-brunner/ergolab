// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The look of the finished picture for an hour, a season and a weather: a few numbers that `ColourGrading` works with. Looks are mixed by mixing their
/// numbers, so a change of the light can go over smoothly without anything being made again.
///
/// The curve of each colour channel (x = 0 ... 1, as bright as it looks, not the amount of light): x + x (1 - x) (low (1 - x) + high x).
/// Black stays black and white stays white whatever the numbers are, and with numbers between -1 and 1 it only ever rises: nothing is cut off, nothing turns round.
public struct GradingLook: Sendable, Equatable {
    /// What the curve does to dark and to light tones, for red, green and blue: below 0 darker, above 0 brighter; differences between the three are a tint.
    public var low = SIMD3<Float>.zero, high = SIMD3<Float>.zero
    /// More (above 0) or less colour.
    public var colour: Float = 0
    /// How much darker the corners are.
    public var corners: Float = 0

    public init(low: SIMD3<Float> = .zero, high: SIMD3<Float> = .zero, colour: Float = 0, corners: Float = 0) {
        (self.low, self.high, self.colour, self.corners) = (low, high, colour, corners)
    }

    /// The strength of all looks together: 0 = the picture as it comes, 1 = as made here. The one number to tune.
    public static let strength: Float = 1

    // The looks. Shadows a little cool and lights a little warm in low sun; a clear day has no tint at all.
    static let day = GradingLook(low: SIMD3(repeating: -0.28), high: SIMD3(repeating: 0.24), colour: 0.08, corners: 0.03)
    /// (Its dark tones are not pressed down: under a low sun whole streets lie in the shade.)
    static let lowSun = GradingLook(low: SIMD3(-0.06, -0.02, 0.06), high: SIMD3(0.30, 0.18, -0.06), colour: 0.10, corners: 0.05)
    static let blueHour = GradingLook(low: SIMD3(-0.08, -0.02, 0.09), high: SIMD3(0.00, 0.05, 0.12), colour: 0.05, corners: 0.05)
    /// (The dark tones are lifted: the picture has to be read in a lit room.)
    static let night = GradingLook(low: SIMD3(0.28, 0.31, 0.36), high: SIMD3(0.10, 0.10, 0.12), colour: 0, corners: 0.02)
    static let grey = GradingLook(low: SIMD3(-0.13, -0.09, -0.06), high: SIMD3(0.00, 0.05, 0.09), colour: -0.16, corners: 0.05)
    static let fog = GradingLook(low: SIMD3(0.02, 0.05, 0.08), high: SIMD3(-0.05, -0.01, 0.03), colour: -0.20, corners: 0.03)
    static let tunnel = GradingLook(low: SIMD3(0.06, 0.04, 0.02), high: SIMD3(0.10, 0.06, 0.00), colour: 0, corners: 0.05)

    /// The look for the light outside, `inTunnel` (0 ... 1) of it replaced by that of a tunnel.
    public init(environment: LiveEnvironment, inTunnel: Double = 0) {
        let elevation = Float(environment.sunElevation), sky = environment.sky
        // From night over the blue hour and the low sun to the day.
        let sunUp = smoothstep(-4, 1, elevation)
        var look = Self.night.mixed(with: Self.blueHour, smoothstep(-13, -6, elevation))
        look = look.mixed(with: Self.lowSun, sunUp)
        look = look.mixed(with: Self.day, smoothstep(10, 32, elevation))
        // Clouds and fog take the light of the sun away, but at night there is none to take.
        let light = smoothstep(-13, -2, elevation)
        look = look.mixed(with: Self.grey, min(sky.greyness / 0.65, 1) * light)
        look = look.mixed(with: Self.fog, smoothstep(0.35, 0.85, Float(sky.fog)) * light)
        if environment.season == .winter {
            // Softer, and a breath cooler in the shade; the lights stay lower, so that snow keeps its shapes.
            let soft = GradingLook(low: look.low * 0.7 + SIMD3(-0.04, 0, 0.05), high: look.high * 0.45 + SIMD3(-0.03, 0, 0.03), colour: look.colour * 0.5, corners: look.corners * 0.6)
            look = look.mixed(with: soft, sunUp)
        }
        self = look.mixed(with: Self.tunnel, Float(min(max(inTunnel, 0), 1)))
    }

    /// `share` (0 ... 1) of the way to another look.
    public func mixed(with other: GradingLook, _ share: Float) -> GradingLook {
        // (Written so that a share of 1 gives exactly the other look.)
        let rest = 1 - share
        return GradingLook(low: low * rest + other.low * share, high: high * rest + other.high * share, colour: colour * rest + other.colour * share,
                           corners: corners * rest + other.corners * share)
    }

    /// The look a moment later on the way to `target`: most of the way in a second. (Without a look before, the target at once.)
    public static func step(from now: GradingLook?, to target: GradingLook, dt: Double) -> GradingLook {
        guard let now, now != target else { return target }
        let next = now.mixed(with: target, Float(1 - exp(-max(dt, 0) / 0.6)))
        let left = simd_reduce_max(simd_abs(next.low - target.low)) + simd_reduce_max(simd_abs(next.high - target.high)) + abs(next.colour - target.colour) + abs(next.corners - target.corners)
        return left < 0.001 ? target : next
    }

    /// The curve of one channel, the same as in the shader.
    static func curve(_ x: Float, low: Float, high: Float) -> Float { x + x * (1 - x) * (low * (1 - x) + high * x) }
}

extension PictureShader.Params {
    /// Fills in what the last pass needs. `look.z`: a step of the 8 bit picture, for the grain against bands; `look.w`: how much strong greens are held back
    /// (contrast makes them louder).
    public mutating func setGrading(_ grading: GradingLook, strength: Float = GradingLook.strength) {
        grade = SIMD4(grading.low, grading.colour) * strength
        shade = SIMD4(grading.high, grading.corners) * strength
        look.z = 1 / 255
        look.w = 0.12 * strength
    }
}
