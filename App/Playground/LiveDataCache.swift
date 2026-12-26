// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import ErgoLabKit

/// The persistent disk cache of the live view: elevation tiles (`terrain`) and map answers (`osm`). It lives in Application Support (the system
/// does not empty it like the Caches folder, so a course that was ridden once needs no network again), is left out of the device backup, has a
/// size limit that the user sets (up to 8 GB; the least recently used files go first) and can be cleared.
enum LiveDataCache {
    static let limitKey = "liveViewCacheLimitGB"

    /// The folder of the cache; the older cache in the Caches folder is moved here once.
    static let root: URL = {
        let manager = FileManager.default
        var folder = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LiveView", isDirectory: true)
        let old = manager.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("LiveView", isDirectory: true)
        if manager.fileExists(atPath: old.path), !manager.fileExists(atPath: folder.path) {
            try? manager.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? manager.moveItem(at: old, to: folder)
        }
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
    }()

    static func folder(_ name: String) -> URL { root.appendingPathComponent(name, isDirectory: true) }

    /// The folders that count towards the limit and are emptied by "clear" (the small route files of the built-in courses stay).
    private static let cachedFolders = ["terrain", "osm"]

    static var limitGigabytes: Double {
        get {
            let stored = UserDefaults.standard.double(forKey: limitKey)
            return stored > 0 ? min(max(stored, CachePolicy.gigabyteRange.lowerBound), CachePolicy.gigabyteRange.upperBound) : CachePolicy.defaultGigabytes
        }
        set { UserDefaults.standard.set(newValue, forKey: limitKey) }
    }

    private static let lock = NSLock()
    /// Only touched while `lock` is held.
    nonisolated(unsafe) private static var writtenSinceTrim = 0

    /// Called after a file was written: the cache is checked against its limit after every 32 MB written.
    static func noteWrite(bytes: Int) {
        lock.lock()
        writtenSinceTrim += bytes
        let due = writtenSinceTrim >= 32_000_000
        if due { writtenSinceTrim = 0 }
        lock.unlock()
        if due { Task.detached(priority: .utility) { trim() } }
    }

    /// Marks a file as used now (so that it is the last to go), at most once an hour.
    static func touch(_ file: URL) {
        let manager = FileManager.default
        guard let date = (try? manager.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date, Date().timeIntervalSince(date) > 3600 else { return }
        try? manager.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
    }

    private static func entries() -> [CachePolicy.Entry] {
        var result: [CachePolicy.Entry] = []
        for name in cachedFolders {
            let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
            guard let files = try? FileManager.default.contentsOfDirectory(at: folder(name), includingPropertiesForKeys: keys) else { continue }
            for file in files {
                guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                result.append(CachePolicy.Entry(path: file.path, bytes: values.fileSize ?? 0, lastUsed: values.contentModificationDate ?? .distantPast))
            }
        }
        return result
    }

    static func totalBytes() -> Int { entries().reduce(0) { $0 + $1.bytes } }

    /// Deletes the least recently used files while the cache is over its limit.
    static func trim() {
        lock.lock()
        defer { lock.unlock() }
        for path in CachePolicy.evictions(entries(), limitBytes: CachePolicy.limitBytes(gigabytes: limitGigabytes)) {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    /// Deletes all tiles and map answers.
    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        for name in cachedFolders { try? FileManager.default.removeItem(at: folder(name)) }
    }
}
