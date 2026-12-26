// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import ErgoLabKit

/// The `UserDefaults` / `@AppStorage` keys of the app's own values, in one place so that a typo cannot silently create
/// a second setting. (The structured settings keep their keys next to their types: `PowerSteps.storageKey`,
/// `ResistanceControlSettings.storageKey`, `TreadmillLimits` ...)
enum SettingsKey {
    /// The rider's `UserProfile` as JSON.
    static let profile = "profile"
    /// The selected sport (`Sport.rawValue`) of Home, the Workout Library and the Course Library.
    static let sport = "sport"
    /// The weekly goal as JSON.
    static let weeklyGoal = "weeklyGoal"
    /// Which metrics the ride chart shows for a sport (`"set:power,planned"`; empty until the rider chooses).
    static func chartMetrics(_ sport: Sport) -> String { "chartMetrics.\(sport.rawValue)" }
}
