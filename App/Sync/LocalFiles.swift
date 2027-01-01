// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import SwiftData
import ErgoLabKit

/// The files of the app that live on the device first: every saved ride as a FIT file plus a JSON file with
/// the full data (used for restoring), every custom workout and the profile as JSON. The folder is the source
/// for the iCloud sync (`CloudSync`).
///
///     Application Support/ErgoLab/Files/
///         Rides/2026-11-25_1308_Morning-Ride.fit      export for Strava, Garmin, ...
///         Rides/2026-11-25_1308_Morning-Ride.json     everything needed to restore the ride
///         Workouts/<uid>.json
///         Overrides/<uid>.json                        the rider's changes to a built-in workout
///         Courses/<uid>.json                          a course: route with heights, legs, settings
///         profile.json
///         Deleted.json                                keys of deleted rides and workouts (tombstones)
///     Application Support/ErgoLab/Inbox/                files restored from iCloud, waiting to be imported
///
/// The SwiftData store is the master copy. A file here without a record in the store belongs to something the
/// user deleted: it is removed and remembered in `Deleted.json`, which is how the deletion reaches iCloud
/// and other devices.
enum LocalFiles {
    static var base: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ErgoLab", isDirectory: true)
    }
    static var root: URL { base.appendingPathComponent("Files", isDirectory: true) }
    static var inbox: URL { base.appendingPathComponent("Inbox", isDirectory: true) }

    // MARK: File formats

    struct WorkoutFile: Codable, Sendable {
        var uid: String
        var title: String
        var createdAt: Date
        var items: [WorkoutItem]
        /// Absent in files written before treadmills existed (= cycling).
        var sport: Sport?
    }

    struct OverrideFile: Codable, Sendable {
        var uid: String
        var workoutID: String
        var title: String
        var updatedAt: Date
        var items: [WorkoutItem]
    }

    struct CourseFile: Codable, Sendable {
        var uid: String
        var title: String
        var createdAt: Date
        var sport: Sport
        var points: [GeoPoint]
        var legStarts: [Int]?
        var settings: CourseSettings?
    }

    /// Lossless copy of a ride (the FIT file cannot be read back).
    struct RideFile: Codable {
        var version = 1
        var start: Date
        var workoutTitle: String
        var ftp: Int
        var calories: Int
        var samples: [RideSample]
        /// Absent in files written before treadmills existed (= cycling).
        var sport: Sport?
        var thresholdSpeedKmh: Double?
    }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    // MARK: Keys

    static func key(for ride: RideRecord) -> String {
        "Rides/" + CloudSyncPlan.rideBaseName(start: ride.start, title: ride.workoutTitle)
    }

    static func key(for workout: CustomWorkout) -> String { "Workouts/" + workout.uid }
    static func key(for changes: BuiltInOverride) -> String { "Overrides/" + changes.uid }
    static func key(for course: CustomCourse) -> String { "Courses/" + course.uid }

    // MARK: Tombstones

    static var tombstones: [Tombstone] {
        get {
            guard let data = try? Data(contentsOf: root.appendingPathComponent("Deleted.json")) else { return [] }
            return (try? decoder().decode([Tombstone].self, from: data)) ?? []
        }
        set {
            guard let data = try? encoder().encode(newValue) else { return }
            Log.attempt { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
            writeIfChanged(data, to: root.appendingPathComponent("Deleted.json"))
        }
    }

    // MARK: Writing the export

    /// What `write` needs, taken from the store. Only value types: nothing here touches SwiftData.
    struct ExportSnapshot: Sendable {
        struct RideItem: Sendable {
            var key: String
            var start: Date
            var workoutTitle: String
            var ftp: Int
            var calories: Int
            var sport: Sport
            var thresholdSpeedKmh: Double?
            var samplesData: Data
            var needsFit: Bool
            var needsJSON: Bool
        }
        /// Rides whose files are missing (the others need nothing).
        var rides: [RideItem] = []
        var workouts: [(key: String, file: WorkoutFile)] = []
        var overrides: [(key: String, file: OverrideFile)] = []
        var courses: [(key: String, file: CourseFile)] = []
        var profile: ProfileFile?
        /// Keys of everything in the store.
        var storeKeys = Set<String>()
    }

    /// Reads the store into an `ExportSnapshot`, with a context of its own and off the main thread: with many rides it takes a while, and the sync every
    /// 15 minutes also comes during a ride. Throws when the store cannot be read, so that an unreadable store never looks like "everything deleted".
    /// `profile`: `profileFile` of the main actor.
    static func snapshot(container: ModelContainer, profile: ProfileFile?) throws -> ExportSnapshot {
        let context = ModelContext(container)
        let fm = FileManager.default
        let rideRecords = try context.fetch(FetchDescriptor<RideRecord>())
        let workoutRecords = try context.fetch(FetchDescriptor<CustomWorkout>())
        let overrideRecords = try context.fetch(FetchDescriptor<BuiltInOverride>())
        let courseRecords = try context.fetch(FetchDescriptor<CustomCourse>())
        var snap = ExportSnapshot()

        for ride in rideRecords {
            let k = key(for: ride)
            snap.storeKeys.insert(k)
            let needsFit = !fm.fileExists(atPath: root.appendingPathComponent(k + ".fit").path)
            let needsJSON = !fm.fileExists(atPath: root.appendingPathComponent(k + ".json").path)
            guard needsFit || needsJSON else { continue }
            snap.rides.append(.init(key: k, start: ride.start, workoutTitle: ride.workoutTitle, ftp: ride.ftpAtRide,
                                    calories: ride.calories, sport: ride.sport,
                                    thresholdSpeedKmh: ride.thresholdSpeedAtRide, samplesData: ride.samplesData,
                                    needsFit: needsFit, needsJSON: needsJSON))
        }
        for w in workoutRecords {
            let k = key(for: w)
            snap.storeKeys.insert(k)
            snap.workouts.append((k, WorkoutFile(uid: w.uid, title: w.title, createdAt: w.createdAt, items: w.items, sport: w.sport)))
        }
        for o in overrideRecords {
            let k = key(for: o)
            snap.storeKeys.insert(k)
            snap.overrides.append((k, OverrideFile(uid: o.uid, workoutID: o.workoutID, title: o.title, updatedAt: o.updatedAt, items: o.items)))
        }
        for c in courseRecords {
            let k = key(for: c)
            snap.storeKeys.insert(k)
            snap.courses.append((k, CourseFile(uid: c.uid, title: c.title, createdAt: c.createdAt, sport: c.sport,
                                               points: c.points, legStarts: c.legStarts, settings: c.settings)))
        }
        snap.profile = profile
        return snap
    }

    /// The profile as a file, with the time of its last change.
    @MainActor
    static func profileFile(_ profile: Data) -> ProfileFile? {
        guard !profile.isEmpty, let stamp = ProfileStamp.noteChange() else { return nil }
        return ProfileFile(profile: UserProfile.load(from: profile), updatedAt: stamp)
    }

    /// Brings the folder up to date with the snapshot: writes missing ride files, changed workout files and the
    /// profile, then removes the files of deleted items and remembers them as deleted. Runs off the main thread
    /// (decoding and encoding the samples of a long ride takes a while). Returns the keys of everything in the store.
    static func write(_ snap: ExportSnapshot) -> Set<String> {
        let fm = FileManager.default
        let rides = root.appendingPathComponent("Rides", isDirectory: true)
        let workouts = root.appendingPathComponent("Workouts", isDirectory: true)
        let overrideFolder = root.appendingPathComponent("Overrides", isDirectory: true)
        let courseFolder = root.appendingPathComponent("Courses", isDirectory: true)
        for folder in [rides, workouts, overrideFolder, courseFolder] {
            Log.attempt { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        }

        for ride in snap.rides {
            let samples = SampleCodec.decode(ride.samplesData)
            if ride.needsFit {
                let recording = RideRecording(start: ride.start, samples: samples, calories: ride.calories, sport: ride.sport)
                FitEncoder.encode(recording).writeLogged(to: root.appendingPathComponent(ride.key + ".fit"))
            }
            if ride.needsJSON {
                let file = RideFile(start: ride.start, workoutTitle: ride.workoutTitle, ftp: ride.ftp,
                                    calories: ride.calories, samples: samples,
                                    sport: ride.sport, thresholdSpeedKmh: ride.thresholdSpeedKmh)
                if let data = try? encoder().encode(file) { data.writeLogged(to: root.appendingPathComponent(ride.key + ".json")) }
            }
        }
        for item in snap.workouts {
            if let data = try? encoder().encode(item.file) { writeIfChanged(data, to: root.appendingPathComponent(item.key + ".json")) }
        }
        for item in snap.overrides {
            if let data = try? encoder().encode(item.file) { writeIfChanged(data, to: root.appendingPathComponent(item.key + ".json")) }
        }
        for item in snap.courses {
            if let data = try? encoder().encode(item.file) { writeIfChanged(data, to: root.appendingPathComponent(item.key + ".json")) }
        }
        if let profile = snap.profile, let data = try? encoder().encode(profile) {
            writeIfChanged(data, to: root.appendingPathComponent("profile.json"))
        }

        removeDeletedItems(storeKeys: snap.storeKeys)
        return snap.storeKeys
    }

    /// Files whose item is no longer in the store: delete them and remember the deletion.
    private static func removeDeletedItems(storeKeys: Set<String>) {
        let fm = FileManager.default
        let localPaths = entries(in: root).map(\.path)
        let orphans = CloudMergePlan.deletedLocally(store: storeKeys, local: CloudMergePlan.keys(inPaths: localPaths))
        guard !orphans.isEmpty else { return }
        let now = Date()
        tombstones = Tombstone.merged(tombstones, orphans.map { Tombstone(key: $0, deleted: now) })
        for path in localPaths {
            if let k = CloudMergePlan.key(forPath: path), orphans.contains(k) {
                Log.attempt { try fm.removeItem(at: root.appendingPathComponent(path)) }
            }
        }
    }

    // MARK: Importing restored files

    struct ImportResult {
        var rides = 0
        var workouts = 0
        var overrides = 0
        var courses = 0
        var profileRestored = false
    }

    /// Imports what the sync copied from iCloud into the inbox, then moves the files into the export folder.
    /// Files are moved only after the records are saved, so an interrupted import is simply repeated.
    @MainActor
    static func importInbox(context: ModelContext) -> ImportResult {
        let fm = FileManager.default
        var result = ImportResult()
        let paths = entries(in: inbox).map(\.path)
        guard !paths.isEmpty else { return result }

        let existingRides = Set((context.fetchLogged(FetchDescriptor<RideRecord>())).map { key(for: $0) })
        let existingWorkouts = Set((context.fetchLogged(FetchDescriptor<CustomWorkout>())).map(\.uid))
        let existingCourses = Set((context.fetchLogged(FetchDescriptor<CustomCourse>())).map(\.uid))
        var imported: [String] = []                            // inbox paths to move after the save

        for path in paths.sorted() where path.hasSuffix(".json") {
            let url = inbox.appendingPathComponent(path)
            guard let data = try? Data(contentsOf: url) else { continue }
            if path.hasPrefix("Rides/") {
                guard let file = try? decoder().decode(RideFile.self, from: data) else { Log.files.error("unreadable file removed: \(url.lastPathComponent, privacy: .public)"); Log.attempt { try fm.removeItem(at: url) }; continue }
                let k = "Rides/" + CloudSyncPlan.rideBaseName(start: file.start, title: file.workoutTitle)
                if !existingRides.contains(k) {
                    let sport = file.sport ?? .cycling
                    let recording = RideRecording(start: file.start, samples: file.samples, calories: file.calories, sport: sport)
                    context.insert(RideRecord(stats: RideStats.from(recording: recording, ftp: file.ftp,
                                                                    thresholdSpeedKmh: file.thresholdSpeedKmh),
                                              workoutTitle: file.workoutTitle, ftp: file.ftp, samples: file.samples,
                                              sport: sport, thresholdSpeedKmh: file.thresholdSpeedKmh ?? 0))
                    result.rides += 1
                }
                imported.append(path)
            } else if path.hasPrefix("Workouts/") {
                guard let file = try? decoder().decode(WorkoutFile.self, from: data) else { Log.files.error("unreadable file removed: \(url.lastPathComponent, privacy: .public)"); Log.attempt { try fm.removeItem(at: url) }; continue }
                if !existingWorkouts.contains(file.uid) {
                    let w = CustomWorkout(title: file.title, segments: WorkoutItem.flatten(file.items), items: file.items,
                                          sport: file.sport ?? .cycling)
                    w.uid = file.uid
                    w.createdAt = file.createdAt
                    context.insert(w)
                    result.workouts += 1
                }
                imported.append(path)
            } else if path.hasPrefix("Overrides/") {
                guard let file = try? decoder().decode(OverrideFile.self, from: data) else { Log.files.error("unreadable file removed: \(url.lastPathComponent, privacy: .public)"); Log.attempt { try fm.removeItem(at: url) }; continue }
                let sameWorkout = (context.fetchLogged(FetchDescriptor<BuiltInOverride>())).first { $0.workoutID == file.workoutID }
                if let current = sameWorkout {
                    // Two changed versions of one workout (edited on two devices): the newer one wins. The
                    // loser's files then belong to no record and are removed as a deletion.
                    if file.updatedAt > current.updatedAt {
                        current.uid = file.uid
                        current.title = file.title
                        current.items = file.items
                        current.updatedAt = file.updatedAt
                        result.overrides += 1
                    }
                } else {
                    let o = BuiltInOverride(workoutID: file.workoutID, title: file.title, items: file.items)
                    o.uid = file.uid
                    o.updatedAt = file.updatedAt
                    context.insert(o)
                    result.overrides += 1
                }
                imported.append(path)
            } else if path.hasPrefix("Courses/") {
                guard let file = try? decoder().decode(CourseFile.self, from: data) else { Log.files.error("unreadable file removed: \(url.lastPathComponent, privacy: .public)"); Log.attempt { try fm.removeItem(at: url) }; continue }
                if !existingCourses.contains(file.uid) {
                    let c = CustomCourse(title: file.title, sport: file.sport, points: file.points, legStarts: file.legStarts)
                    c.uid = file.uid
                    c.createdAt = file.createdAt
                    if let settings = file.settings { c.settings = settings }
                    context.insert(c)
                    result.courses += 1
                }
                imported.append(path)
            } else if path == "profile.json" {
                // The profile of another device replaces this one only when it is newer.
                let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date ?? Date()
                if let file = ProfileSyncPlan.decode(data, modified: modified, decoder: decoder()),
                   ProfileSyncPlan.decide(local: ProfileStamp.noteChange(), remote: file.updatedAt) == .download {
                    ProfileStamp.adopt(file)
                    ProfileStore.shared.reload()          // the store holds the profile; tell it the saved one changed
                    result.profileRestored = true
                }
                Log.attempt { try fm.removeItem(at: url) }
            }
        }

        guard context.saveLogged() || (result.rides == 0 && result.workouts == 0 && result.overrides == 0 && result.courses == 0) else { return ImportResult() }
        for path in paths {                                     // json and fit files of the imported items
            guard let k = CloudMergePlan.key(forPath: path), imported.contains(where: { CloudMergePlan.key(forPath: $0) == k }) else { continue }
            let target = root.appendingPathComponent(path)
            Log.attempt { try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true) }
            Log.attempt { try fm.removeItem(at: target) }
            Log.attempt { try fm.moveItem(at: inbox.appendingPathComponent(path), to: target) }
        }
        return result
    }

    /// Removes the records of items that were deleted on another device (and their files).
    @MainActor
    static func deleteRecords(keys: Set<String>, context: ModelContext) -> Int {
        guard !keys.isEmpty else { return 0 }
        var count = 0
        for ride in context.fetchLogged(FetchDescriptor<RideRecord>()) where keys.contains(key(for: ride)) {
            context.delete(ride); count += 1
        }
        for w in context.fetchLogged(FetchDescriptor<CustomWorkout>()) where keys.contains(key(for: w)) {
            context.delete(w); count += 1
        }
        for o in context.fetchLogged(FetchDescriptor<BuiltInOverride>()) where keys.contains(key(for: o)) {
            context.delete(o); count += 1
        }
        for c in context.fetchLogged(FetchDescriptor<CustomCourse>()) where keys.contains(key(for: c)) {
            context.delete(c); count += 1
        }
        context.saveLogged()
        return count
    }

    // MARK: Helpers

    static func writeIfChanged(_ data: Data, to url: URL) {
        if let old = try? Data(contentsOf: url), old == data { return }
        data.writeLogged(to: url)
    }

    /// All files below `folder` with size and modification date, paths relative to `folder`.
    static func entries(in folder: URL) -> [SyncEntry] {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]) else { return [] }
        var result: [SyncEntry] = []
        let prefix = folder.standardizedFileURL.path + "/"
        for case let url as URL in walker {
            guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  v.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { continue }
            result.append(SyncEntry(path: String(path.dropFirst(prefix.count)),
                                    size: v.fileSize ?? 0, modified: v.contentModificationDate ?? .distantPast))
        }
        return result
    }
}
