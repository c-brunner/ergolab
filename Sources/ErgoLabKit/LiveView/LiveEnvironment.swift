// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

// Season, sun and light for the live view playground. All starting values (snow line, tree line, colours) are
// first guesses to be tuned on the device, not measured data.

public enum LiveSeason: String, CaseIterable, Sendable, Identifiable {
    case spring, summer, autumn, winter
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

/// "Auto" follows the date; the others force a season.
public enum LiveSeasonSetting: String, CaseIterable, Sendable, Identifiable {
    case auto, spring, summer, autumn, winter
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }

    public func resolve(date: Date, latitude: Double, calendar: Calendar = .current) -> LiveSeason {
        switch self {
        case .spring: return .spring
        case .summer: return .summer
        case .autumn: return .autumn
        case .winter: return .winter
        case .auto:
            let month = calendar.component(.month, from: date)
            let northern: LiveSeason
            switch month {
            case 12, 1, 2: northern = .winter
            case 3, 4, 5: northern = .spring
            case 6, 7, 8: northern = .summer
            default: northern = .autumn
            }
            guard latitude < 0 else { return northern }
            switch northern {          // the southern hemisphere is half a year off
            case .winter: return .summer
            case .spring: return .autumn
            case .summer: return .winter
            case .autumn: return .spring
            }
        }
    }

    /// The day of the year for the sun: today for "Auto", the middle of the season otherwise.
    public func dayOfYear(date: Date, latitude: Double, calendar: Calendar = .current) -> Int {
        let today = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        guard self != .auto else { return today }
        let season = resolve(date: date, latitude: latitude, calendar: calendar)
        let northern: Int
        switch season {
        case .winter: northern = 20
        case .spring: northern = 110
        case .summer: northern = 200
        case .autumn: northern = 290
        }
        return latitude < 0 ? (northern + 182) % 365 + 1 : northern
    }
}

public enum SeasonRules {
    /// Altitude (m) above which snow lies on the ground in this season. Alps values, shifted about 60 m per degree of
    /// latitude towards the equator. To tune.
    public static func snowLine(season: LiveSeason, latitude: Double) -> Double {
        let base: Double
        switch season {
        case .winter: base = 900
        case .spring: base = 1800
        case .autumn: base = 2200
        case .summer: base = 2900
        }
        return max(0, base + (47 - abs(latitude)) * 60)
    }

    /// Altitude (m) of the tree line: about 1,900 m in the Alps, falling towards the poles. To tune.
    public static func treeline(latitude: Double) -> Double {
        min(max(1900 + (47 - abs(latitude)) * 100, 0), 4000)
    }
}

public enum SolarPosition {
    /// Declination of the sun in degrees (a standard approximation).
    public static func declination(dayOfYear: Int) -> Double {
        23.44 * sin(2 * .pi * Double(284 + dayOfYear) / 365)
    }

    /// Azimuth (degrees clockwise from north) and elevation (degrees) at a local solar hour (12 = sun at its highest).
    public static func position(dayOfYear: Int, solarHour: Double, latitude: Double) -> (azimuth: Double, elevation: Double) {
        let phi = latitude * .pi / 180
        let delta = declination(dayOfYear: dayOfYear) * .pi / 180
        let hourAngle = (solarHour - 12) * 15 * .pi / 180
        let sinElevation = sin(phi) * sin(delta) + cos(phi) * cos(delta) * cos(hourAngle)
        let elevation = asin(min(max(sinElevation, -1), 1))
        let denominator = cos(elevation) * cos(phi)
        var cosAzimuth = denominator.magnitude > 1e-9 ? (sin(delta) - sinElevation * sin(phi)) / denominator : 1
        cosAzimuth = min(max(cosAzimuth, -1), 1)
        var azimuth = acos(cosAzimuth) * 180 / .pi
        if hourAngle > 0 { azimuth = 360 - azimuth }       // afternoon: the sun is in the west
        return (azimuth, elevation * 180 / .pi)
    }

    /// The solar hour at which the sun passes `elevation` degrees, in the morning or the afternoon; `nil` if it never does.
    public static func hour(atElevation target: Double, afternoon: Bool, dayOfYear: Int, latitude: Double) -> Double? {
        let noon = position(dayOfYear: dayOfYear, solarHour: 12, latitude: latitude).elevation
        guard noon >= target else { return nil }
        var h = 12.0
        let step = afternoon ? 0.02 : -0.02
        while h > 0, h < 24 {
            if position(dayOfYear: dayOfYear, solarHour: h, latitude: latitude).elevation <= target { return h }
            h += step
        }
        return nil
    }
}

public enum TimeOfDayChoice: String, CaseIterable, Sendable, Identifiable {
    case morning, noon, goldenHour, custom
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .morning: return "Morning"
        case .noon: return "Midday"
        case .goldenHour: return "Golden hour"
        case .custom: return "Custom"
        }
    }

    /// The solar hour for this choice; `custom` uses `customHour`.
    public func solarHour(customHour: Double, dayOfYear: Int, latitude: Double) -> Double {
        switch self {
        case .morning: return SolarPosition.hour(atElevation: 12, afternoon: false, dayOfYear: dayOfYear, latitude: latitude) ?? 9
        case .noon: return 12
        case .goldenHour: return SolarPosition.hour(atElevation: 7, afternoon: true, dayOfYear: dayOfYear, latitude: latitude) ?? 15.5
        case .custom: return customHour
        }
    }
}

