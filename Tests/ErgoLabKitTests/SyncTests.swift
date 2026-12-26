// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
@testable import ErgoLabKit

@Suite struct CloudSyncPlanTests {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func uploadsMissingChangedAndNewerFilesOnly() {
        let local = [
            SyncEntry(path: "Rides/a.fit", size: 100, modified: t0),                         // same in iCloud
            SyncEntry(path: "Rides/b.fit", size: 100, modified: t0),                         // missing in iCloud
            SyncEntry(path: "Workouts/c.json", size: 50, modified: t0),                      // other size
            SyncEntry(path: "profile.json", size: 30, modified: t0.addingTimeInterval(60)),  // newer
            SyncEntry(path: "Workouts/d.json", size: 40, modified: t0),                      // iCloud copy is newer
        ]
        let remote = [
            SyncEntry(path: "Rides/a.fit", size: 100, modified: t0.addingTimeInterval(1)),
            SyncEntry(path: "Workouts/c.json", size: 49, modified: t0),
            SyncEntry(path: "profile.json", size: 30, modified: t0),
            SyncEntry(path: "Workouts/d.json", size: 40, modified: t0.addingTimeInterval(500)),
            SyncEntry(path: "Rides/old.fit", size: 10, modified: t0),                        // deleted locally: kept
        ]
        let paths = CloudSyncPlan.filesToUpload(local: local, remote: remote).map(\.path)
        #expect(paths == ["Rides/b.fit", "Workouts/c.json", "profile.json"])
    }

    @Test func emptyRemoteUploadsEverything() {
        let local = [SyncEntry(path: "z", size: 1, modified: t0), SyncEntry(path: "a", size: 1, modified: t0)]
        #expect(CloudSyncPlan.filesToUpload(local: local, remote: []).map(\.path) == ["a", "z"])
        #expect(CloudSyncPlan.filesToUpload(local: [], remote: local).isEmpty)
    }

    @Test func fileNames() {
        let utc = TimeZone(identifier: "UTC")!
        let d = Date(timeIntervalSince1970: 1_764_076_080)   // 2025-11-25 13:08 UTC
        #expect(CloudSyncPlan.rideFileName(start: d, title: "Morning Ride", timeZone: utc) == "2025-11-25_1308_Morning-Ride.fit")
        #expect(CloudSyncPlan.slug("  30-min / Fat Burning!! ") == "30-min-Fat-Burning")
        #expect(CloudSyncPlan.slug("???") == "Ride")
    }
}

@Suite struct CloudMergePlanTests {
    @Test func deletedEverywhereAndRestoredOnlyWhatIsMissing() {
        let plan = CloudMergePlan.plan(
            store: ["Rides/a", "Rides/b", "Workouts/w1"],
            local: ["Rides/a", "Rides/b", "Workouts/w1"],
            remote: ["Rides/a", "Rides/c", "Rides/d", "Workouts/w2"],
            tombstones: ["Rides/b", "Rides/d"])
        #expect(plan.deleteStore == ["Rides/b"])          // deleted on another device
        #expect(plan.deleteLocal == ["Rides/b"])
        #expect(plan.deleteRemote == ["Rides/d"])
        #expect(plan.restore == ["Rides/c", "Workouts/w2"])  // missing here, never deleted
    }

    @Test func freshDeviceRestoresEverythingNotDeleted() {
        let plan = CloudMergePlan.plan(store: [], local: [], remote: ["Rides/a", "Rides/b"], tombstones: ["Rides/b"])
        #expect(plan.restore == ["Rides/a"])
        #expect(plan.deleteRemote == ["Rides/b"])
    }

    @Test func filesWithoutRecordAreLocalDeletions() {
        #expect(CloudMergePlan.deletedLocally(store: ["Rides/a"], local: ["Rides/a", "Rides/x"]) == ["Rides/x"])
    }

    @Test func keysAndTombstones() {
        #expect(CloudMergePlan.key(forPath: "Rides/2026-11-25_1308_X.fit") == "Rides/2026-11-25_1308_X")
        #expect(CloudMergePlan.key(forPath: "Workouts/abc.json") == "Workouts/abc")
        #expect(CloudMergePlan.key(forPath: "Courses/abc.json") == "Courses/abc")
        #expect(CloudMergePlan.key(forPath: "Overrides/3F2A-91.json") == "Overrides/3F2A-91")
        #expect(CloudMergePlan.key(forPath: "profile.json") == nil)
        #expect(CloudMergePlan.key(forPath: "Deleted.json") == nil)
        let t0 = Date(timeIntervalSince1970: 1000)
        let merged = Tombstone.merged([Tombstone(key: "b", deleted: t0), Tombstone(key: "a", deleted: t0)],
                                      [Tombstone(key: "b", deleted: t0.addingTimeInterval(5))])
        #expect(merged.map(\.key) == ["a", "b"])
        #expect(merged[1].deleted == t0.addingTimeInterval(5))
    }
}

