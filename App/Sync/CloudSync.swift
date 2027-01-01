// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Observation
import SwiftData
import ErgoLabKit

/// Two-way sync between the device and the app folder in iCloud Drive.
///
/// Local first: `requestSync` always brings the local export folder (`LocalFiles`) up to date with the ride and
/// workout store, whether iCloud is switched on or not. Only then, if the user enabled the backup:
///  1. deletions are merged (`Deleted.json` on the device and in iCloud, see `Tombstone`);
///  2. files of deleted items are removed in iCloud, and the records of items deleted on another device here;
///  3. everything that is in iCloud but not on the device (and was not deleted) is restored into the app;
///  4. new and changed local files are uploaded.
/// Runs when the app opens, after a ride is saved or something is deleted, on "Back up now" and every 15 minutes.
/// What to do is decided by `CloudMergePlan` and `CloudSyncPlan` (ErgoLabKit, unit tested); this class does the I/O.
@MainActor
@Observable
final class CloudSync {
    enum Status: Equatable {
        case off
        case idle
        case syncing
        /// iCloud has not delivered some files yet; the sync repeats by itself.
        case waiting
        case done(Date, uploaded: Int, restored: Int, removed: Int)
        case unavailable
        case failed(String)
    }

    static let interval: Duration = .seconds(15 * 60)
    static let enabledKey = "cloudSyncEnabled"
    static let lastSyncKey = "cloudSyncLast"

