// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Snow that stays on the ground while it snows (outside winter, where it lies already): the ground, the road, roofs, plants and rocks turn white in a
/// few steps. The ground and the grass get it in their materials (`GroundGraph`, `GrassGraph`), the rest in its colours.
public enum SettlingSnow {
    public static let steps = 8
    /// Seconds of snowfall until everything is as white as it gets.
    public static let duration = 360.0
    /// The colour of the snow in full light (sRGB numbers).
    static let white = SIMD3<Float>(0.93, 0.95, 0.985)

    public static func step(seconds: Double) -> Int { min(max(Int(seconds / duration * Double(steps)), 0), steps) }
    public static func amount(step: Int) -> Float { Float(min(max(step, 0), steps)) / Float(steps) }
    /// `light`: how bright unlit things are at this hour (`SunLight.unlitFactor`).
    public static func colour(light: Float) -> SIMD3<Float> { white * light }

    /// How much of a palette colour is under the snow at the end (0 = none): roofs most, plants and rocks in part, walls and signs not at all.
    public static func share(palette index: Int) -> Float {
        typealias I = ObjectPalette.Index
        switch index {
        case I.roofRed, I.roofGrey, I.roofBrown, I.roofDark, I.roofGreen, I.roofOrange: return 0.92
        case I.rock, I.rockDark: return 0.55
        case I.coniferDark, I.coniferMid, I.coniferLight, I.larch: return 0.5
        case I.leaf, I.leafLight, I.bush, I.blossomWhite, I.blossomCream, I.blossomPink, I.blossomRose: return 0.45
        case I.tuft, I.tuftLight: return 0.65
        case I.asphalt, I.footpath, I.gravelRoad, I.ballast, I.platform, I.bare, I.wetEarth: return 0.75
        default: return 0
        }
    }

    /// The colour table (`ObjectPalette.shadedRGBA`) with snow on it.
    public static func whiten(table: [UInt8], amount: Float, light: Float) -> [UInt8] {
        guard amount > 0 else { return table }
        var result = table
        let snow = colour(light: light)
        for index in 0..<ObjectPalette.count {
            let mix = share(palette: index) * amount
            guard mix > 0 else { continue }
            for (row, brightness) in ObjectPalette.shadeBrightness.enumerated() {
                let base = (row * ObjectPalette.count + index) * 4
                guard base + 2 < result.count else { continue }
                for channel in 0..<3 {
                    let value = Float(result[base + channel])
                    result[base + channel] = UInt8(min(max(value + (snow[channel] * brightness * 255 - value) * mix, 0), 255))
                }
            }
        }
        return result
    }

    /// How much of the snow colour the road takes (`PrecipitationKind.roadTint` has a fixed amount): cars keep it from closing.
    public static func road(amount: Float) -> Float { 0.12 + 0.5 * amount }
}
