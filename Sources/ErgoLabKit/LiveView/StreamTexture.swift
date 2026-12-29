// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// How the water of a stream looks at one place.
public enum StreamLook: Int, CaseIterable, Sendable {
    // (In the order of the texture.)
    case river, calm, rapid, falls

    /// Metres per second.
    var speed: Double {
        switch self {
        case .river: return 1.2
        case .calm: return 1
        case .rapid: return 2
        case .falls: return 4.5
        }
    }
}

/// The surface of running water: strips side by side in one texture, with streaks along the flow. The whole texture is moved along (`offset`), so
/// all water of a window is one mesh with one material; that it runs faster where it is steep comes from the texture coordinates of the mesh, which
/// are stretched there.
public enum StreamTexture {
    public static let width = 256, height = 512
    /// Metres that one length of the texture covers in calm water.
    static let length = 6.0
    /// Pixels at both sides of a strip that repeat its edge.
    static let margin = 4
    private static let strip = width / StreamLook.allCases.count

    /// The texture coordinate across the water (0 ... 1 from the left to the right bank).
    static func u(_ look: StreamLook, across: Double) -> Float {
        Float((Double(look.rawValue * strip + margin) + Double(strip - 2 * margin) * min(max(across, 0), 1)) / Double(width))
    }

    /// How much the coordinate along the water grows in a metre.
    static func perMetre(_ look: StreamLook) -> Double { 1 / (length * look.speed) }

    /// What is added to the coordinate along the water after some seconds, 0 ... 1. (Coordinates grow downstream. RealityKit counts the rows of a texture from
    /// the bottom and adds the offset after that, so the picture moves downstream when the offset grows: measured in the simulator.)
    public static func offset(seconds: Double) -> Float {
        let turns = seconds / length
        return Float(turns - turns.rounded(.down))
    }

    /// RGBA pixels. In winter the water is frozen (and does not move).
    public static func bake(season: LiveSeason) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: width * height * 4)
        let base = ObjectPalette.colors(season: season)[ObjectPalette.Index.water], isFrozen = season == .winter
        let foam = rgb(236, 243, 248)
        func noise(_ x: Double, _ v: Double, cells: Int, seed: UInt64) -> Float {
            let y = v * Double(cells), share = Double(smoothstep(0.85, 1, v)), here = ValueNoise.noise(x, y, seed: seed)
            return Float(share > 0 ? here * (1 - share) + ValueNoise.noise(x, y - Double(cells), seed: seed) * share : here)
        }
        for look in StreamLook.allCases {
            for column in 0..<strip {
                let u = min(max((Double(column - margin) + 0.5) / Double(strip - 2 * margin), 0), 1), bank = Float(min(u, 1 - u))
                for row in 0..<height {
                    let v = (Double(row) + 0.5) / Double(height), seed = UInt64(80 + look.rawValue * 5)
                    // The lines of the flow wind a little.
                    let x = u + 0.05 * Double(noise(u * 2, v, cells: 5, seed: seed) - 0.5)
                    let streak = 0.6 * noise(x * 9, v, cells: 7, seed: seed + 1) + 0.4 * noise(x * 20, v, cells: 16, seed: seed + 2)
                    var colour = base
                    if isFrozen {
                        colour = mix(base, foam, 0.3 + 0.5 * streak)
                    } else {
                        switch look {
                        case .river, .calm:
                            colour = base * (0.86 + 0.28 * streak)
                            colour = mix(colour, rgb(150, 190, 212), 0.6 * smoothstep(0.62, 0.78, streak))
                            // The stones of the bank show through at the sides.
                            colour = mix(colour, base * 0.62, 0.6 * smoothstep(look == .river ? 0.05 : 0.14, 0, bank))
                        case .rapid:
                            colour = mix(base * 1.1, foam, 0.15 + 0.7 * smoothstep(0.4, 0.75, streak))
                        case .falls:
                            colour = mix(rgb(158, 188, 208), foam, smoothstep(0.28, 0.6, streak))
                        }
                    }
                    let index = (row * width + look.rawValue * strip + column) * 4, rgba = bytes(colour)
                    out[index] = rgba[0]; out[index + 1] = rgba[1]; out[index + 2] = rgba[2]
                }
            }
        }
        return out
    }
}