    private(set) var status: Status
    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled { startPeriodic(); requestSync(force: true) } else { stopPeriodic(); status = .off }
        }
    }

    @ObservationIgnored private let container: ModelContainer
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var profileTask: Task<Void, Never>?
    @ObservationIgnored private var retries = 0
    @ObservationIgnored private var lastStart: Date = .distantPast
    @ObservationIgnored private var running = false
    /// Something was saved or deleted while a sync was running: it is repeated right after.
    @ObservationIgnored private var isStale = false

    init(container: ModelContainer) {
        self.container = container
        let on = UserDefaults.standard.bool(forKey: Self.enabledKey)
        isEnabled = on
        if on, let last = UserDefaults.standard.object(forKey: Self.lastSyncKey) as? Date {
            status = .done(last, uploaded: 0, restored: 0, removed: 0)
        } else {
            status = on ? .idle : .off
        }
        if on { startPeriodic() }
    }

    /// Updates the local files and, when enabled, syncs with iCloud. Calls within 30 s of each other are
    /// merged unless `force` is set (button, saved ride, deletion).
    func requestSync(force: Bool = false) {
        guard !running else { isStale = isStale || force; return }
        if !force, Date().timeIntervalSince(lastStart) < 30 { return }
        lastStart = Date()
        running = true

        let context = ModelContext(container)
        _ = LocalFiles.importInbox(context: context)            // finishes an interrupted restore first
        let profile = LocalFiles.profileFile(UserDefaults.standard.data(forKey: SettingsKey.profile) ?? Data())
        if isEnabled { status = .syncing }

        Task {
            defer { finished() }
            // The store is read and the files are written (and long rides encoded) off the main thread; the sync follows in the same task.
            let written = await Task.detached(priority: .utility) { [container] in Swift.Result { LocalFiles.write(try LocalFiles.snapshot(container: container, profile: profile)) } }.value
            guard case .success(let storeKeys) = written else {      // an unreadable store must never look like "all deleted"
                if isEnabled { status = .failed("The ride store could not be read") }
                return
            }
            guard isEnabled else { return }
            let outcome = await Task.detached(priority: .utility) {
                Self.sync(storeKeys: storeKeys)
            }.value
            guard isEnabled else { return }
            switch outcome {
            case .unavailable:
                status = .unavailable
            case .waiting:
                status = .waiting
                scheduleRetry()
            case .finished(let r):
                _ = LocalFiles.deleteRecords(keys: r.deleteStore, context: context)
                let imported = LocalFiles.importInbox(context: context)
                if r.failed > 0 {
                    let why = r.firstFailure.flatMap { SyncFailure.hint(for: $0) }
                    status = .failed("\(r.failed) file(s) could not be copied" + (why.map { ": \($0)" } ?? ""))
                } else {
                    let now = Date()
                    UserDefaults.standard.set(now, forKey: Self.lastSyncKey)
                    status = .done(now, uploaded: r.uploaded, restored: imported.rides + imported.workouts + imported.overrides + imported.courses,
                                   removed: r.removedRemote)
                }
                if r.pending > 0 { status = .waiting; scheduleRetry() } else { retries = 0 }
            }
        }
    }

    private func finished() {
        running = false
        guard isStale else { return }
        isStale = false
        requestSync(force: true)
    }

    /// iCloud downloads files in its own time; try again soon (at most 10 times in a row).
    private func scheduleRetry() {
        guard retries < 10 else { return }
        retries += 1
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { self?.requestSync(force: true) }
        }
    }

    /// The profile was edited: stamp the change and sync it to iCloud a moment later (edits come in bursts).
    func profileChanged() {
        ProfileStamp.noteChange()
        guard isEnabled else { return }
        profileTask?.cancel()
        profileTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.requestSync(force: true) }
        }
    }

    private func startPeriodic() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.interval)
                if Task.isCancelled { break }
                self?.requestSync()
            }
        }
    }

    private func stopPeriodic() {
        loop?.cancel(); loop = nil
        retry?.cancel(); retry = nil
        profileTask?.cancel(); profileTask = nil
    }

    // MARK: The sync itself (off the main thread)

    struct Result: Sendable {
        var uploaded = 0
        var failed = 0
        var firstFailure: Error?              // the first error behind `failed`, for the status text
        var pending = 0                       // restores waiting for iCloud to download the file
        var removedRemote = 0
        var deleteStore: Set<String> = []     // records to delete here: deleted on another device
    }

    enum Outcome: Sendable {
        case unavailable
        case waiting
        case finished(Result)
    }

    private struct RemoteFile {
        let path: String                      // the real name, e.g. Rides/a.json
        let actualPath: String                // what is on disk: the same, or the hidden ".a.json.icloud" placeholder
        let entry: SyncEntry
        var isPlaceholder: Bool { path != actualPath }
    }

    /// Resolving the iCloud container can block for a moment, so this never runs on the main thread.
    nonisolated private static func sync(storeKeys: Set<String>) -> Outcome {
        let fm = FileManager.default
        guard let container = fm.url(forUbiquityContainerIdentifier: nil) else { return .unavailable }
        let destination = container.appendingPathComponent("Documents", isDirectory: true)   // shown in the Files app
        Log.attempt { try fm.createDirectory(at: destination, withIntermediateDirectories: true) }
        var result = Result()

        // 1. Deletions from both sides, merged. Without the iCloud list of deletions nothing is decided.
        var remote = listRemote(destination)
        if let t = remote.first(where: { $0.path == "Deleted.json" }), t.isPlaceholder {
            Log.attempt { try fm.startDownloadingUbiquitousItem(at: destination.appendingPathComponent("Deleted.json")) }
            return .waiting
        }
        var remoteTombstones: [Tombstone] = []
        if let data = coordinatedRead(destination.appendingPathComponent("Deleted.json")),
           let list = try? LocalFiles.decoder().decode([Tombstone].self, from: data) {
            remoteTombstones = list
        }
        let tombstones = Tombstone.merged(LocalFiles.tombstones, remoteTombstones)
        LocalFiles.tombstones = tombstones

        // 2. What has to happen to which item.
        let localPaths = LocalFiles.entries(in: LocalFiles.root).map(\.path)
        let plan = CloudMergePlan.plan(store: storeKeys,
                                       local: CloudMergePlan.keys(inPaths: localPaths),
                                       remote: CloudMergePlan.keys(inPaths: remote.map(\.path)),
                                       tombstones: Set(tombstones.map(\.key)))
        result.deleteStore = plan.deleteStore

        for file in remote {
            guard let k = CloudMergePlan.key(forPath: file.path), plan.deleteRemote.contains(k) else { continue }
            coordinatedDelete(destination.appendingPathComponent(file.actualPath))
        }
        result.removedRemote = plan.deleteRemote.count
        for path in localPaths {
            if let k = CloudMergePlan.key(forPath: path), plan.deleteLocal.contains(k) {
                Log.attempt { try fm.removeItem(at: LocalFiles.root.appendingPathComponent(path)) }
            }
        }

        // 3. Restore: copy into the inbox; the app imports it (records first, then the files move into place).
        remote = listRemote(destination)
        let byPath = Dictionary(remote.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        func fetch(_ path: String) -> Bool {
            guard let file = byPath[path] else { return false }
            if file.isPlaceholder {
                Log.attempt { try fm.startDownloadingUbiquitousItem(at: destination.appendingPathComponent(path)) }
                result.pending += 1
                return false
            }
            let target = LocalFiles.inbox.appendingPathComponent(path)
            Log.attempt { try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true) }
            Log.attempt { try fm.removeItem(at: target) }
            if let failure = coordinatedCopy(from: destination.appendingPathComponent(path), to: target) {
                result.failed += 1
                result.firstFailure = result.firstFailure ?? failure
                return false
            }
            Log.attempt { try fm.setAttributes([.modificationDate: file.entry.modified], ofItemAtPath: target.path) }
            return true
        }
        for key in plan.restore.sorted() where byPath[key + ".json"] != nil {
            if fetch(key + ".json"), byPath[key + ".fit"] != nil { _ = fetch(key + ".fit") }
        }

        // The profile: the newer copy wins. Downloaded into the inbox here (the app applies it); uploaded in step 4.
        var uploadProfile = false
        if let remoteProfile = byPath["profile.json"] {
            if remoteProfile.isPlaceholder {
                Log.attempt { try fm.startDownloadingUbiquitousItem(at: destination.appendingPathComponent("profile.json")) }
                result.pending += 1                                      // decided on the next round
            } else {
                let remoteFile = coordinatedRead(destination.appendingPathComponent("profile.json"))
                    .flatMap { ProfileSyncPlan.decode($0, modified: remoteProfile.entry.modified, decoder: LocalFiles.decoder()) }
                let localURL = LocalFiles.root.appendingPathComponent("profile.json")
                let localFile = (try? Data(contentsOf: localURL)).flatMap {
                    ProfileSyncPlan.decode($0, modified: Date(), decoder: LocalFiles.decoder())
                }
                switch ProfileSyncPlan.decide(local: localFile?.updatedAt, remote: remoteFile?.updatedAt) {
                case .download: _ = fetch("profile.json")
                case .upload: uploadProfile = true
                case .none: break
                }
            }
        } else {
            uploadProfile = true                                         // first device: nothing in iCloud yet
        }

        // 4. Upload what is new or changed on the device.
        let local = LocalFiles.entries(in: LocalFiles.root)
        let current = listRemote(destination)
        let placeholders = Set(current.filter(\.isPlaceholder).map(\.path))   // exist in iCloud, not downloaded: leave alone
        let upload = CloudSyncPlan.filesToUpload(local: local, remote: current.filter { !$0.isPlaceholder }.map(\.entry))
            .filter { !placeholders.contains($0.path) && $0.path != "profile.json" }      // the profile is decided above
            + (uploadProfile ? local.filter { $0.path == "profile.json" } : [])
        for file in upload {
            let source = LocalFiles.root.appendingPathComponent(file.path)
            let target = destination.appendingPathComponent(file.path)
            Log.attempt { try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true) }
            if let failure = coordinatedReplace(target, with: source, modified: file.modified) {
                result.failed += 1
                result.firstFailure = result.firstFailure ?? failure
            } else {
                result.uploaded += 1
            }
        }
        return .finished(result)
    }

    /// The iCloud folder, with ".name.icloud" placeholders (files not downloaded on this device) mapped to
    /// their real names.
    nonisolated private static func listRemote(_ destination: URL) -> [RemoteFile] {
        LocalFiles.entries(in: destination).map { entry in
            let name = (entry.path as NSString).lastPathComponent
            guard name.hasPrefix("."), name.hasSuffix(".icloud") else {
                return RemoteFile(path: entry.path, actualPath: entry.path, entry: entry)
            }
            let folder = (entry.path as NSString).deletingLastPathComponent
            let real = String(name.dropFirst().dropLast(".icloud".count))
            let realPath = folder.isEmpty ? real : folder + "/" + real
            return RemoteFile(path: realPath, actualPath: entry.path, entry: SyncEntry(path: realPath, size: entry.size, modified: entry.modified))
        }
    }

    nonisolated private static func coordinatedRead(_ url: URL) -> Data? {
        var data: Data?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { data = try? Data(contentsOf: $0) }
        return data
    }

    /// Copies a file out of iCloud; returns `nil` when it worked, otherwise the error.
    nonisolated private static func coordinatedCopy(from source: URL, to target: URL) -> Error? {
        var failure: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
            do { try FileManager.default.copyItem(at: url, to: target) } catch { failure = error }
        }
        return failure ?? coordinationError
    }

    nonisolated private static func coordinatedDelete(_ url: URL) {
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) { try? FileManager.default.removeItem(at: $0) }
    }

    /// Replaces `target` by a copy of `source` that keeps the local modification date, so the next comparison
    /// sees both as equal. The copy is made first and swapped in with `replaceItemAt`, so a failed copy (no space)
    /// leaves the old file in iCloud untouched. Returns `nil` when it worked, otherwise the error.
    nonisolated private static func coordinatedReplace(_ target: URL, with source: URL, modified: Date) -> Error? {
        let fm = FileManager.default
        var failure: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { url in
            do {
                let staged = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + source.lastPathComponent)
                try fm.copyItem(at: source, to: staged)
                defer { try? fm.removeItem(at: staged) }
                if fm.fileExists(atPath: url.path) {
                    _ = try fm.replaceItemAt(url, withItemAt: staged)
                } else {
                    try fm.copyItem(at: staged, to: url)
                }
                Log.attempt { try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
            } catch {
                failure = error
                Log.files.error("upload of \(target.lastPathComponent, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        return failure ?? coordinationError
    }
}
