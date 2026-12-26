// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// One file in a folder that is mirrored to iCloud Drive.
public struct SyncEntry: Equatable, Sendable {
    /// Path relative to the root of the mirrored folder, e.g. `Rides/2026-11-25_1408_Morning-Ride.fit`.
    public var path: String
    public var size: Int
    public var modified: Date

    public init(path: String, size: Int, modified: Date) {
        self.path = path; self.size = size; self.modified = modified
    }
}

/// Decides which local files an upload to iCloud has to send. Pure logic so it is unit tested.
/// The sync only ever adds or replaces files in iCloud; it never deletes there, so the iCloud folder
/// is a backup that survives deleting a ride or workout in the app.
public enum CloudSyncPlan {
    /// Allowed difference between file dates before a file counts as newer (file systems round dates).
    public static let tolerance: TimeInterval = 2

    /// A local file is uploaded when iCloud does not have it, when the size differs, or when the local
    /// copy was modified after the one in iCloud.
    public static func filesToUpload(local: [SyncEntry], remote: [SyncEntry]) -> [SyncEntry] {
        let remoteByPath = Dictionary(remote.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        return local
            .filter { file in
                guard let there = remoteByPath[file.path] else { return true }
                return there.size != file.size || file.modified > there.modified.addingTimeInterval(tolerance)
            }
            .sorted { $0.path < $1.path }
    }

    /// File name of a ride, sortable and readable: `2026-11-25_1308_Morning-Ride.fit`.
    public static func rideFileName(start: Date, title: String, timeZone: TimeZone = utc) -> String {
        rideBaseName(start: start, title: title, timeZone: timeZone) + ".fit"
    }

    /// The time in the name is UTC on purpose: the name identifies the ride across devices and time zones.
    public static let utc = TimeZone(identifier: "UTC")!

    /// Name of a ride without extension; `Rides/<base>.fit` and `Rides/<base>.json` belong together.
    public static func rideBaseName(start: Date, title: String, timeZone: TimeZone = utc) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: start)
        let stamp = String(format: "%04d-%02d-%02d_%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
        return "\(stamp)_\(slug(title))"
    }

    /// Letters and digits kept, everything else becomes a single dash; never empty.
    public static func slug(_ text: String) -> String {
        var out = ""
        var lastDash = false
        for ch in text {
            if ch.isLetter || ch.isNumber {
                out.append(ch); lastDash = false
            } else if !lastDash, !out.isEmpty {
                out.append("-"); lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "Ride" : String(out.prefix(60))
    }
}