/// Everything about sky, sun and season that the scene needs, resolved once.
public struct LiveEnvironment: Sendable, Equatable {
    public var season: LiveSeason
    public var latitude: Double
    public var dayOfYear: Int
    public var solarHour: Double
    public var sunAzimuth: Double
    public var sunElevation: Double
    public var sky: SkyConditions

    public init(setting: LiveSeasonSetting, time: TimeOfDayChoice, customHour: Double, latitude: Double, date: Date = Date(),
                calendar: Calendar = .current, weather: WeatherChoice = .clear) {
        self.latitude = latitude
        sky = weather.conditions
        season = setting.resolve(date: date, latitude: latitude, calendar: calendar)
        dayOfYear = setting.dayOfYear(date: date, latitude: latitude, calendar: calendar)
        solarHour = time.solarHour(customHour: customHour, dayOfYear: dayOfYear, latitude: latitude)
        let sun = SolarPosition.position(dayOfYear: dayOfYear, solarHour: solarHour, latitude: latitude)
        sunAzimuth = sun.azimuth
        sunElevation = sun.elevation
    }

    public var treeline: Double { SeasonRules.treeline(latitude: latitude) }
    public var snowLine: Double { SeasonRules.snowLine(season: season, latitude: latitude) }
    /// Unit vector towards the sun in the scene (x east, y up, z south).
    public var sunDirection: SIMD3<Float> {
        let az = Float(sunAzimuth * .pi / 180), el = Float(sunElevation * .pi / 180)
        return SIMD3(sin(az) * cos(el), sin(el), -cos(az) * cos(el))
    }
}

public enum SunLight {
    /// Colour of the direct light: white at midday, orange near the horizon.
    public static func color(elevation: Double) -> SIMD3<Float> {
        let t = Float(min(max(elevation / 35, 0), 1))
        return SIMD3<Float>(1.0, 0.62, 0.36) * (1 - t) + SIMD3<Float>(1.0, 0.97, 0.92) * t
    }

    /// Strength of the direct light, from 0 (sun well below the horizon) to 1.
    public static func strength(elevation: Double) -> Float { Float(min(max((elevation + 3) / 12, 0), 1)) }

    /// Brightness of the shade (the sky light), never fully dark so that dusk and night stay visible.
    public static func ambient(elevation: Double) -> Float { 0.22 + 0.26 * Float(min(max((elevation + 8) / 30, 0), 1)) }

    /// How dark (0 ... 1, sRGB numbers) the ground may get by day: `lifted`. 0 at night, when it may be black.
    public static func shadeFloor(elevation: Double) -> Float { 0.15 * Float(min(max((elevation + 4) / 12, 0), 1)) }

    /// Dark ground in the shade, made as light as an eye that is used to the day sees it: the tone curve of the screen takes half of such small numbers
    /// away, and forest floor on a shaded slope was black. Only what is nearly black changes much; the order of light and dark stays, and so does the hue.
    public static func lifted(_ colour: SIMD3<Float>, floor: Float) -> SIMD3<Float> {
        let light = colour.max()
        guard floor > 0, light > 0.001 else { return colour }
        return colour * ((light * light + floor * floor).squareRoot() / light)
    }

    /// The part of the brightness of sunny, level ground that comes from the sun: what the shadow of an object takes away. 0 = no shadows
    /// (night, a sun on the horizon, a closed cloud cover, fog). A low sun counts for a little more than its angle gives, or its long shadows would
    /// hardly show; not for much more, because they cover whole streets, which are dark at that hour already.
    public static func shadowShare(environment: LiveEnvironment) -> Float {
        let elevation = environment.sunElevation, sky = environment.sky
        guard elevation > 2, sky.sunVisibility > 0.3, !sky.hasObjectHaze else { return 0 }
        let direct = strength(elevation: elevation) * sky.sunVisibility * max(Float(sin(elevation * .pi / 180)), 0.2)
        return min(direct / (direct + ambient(elevation: elevation)), 0.6)
    }

    /// The normal to draw a face of the scenery with, so that the light of the sun on it is 1 (its full colour) when it looks towards the sun and 0
    /// (shade) when it looks away, with a short transition. Level faces (streets, water) always count as sunny, like the ground: a low sun
    /// would dim them otherwise, and a high one the walls.
    public static func facing(normal: SIMD3<Float>, sun: SIMD3<Float>) -> SIMD3<Float> {
        let length = simd_length(normal)
        guard length > 1e-6 else { return sun }
        let unit = normal / length, towards = simd_dot(unit, sun)
        if unit.y > 0.9 { return sun }
        let t = min(max(towards / 0.25, 0), 1), light = t * t * (3 - 2 * t)
        let across = abs(sun.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
        let side = simd_normalize(simd_cross(sun, across))
        return light <= 0 ? -sun : sun * light + side * (max(1 - light * light, 0)).squareRoot()
    }

    /// The amount of light of a grey tint (sRGB, 0 ... 1), for materials that take a brightness instead of a tint.
    public static func linear(_ tint: Float) -> Float { tint <= 0.04045 ? tint / 12.92 : pow((tint + 0.055) / 1.055, 2.4) }

    /// The grey tint (sRGB) of an amount of light: the reverse of `linear`.
    public static func tint(_ light: Float) -> Float { light <= 0.0031308 ? light * 12.92 : 1.055 * pow(light, 1 / 2.4) - 0.055 }

    /// A grey factor for materials that do not use scene lights (the road).
    public static func unlitFactor(elevation: Double) -> Float { 0.35 + 0.65 * Float(min(max((elevation + 6) / 30, 0), 1)) }
}
