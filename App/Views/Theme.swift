// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import ErgoLabKit

/// Semantic colours. Light/dark variants are expressed with `Color(light:dark:)` so one definition
/// serves both themes; move them into the asset catalog once the palette settles.
extension Color {
    init(light: Color, dark: Color) {
        self = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
    }

    static let surface = Color(light: Color(white: 0.97), dark: Color(red: 0.08, green: 0.09, blue: 0.11))
    static let surfaceRaised = Color(light: .white, dark: Color(red: 0.13, green: 0.14, blue: 0.17))
    static let accent = Color(red: 0.25, green: 0.43, blue: 0.97)          // the blue GO button
}

extension IntensityZone {
    var color: Color {
        switch self {
        case .recovery: Color(light: Color(white: 0.72), dark: Color(white: 0.45))
        case .endurance: Color(red: 0.49, green: 0.69, blue: 0.97)
        case .tempo: Color(red: 0.30, green: 0.84, blue: 0.45)
        case .threshold: Color(red: 1.00, green: 0.74, blue: 0.36)
        case .vo2max: Color(red: 1.00, green: 0.44, blue: 0.42)
        case .anaerobic: Color(red: 1.00, green: 0.22, blue: 0.21)
        case .neuromuscular: Color(red: 0.867, green: 0.627, blue: 0.867)
        }
    }
}

extension HeartRateZone {
    /// Same colours as the power zones, so a glance at the ride screen reads the same: grey, blue, green, orange, red.
    var color: Color {
        switch self {
        case .zone1: IntensityZone.recovery.color
        case .zone2: IntensityZone.endurance.color
        case .zone3: IntensityZone.tempo.color
        case .zone4: IntensityZone.threshold.color
        case .zone5: IntensityZone.anaerobic.color
        }
    }
}

extension WorkoutGoal {
    var gradient: LinearGradient {
        let colors: [Color] = switch self {
        case .fatBurning: [Color(red: 0.0, green: 0.80, blue: 0.30), Color(red: 0.2, green: 0.90, blue: 0.55)]
        case .endurance: [Color(red: 1.0, green: 0.45, blue: 0.20), Color(red: 1.0, green: 0.65, blue: 0.0)]
        case .strength: [Color(red: 0.80, green: 0.22, blue: 0.18), Color(red: 0.98, green: 0.52, blue: 0.40)]
        case .test: [Color(red: 0.25, green: 0.43, blue: 0.97), Color(red: 0.45, green: 0.60, blue: 1.0)]
        case .recovery: [Color(red: 0.25, green: 0.65, blue: 0.70), Color(red: 0.45, green: 0.82, blue: 0.80)]
        case .hiit: [Color(red: 0.85, green: 0.15, blue: 0.40), Color(red: 1.0, green: 0.40, blue: 0.55)]
        case .climbing: [Color(red: 0.40, green: 0.30, blue: 0.75), Color(red: 0.62, green: 0.50, blue: 0.95)]
        case .threshold: [Color(red: 0.10, green: 0.45, blue: 0.80), Color(red: 0.25, green: 0.70, blue: 0.95)]
        case .cadence: [Color(red: 0.90, green: 0.65, blue: 0.0), Color(red: 1.0, green: 0.82, blue: 0.25)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

func formatClock(_ seconds: TimeInterval) -> String {
    let s = max(Int(seconds.rounded(.up)), 0)
    return String(format: "%02d:%02d", s / 60, s % 60)
}

/// User-selectable theme (the app also follows the system by default).
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
