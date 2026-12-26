// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Observation

/// The rider's profile, decoded once and shared by every screen.
///
/// The saved copy is still the JSON under the profile key (`SettingsKey.profile` in the app) in `UserDefaults` (the sync, the change stamp and the
/// export read it from there), and every change is written through at once. What the store removes is the decoding of
/// that JSON in every view body. Anything that writes the key behind the store's back (the sync adopting a profile from
/// another device) calls `reload()` afterwards.
@MainActor
@Observable
public final class ProfileStore {
    public private(set) var profile: UserProfile
    @ObservationIgnored private var saved: Data
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "profile") {
        self.defaults = defaults
        self.key = key
        let data = defaults.data(forKey: key) ?? Data()
        saved = data
        profile = UserProfile.load(from: data)
    }

    /// Replaces the profile; does nothing when nothing changed.
    public func set(_ new: UserProfile) {
        let data = new.encoded()
        guard data != saved else { return }
        saved = data
        profile = new
        defaults.set(data, forKey: key)
    }

    /// Changes the profile in place: `store.update { $0.ftp = 200 }`.
    public func update(_ change: (inout UserProfile) -> Void) {
        var copy = profile
        change(&copy)
        set(copy)
    }

    /// Reads the saved value again, after something else wrote it.
    public func reload() {
        let data = defaults.data(forKey: key) ?? Data()
        guard data != saved else { return }
        saved = data
        profile = UserProfile.load(from: data)
    }
}
