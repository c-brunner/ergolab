// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import ErgoLabKit

/// When the profile on this device last changed. The profile itself lives in UserDefaults (`@AppStorage(SettingsKey.profile)`)
/// and is edited from many screens, so changes are noticed by comparing it with the copy saved at the last stamp.
enum ProfileStamp {
    private static let stampKey = "profileUpdatedAt"
    private static let snapshotKey = "profileSnapshot"

    /// Time of the last change; `nil` when no profile has been saved yet. Stamps a change made since the last call.
    /// The first time (a profile from before this feature), the stamp is the date of the existing export file,
    /// which is when the profile last changed in the previous version.
    @discardableResult
    static func noteChange() -> Date? {
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: SettingsKey.profile), !data.isEmpty else { return nil }
        let profile = UserProfile.load(from: data)
        let snapshot = defaults.data(forKey: snapshotKey).map { UserProfile.load(from: $0) }
        if let snapshot, snapshot == profile, let stamp = defaults.object(forKey: stampKey) as? Date { return stamp }

        var stamp = Date()
        if snapshot == nil,
           let attributes = try? FileManager.default.attributesOfItem(atPath: LocalFiles.root.appendingPathComponent("profile.json").path),
           let modified = attributes[.modificationDate] as? Date {
            stamp = modified
        }
        stamp = ProfileSyncPlan.stamp(stamp)
        defaults.set(stamp, forKey: stampKey)
        defaults.set(profile.encoded(), forKey: snapshotKey)
        return stamp
    }

    /// Makes the copy from iCloud the profile of this device, with its time.
    static func adopt(_ file: ProfileFile) {
        let defaults = UserDefaults.standard
        let data = file.profile.encoded()
        defaults.set(data, forKey: SettingsKey.profile)
        defaults.set(data, forKey: snapshotKey)
        defaults.set(file.updatedAt, forKey: stampKey)
    }
}
