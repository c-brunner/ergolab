// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The sun blinds a little when the rider looks towards it: a shine with soft rays over the picture. It goes when a mountain, a wood or a cloud stands in
/// front of the sun.
public enum SunGlare {
    public static let size = 128
    /// The shine reaches this far from the sun (radians). Its strongest share.
    public static let reach: Float = 0.42, strongest: Float = 1

    /// RGBA, the light that is added: a small bright middle, a wide veil, and rays of uneven length.
    public static func pixels(colour: SIMD3<Float>) -> [UInt8] {
        var pixels: [UInt8] = []
        pixels.reserveCapacity(size * size * 4)
        for row in 0..<size {
            for column in 0..<size {
                let x = (Float(column) + 0.5) / Float(size) * 2 - 1, y = (Float(row) + 0.5) / Float(size) * 2 - 1, r = (x * x + y * y).squareRoot(), a = atan2(y, x)
                let rays = pow(abs(cos(a * 4 + 0.4)), 26) * 0.75 + pow(abs(cos(a * 3 - 0.7)), 34) * 0.5
                let edge = pow(max(1 - r, 0), 2), light = (0.9 * exp(-pow(r / 0.09, 2)) + 0.42 * exp(-pow(r / 0.4, 2)) + 0.7 * rays * exp(-r / 0.26)) * min(edge * 1.6, 1)
                let c = simd_min(colour * light, SIMD3(repeating: 1)) * 255
                pixels += [UInt8(c.x), UInt8(c.y), UInt8(c.z), 255]
            }
        }
        return pixels
    }

    /// 0 ... 1: whether there is a sun that can blind.
    public static func share(sunElevation: Double, sky: SkyConditions) -> Float {
        guard sky.sunVisibility > 0.3, !sky.hasObjectHaze else { return 0 }
        return smoothstep(-0.3, 3, Float(sunElevation)) * sky.sunVisibility
    }
    /// By the angle (radians) between the view and the sun: full in the middle of the picture, gone when the sun is well outside.
    public static func facing(angle: Float) -> Float { smoothstep(1.05, 0.35, angle) }

    /// Metres from the eye at which the ground is looked up, and how high a wood stands.
    static let steps: [Double] = (0..<34).map { 12 * pow(1.27, Double($0)) }, trees = 14.0
    /// How free the way to the sun is, 0 ... 1. `direction`: towards the sun.
    public static func open(eye: SIMD3<Double>, direction: SIMD3<Double>, heightAt: (_ east: Double, _ north: Double) -> Double?, isWood: (_ east: Double, _ north: Double) -> Bool) -> Float {
        let flat = max((direction.x * direction.x + direction.z * direction.z).squareRoot(), 0.05)
        var least = 1.0
        for step in steps {
            let p = eye + direction / flat * step
            // (Above every mountain.)
            if p.y > 4900 { break }
            guard var ground = heightAt(p.x, -p.z) else { continue }
            if step < 1500, isWood(p.x, -p.z) { ground += trees }
            least = min(least, (p.y - ground) / step)
        }
        return smoothstep(-0.006, 0.012, Float(least))
    }
}
