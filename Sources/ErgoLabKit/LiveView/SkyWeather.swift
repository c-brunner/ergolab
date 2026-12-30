// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The weather the Playground can show. It changes the clouds in the sky, how much of the sun reaches the ground, the colour
/// of sky and distance and how thick the haze is.
public enum WeatherChoice: String, CaseIterable, Sendable, Identifiable {
    case clear, fewClouds, partlyCloudy, overcast, foggy, rain, showers, snowfall, thunderstorm
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .clear: return "Clear"
        case .fewClouds: return "Few clouds"
        case .partlyCloudy: return "Partly cloudy"
        case .overcast: return "Overcast"
        case .foggy: return "Fog"
        case .rain: return "Rain"
        case .showers: return "Sun and showers"
        case .snowfall: return "Snowfall"
        case .thunderstorm: return "Thunderstorm"
        }
    }

    public var conditions: SkyConditions {
        switch self {
        case .clear: return SkyConditions(cloudCover: 0, fog: 0)
        case .fewClouds: return SkyConditions(cloudCover: 0.22, fog: 0)
        case .partlyCloudy: return SkyConditions(cloudCover: 0.5, fog: 0)
        case .overcast: return SkyConditions(cloudCover: 1, fog: 0.12)
        case .foggy: return SkyConditions(cloudCover: 0.9, fog: 0.85)
        case .rain: return SkyConditions(cloudCover: 1, fog: 0.3)
        case .showers: return SkyConditions(cloudCover: 0.6, fog: 0)
        case .snowfall: return SkyConditions(cloudCover: 1, fog: 0.45)
        case .thunderstorm: return SkyConditions(cloudCover: 1, fog: 0.4)
        }
    }

    /// What falls from the sky.
    public var precipitation: PrecipitationKind {
        switch self {
        case .rain, .showers, .thunderstorm: return .rain
        case .snowfall: return .snow
        default: return .none
        }
    }

    /// How far the wind moves the tips of the grass (m).
    public var grassSway: Float {
        switch self {
        case .thunderstorm: return 0.16
        case .rain, .overcast: return 0.09
        case .foggy: return 0.02
        default: return 0.055
        }
    }

    /// Whether lightning flashes and thunder rolls (see `Thunderstorm`).
    public var hasLightning: Bool { self == .thunderstorm }
}

/// Cloud cover and fog, both 0 ... 1.
public struct SkyConditions: Sendable, Equatable {
    public var cloudCover: Double
    public var fog: Double

    public init(cloudCover: Double, fog: Double) {
        self.cloudCover = min(max(cloudCover, 0), 1)
        self.fog = min(max(fog, 0), 1)
    }

    /// How much of the direct light of the sun reaches the ground: 1 under a clear sky, about 0.2 under thick cloud or fog.
    public var sunVisibility: Float {
        let cloud = 1 - 0.8 * smoothstep(0.4, 1.0, Float(cloudCover))
        return cloud * (1 - 0.5 * Float(fog))
    }

    /// How grey the sky and the distance are (0 = the colours of a clear sky).
    public var greyness: Float { max(0.65 * smoothstep(0.35, 1.0, Float(cloudCover)), 0.9 * Float(fog)) }

    /// The haze of a terrain ring: `base` is the haze of the clear day (0 near, more far away). Fog adds a little close by and
    /// swallows the far rings.
    public func haze(base: Float) -> Float {
        let fogAmount = Float(fog)
        let weight = 0.18 + 0.82 * min(base / 0.62, 1)
        return min(base + (1 - base) * fogAmount * weight, 0.98)
    }
}

// MARK: Fog on objects

extension SkyConditions {
    /// Distance bands for fog on plants, buildings and the road: scenery is grouped into a few bands (by its distance from the rider) and
    /// every band has its own colour table, so a mesh needs no per-vertex fog. `hazeBandEdges` are the upper limits of bands 0 ... 3.
    public static let hazeBandEdges: [Double] = [120, 250, 450, 800]
    /// A distance that stands for each band (metres): where the fog amount of the band is computed.
    public static let hazeBandDistances: [Double] = [60, 185, 350, 625, 1100]
    public static var hazeBandCount: Int { hazeBandDistances.count }

    /// The band of a distance in metres (0 = nearest).
    public static func hazeBand(distance: Double) -> Int {
        for (index, edge) in hazeBandEdges.enumerated() where distance < edge { return index }
        return hazeBandEdges.count
    }

    /// Whether fog changes the colour of nearby scenery at all (a clear day is already handled by the haze of the terrain rings).
    public var hasObjectHaze: Bool { fog > 0.02 }

    /// Metres in which fog closes (two thirds of it are there after this distance).
    public var hazeLength: Double { 900 - 600 * fog }

    /// How far (0 ... 0.95) scenery at `distance` metres fades towards the haze colour: nothing without fog, with thick fog
    /// about 15 % at 60 m and nearly all of it at 1 km.
    public func objectHaze(distance: Double) -> Float {
        guard hasObjectHaze else { return 0 }
        return Float(min(0.95, fog * (1 - exp(-max(distance, 0) / hazeLength))))
    }

    /// The fog amount of every band (all 0 without fog).
    public func objectHazeAmounts() -> [Float] {
        Self.hazeBandDistances.map { objectHaze(distance: $0) }
    }
}

/// Mixes the colours of an RGBA texture towards a haze colour (alpha stays as it is).
public enum HazeTint {
    public static func apply(rgba: [UInt8], colour: SIMD3<Float>, amount: Float) -> [UInt8] {
        guard amount > 0, rgba.count >= 4 else { return rgba }
        let t = min(max(amount, 0), 1)
        let target = [colour.x, colour.y, colour.z].map { min(max($0, 0), 1) * 255 }
        var result = rgba
        var index = 0
        while index + 3 < result.count {
            for channel in 0..<3 {
                let value = Float(result[index + channel])
                result[index + channel] = UInt8(min(max((value + (target[channel] - value) * t).rounded(), 0), 255))
            }
            index += 4
        }
        return result
    }
}
