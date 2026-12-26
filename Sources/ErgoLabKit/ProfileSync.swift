// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// `profile.json` in the export folder and in iCloud: the rider's profile with the time of its last change, so
/// that two devices can tell which copy is newer.
public struct ProfileFile: Codable, Equatable, Sendable {
    public var profile: UserProfile
    public var updatedAt: Date

    public init(profile: UserProfile, updatedAt: Date) {
        self.profile = profile
        self.updatedAt = updatedAt
    }
}

/// Decides how the profile moves between this device and iCloud. Pure logic, so it is unit tested.
public enum ProfileSyncPlan {
    public enum Action: Equatable, Sendable { case none, upload, download }

    /// Clocks of two devices differ a little and the stored time has second precision.
    public static let tolerance: TimeInterval = 2

    /// `local` / `remote`: time of the last change of the copy; `nil` when there is no such copy.
    /// The newer copy wins; a missing copy always loses.
    public static func decide(local: Date?, remote: Date?) -> Action {
        switch (local, remote) {
        case (nil, nil): return .none
        case (_?, nil): return .upload
        case (nil, _?): return .download
        case let (l?, r?):
            if r > l.addingTimeInterval(tolerance) { return .download }
            if l > r.addingTimeInterval(tolerance) { return .upload }
            return .none
        }
    }

    /// Reads a `profile.json`. Files written before profiles were synced both ways hold a plain profile; their
    /// time is the file's modification date (`modified`).
    public static func decode(_ data: Data, modified: Date, decoder: JSONDecoder) -> ProfileFile? {
        if let file = try? decoder.decode(ProfileFile.self, from: data) { return file }
        // The plain profile decodes from anything (every key is optional), so check that it is an object at all.
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any],
              let plain = try? decoder.decode(UserProfile.self, from: data) else { return nil }
        return ProfileFile(profile: plain, updatedAt: modified)
    }

    /// Whole seconds, as stored in the file (so a copy compares equal to itself after a round trip).
    public static func stamp(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}