@Suite struct ProfileSyncTests {
    private let t0 = TestData.start

    @Test func newerCopyWins() {
        #expect(ProfileSyncPlan.decide(local: t0, remote: t0.addingTimeInterval(60)) == .download)
        #expect(ProfileSyncPlan.decide(local: t0.addingTimeInterval(60), remote: t0) == .upload)
        #expect(ProfileSyncPlan.decide(local: t0, remote: t0.addingTimeInterval(1)) == .none)     // inside the tolerance
        #expect(ProfileSyncPlan.decide(local: t0, remote: t0) == .none)
    }

    @Test func missingCopyLoses() {
        #expect(ProfileSyncPlan.decide(local: t0, remote: nil) == .upload)
        #expect(ProfileSyncPlan.decide(local: nil, remote: t0) == .download)
        #expect(ProfileSyncPlan.decide(local: nil, remote: nil) == .none)
    }

    @Test func fileRoundTripAndLegacyFile() throws {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        var profile = UserProfile(name: "Christian", weightKg: 80, heightCm: 182, ftp: 230, favorites: ["run.easy45"], thresholdSpeedKmh: 11)
        profile.ftp = 235
        let stamp = ProfileSyncPlan.stamp(t0.addingTimeInterval(0.7))
        let data = try encoder.encode(ProfileFile(profile: profile, updatedAt: stamp))
        let back = try #require(ProfileSyncPlan.decode(data, modified: .distantPast, decoder: decoder))
        #expect(back.profile == profile && back.updatedAt == stamp)

        // a file from before the profile was synced both ways is the plain profile; its time is the file date
        let legacy = try encoder.encode(profile)
        let old = try #require(ProfileSyncPlan.decode(legacy, modified: t0, decoder: decoder))
        #expect(old.profile == profile && old.updatedAt == t0)
        #expect(ProfileSyncPlan.decode(Data("[1,2]".utf8), modified: t0, decoder: decoder) == nil)
        #expect(ProfileSyncPlan.decode(Data("nonsense".utf8), modified: t0, decoder: decoder) == nil)
    }

    @Test func stampsAreWholeSeconds() {
        #expect(ProfileSyncPlan.stamp(Date(timeIntervalSince1970: 100.9)) == Date(timeIntervalSince1970: 100))
    }
}

@Suite struct SyncFailureTests {
    @Test func fullDiskAndQuotaGetAnActionableHint() {
        #expect(SyncFailure.hint(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)?.contains("free space") == true)
        #expect(SyncFailure.hint(domain: NSCocoaErrorDomain, code: NSUbiquitousFileNotUploadedDueToQuotaError)?.contains("iCloud") == true)
    }

    @Test func unknownErrorsGetNoHint() {
        #expect(SyncFailure.hint(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError) == nil)
        #expect(SyncFailure.hint(domain: "SomethingElse", code: NSFileWriteOutOfSpaceError) == nil)
        #expect(SyncFailure.hint(for: NSError(domain: NSPOSIXErrorDomain, code: 28)) == nil)
    }
}

@MainActor
@Suite struct ProfileStoreTests {
    private func defaults() -> UserDefaults {
        let name = "ProfileStoreTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func startsWithTheDefaultsWhenNothingIsSaved() {
        let store = ProfileStore(defaults: defaults())
        #expect(store.profile == UserProfile())
    }

    @Test func changesAreWrittenThroughAtOnce() {
        let d = defaults()
        let store = ProfileStore(defaults: d)
        store.update { $0.ftp = 233 }
        #expect(store.profile.ftp == 233)
        #expect(UserProfile.load(from: d.data(forKey: "profile")).ftp == 233)
        // a second store on the same defaults sees it
        #expect(ProfileStore(defaults: d).profile.ftp == 233)
    }

    @Test func reloadPicksUpAWriteBehindTheStoresBack() {
        let d = defaults()
        let store = ProfileStore(defaults: d)
        var other = UserProfile()
        other.ftp = 180
        d.set(other.encoded(), forKey: "profile")             // what the sync does when it adopts a profile
        #expect(store.profile.ftp != 180)
        store.reload()
        #expect(store.profile.ftp == 180)
    }

    @Test func settingTheSameProfileWritesNothing() {
        let d = defaults()
        let store = ProfileStore(defaults: d)
        store.update { $0.ftp = 150 }
        let saved = d.data(forKey: "profile")
        store.set(store.profile)
        #expect(d.data(forKey: "profile") == saved)
    }
}
