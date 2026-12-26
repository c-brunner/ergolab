// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// A record that something was deleted, so that no device brings it back from iCloud.
public struct Tombstone: Codable, Equatable, Hashable, Sendable {
    /// Identity of the item: the path without extension, e.g. `Rides/2026-11-25_1308_Morning-Ride`.
    public var key: String
    public var deleted: Date

    public init(key: String, deleted: Date) { self.key = key; self.deleted = deleted }

    /// Union of several lists; for the same key the newest date wins. Sorted by key.
    public static func merged(_ lists: [Tombstone]...) -> [Tombstone] {
        var byKey: [String: Tombstone] = [:]
        for t in lists.joined() where (byKey[t.key]?.deleted ?? .distantPast) <= t.deleted { byKey[t.key] = t }
        return byKey.values.sorted { $0.key < $1.key }
    }
}

/// What a two-way sync with iCloud has to do. Pure logic, so it is unit tested.
///
/// The ride and workout store of the app is the master. Three sets of item keys describe the situation:
/// the store (`store`), the export folder on the device (`local`) and the iCloud folder (`remote`), plus the
/// keys of everything ever deleted (`tombstones`, merged from all devices).
public enum CloudMergePlan {
    public struct Plan: Equatable, Sendable {
        /// Items deleted somewhere: remove their files in iCloud.
        public var deleteRemote: Set<String>
        /// ... and their files on the device.
        public var deleteLocal: Set<String>
        /// ... and their records in the app (the deletion happened on another device).
        public var deleteStore: Set<String>
        /// In iCloud, not on the device, not deleted: bring to the device and into the app.
        public var restore: Set<String>
    }

    public static func plan(store: Set<String>, local: Set<String>, remote: Set<String>, tombstones: Set<String>) -> Plan {
        Plan(deleteRemote: remote.intersection(tombstones),
             deleteLocal: local.intersection(tombstones),
             deleteStore: store.intersection(tombstones),
             restore: remote.subtracting(local).subtracting(tombstones).subtracting(store))
    }

    /// Files on the device without a record in the app belong to items the user deleted.
    public static func deletedLocally(store: Set<String>, local: Set<String>) -> Set<String> {
        local.subtracting(store)
    }

    /// The item key of a file path (`Rides/x.fit` -> `Rides/x`; also `Workouts/`, `Overrides/` and `Courses/`), or nil for files that are no items
    /// (`profile.json`, `Deleted.json`) or lie elsewhere.
    public static func key(forPath path: String) -> String? {
        guard path.hasPrefix("Rides/") || path.hasPrefix("Workouts/") || path.hasPrefix("Overrides/") || path.hasPrefix("Courses/") else { return nil }
        let ns = path as NSString
        let ext = ns.pathExtension
        return ext.isEmpty ? path : String(path.dropLast(ext.count + 1))
    }

    public static func keys(inPaths paths: [String]) -> Set<String> {
        Set(paths.compactMap(key(forPath:)))
    }
}
