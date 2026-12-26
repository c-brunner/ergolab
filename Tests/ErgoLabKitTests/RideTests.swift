// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
@testable import ErgoLabKit

@Suite struct RideClockTests {
    @Test func lateTicksStillRecordEverySecond() {
        // 30 minutes of ticks that are each 1.04 s apart: counting ticks would give 1730 samples.
        var clock = RideClock()
        var samples = 0
        for _ in 0..<1731 { samples += clock.advance(by: 1.04) }
        #expect(samples == Int(1731 * 1.04))
        #expect(samples == clock.recorded)
    }

    @Test func stalledTickRecordsTheMissedSeconds() {
        var clock = RideClock()
        #expect(clock.advance(by: 1.0) == 1)
        #expect(clock.advance(by: 61.3) == 61)          // screen locked for a minute
        #expect(clock.recorded == 62)
    }

    @Test func partialSecondsCarryOverAPause() {
        var clock = RideClock()
        #expect(clock.advance(by: 0.6) == 0)            // pause pressed 0.6 s after the last tick
        #expect(clock.advance(by: 0.6) == 1)            // after resuming, the rest completes the second
        #expect(clock.activeSeconds == 1.2)
        #expect(clock.advance(by: -5) == 0)             // never goes backwards
    }
}

@Suite struct UpcomingSegmentTests {
    private func engine() -> WorkoutEngine {
        let w = Workout(id: "u", title: "u", summary: "", goal: .endurance, difficulty: 1, segments: [
            Segment(duration: 60, startIntensity: 55),
            Segment(duration: 60, startIntensity: 55),        // same target: no message
            Segment(duration: 30, startIntensity: 100),
        ])
        return WorkoutEngine(workout: w, ftp: 200)
    }

    @Test func appearsFiveSecondsBeforeAChangeAndGoesWhenItStarts() {
        var e = engine()
        e.advance(by: 114)                                        // 6 s before the 100 % segment
        #expect(e.upcoming() == nil)
        e.advance(by: 1.5)                                        // 4.5 s before
        let u = e.upcoming()
        #expect(u?.targetWatts == 200)
        #expect(u?.zone == .threshold)
        #expect(abs((u?.startsIn ?? 0) - 4.5) < 0.001)
        e.advance(by: 4.5)                                        // the segment begins
        #expect(e.upcoming() == nil)
    }

    @Test func noMessageForAnIdenticalTargetOrAtTheEnd() {
        var e = engine()
        e.advance(by: 57)                                         // 3 s before a segment with the same 110 W
        #expect(e.upcoming() == nil)
        e.advance(by: 70)                                         // inside the last segment
        #expect(e.upcoming() == nil)
        e.advance(by: 100)
        #expect(e.upcoming() == nil)                              // finished
    }
}

// MARK: - Ride import (FIT / TCX -> workout)

@Suite struct RideImportTests {
    private func recording(_ powers: [Int?]) -> RideRecording {
        RideRecording(start: Date(timeIntervalSince1970: 1_800_000_000),
                      samples: powers.map { RideSample(power: $0, cadence: 80, speedKmh: 25, distanceMeters: nil, heartRate: 130) },
                      calories: 100)
    }

    @Test func fitEncodedByThisAppIsReadBack() throws {
        let powers: [Int?] = Array(repeating: 100, count: 120) + Array(repeating: 200, count: 120) + [nil, nil, nil]
        let data = FitEncoder.encode(recording(powers))
        let activity = try FitDecoder.decode(data)
        #expect(activity.points.count == powers.count)
        #expect(activity.points.first?.power == 100)
        #expect(activity.points[130].power == 200)
        #expect(activity.points.last?.power == nil)
        #expect(activity.start == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(activity.powerPerSecond().count == powers.count)
    }

    @Test func notFitAndDamagedFilesAreRejected() {
        #expect(throws: RideImportError.notRecognised) { try FitDecoder.decode(Data("hello world, not a fit file".utf8)) }
        let good = FitEncoder.encode(recording(Array(repeating: 100, count: 30)))
        #expect(throws: RideImportError.self) { try FitDecoder.decode(good.prefix(40)) }
    }

    @Test func tcxWattsAreRead() throws {
        let xml = """
        <?xml version="1.0"?>
        <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2"
            xmlns:ns3="http://www.garmin.com/xmlschemas/ActivityExtension/v2">
         <Activities><Activity Sport="Biking"><Lap StartTime="2026-11-01T10:00:00Z"><Track>
          <Trackpoint><Time>2026-11-01T10:00:00Z</Time><Extensions><ns3:TPX><ns3:Watts>150</ns3:Watts></ns3:TPX></Extensions></Trackpoint>
          <Trackpoint><Time>2026-11-01T10:00:01.000Z</Time><Extensions><ns3:TPX><ns3:Watts>160</ns3:Watts></ns3:TPX></Extensions></Trackpoint>
          <Trackpoint><Time>2026-11-01T10:00:02Z</Time></Trackpoint>
         </Track></Lap></Activity></Activities></TrainingCenterDatabase>
        """
        let a = try TcxDecoder.decode(Data(xml.utf8))
        #expect(a.points.map(\.power) == [150, 160, nil])
        #expect(a.points[1].time - a.points[0].time == 1)
        #expect(a.hasPower)
    }

    @Test func gapsAreHeldBrieflyAndStoppedTimeIsDropped() {
        let t = 1000.0
        let a = ActivityData(points: [.init(time: t, power: 100), .init(time: t + 3, power: 200),   // 3 s gap: held
                                      .init(time: t + 600, power: 150), .init(time: t + 601, power: 150)])  // long stop
        #expect(a.powerPerSecond() == [100, 100, 100, 200, 150, 150])
    }

    @Test func intervalRideBecomesThreeSegmentsAtTheRidersFTP() throws {
        // 2 min easy, 4 min hard, 2 min easy, with a little noise
        var power: [Double] = []
        for s in 0..<480 {
            let base: Double = s < 120 ? 100 : s < 360 ? 200 : 100
            power.append(base + Double((s * 7) % 9) - 4)
        }
        let segs = try RideToWorkout.segments(power: power, ftp: 200)
        #expect(segs.count == 3)
        #expect(segs.map(\.duration).reduce(0, +) == 480)
        #expect(abs(segs[0].startIntensity - 50) <= 1)
        #expect(abs(segs[1].startIntensity - 100) <= 1)
        #expect(abs(segs[1].duration - 240) <= 5)
        #expect(WorkoutValidation.issues(title: "x", segments: segs).isEmpty)
    }

    @Test func coastingTrimsAndTooShortRidesFail() throws {
        let power = Array(repeating: 0.0, count: 30) + Array(repeating: 150.0, count: 120) + Array(repeating: 0.0, count: 30)
        let segs = try RideToWorkout.segments(power: power, ftp: 150)
        #expect(segs.map(\.duration).reduce(0, +) == 120)       // leading and trailing standstill removed
        #expect(throws: RideImportError.tooShort) { try RideToWorkout.segments(power: Array(repeating: 150.0, count: 30), ftp: 150) }
    }

    @Test func noisyHourStaysWithinTheSegmentLimit() throws {
        var rng = SystemRandomNumberGenerator()
        let power = (0..<3600).map { _ in Double(Int.random(in: 40...260, using: &rng)) }
        let segs = try RideToWorkout.segments(power: power, ftp: 150, detail: .fine)
        #expect(segs.count <= RideToWorkout.maxSegments)
        #expect(segs.map(\.duration).reduce(0, +) == 3600)
    }
}

@Suite struct LoopCompressionTests {
    private func seg(_ d: Double, _ p: Double) -> Segment { Segment(duration: d, startIntensity: p) }

    @Test func flattenGivesBackTheOriginalForEveryBuiltInWorkout() {
        for w in BuiltInWorkouts.all {
            let items = WorkoutItem.compress(w.segments)
            #expect(WorkoutItem.flatten(items) == w.segments, "\(w.id)")
            #expect(WorkoutItem.issues(items).isEmpty, "\(w.id)")
        }
    }

    @Test func sprintsBecomeOneLoop() {
        let sprints = BuiltInWorkouts.all.first { $0.id == "str.sprints20" }!
        let loops = WorkoutItem.compress(sprints.segments).compactMap { item -> Int? in
            if case .loop(let n, _) = item { n } else { nil }
        }
        #expect(loops == [6])
    }

    @Test func nestedRepeatsBecomeNestedLoops() {
        let set = [seg(30, 120), seg(30, 50), seg(30, 120), seg(30, 50), seg(30, 120), seg(30, 50), seg(120, 40)]
        let items = WorkoutItem.compress(set + set)
        #expect(items.count == 1)
        guard case .loop(2, let inner) = items[0] else { Issue.record("expected outer loop"); return }
        #expect(inner.contains { $0.isLoop })
        #expect(WorkoutItem.flatten(items) == set + set)
    }

    @Test func tooLittleRepetitionStaysPlain() {
        let segs = [seg(60, 50), seg(60, 50), seg(60, 70), seg(60, 80)]
        #expect(WorkoutItem.compress(segs) == WorkoutItem.plain(segs))
    }

    @Test func longRepeatIsSplitAtTheLoopLimit() {
        let segs = (0..<150).map { _ in seg(10, 60) }
        let items = WorkoutItem.compress(segs)
        #expect(WorkoutItem.flatten(items) == segs)
        #expect(WorkoutItem.issues(items).isEmpty)
    }
}

@Suite struct FavoritesTests {
    @Test func profilesWithoutFavoritesStillDecode() throws {
        let old = #"{"name":"A","weightKg":70,"heightCm":180,"ftp":200}"#
        let p = try JSONDecoder().decode(UserProfile.self, from: Data(old.utf8))
        #expect(p.favorites.isEmpty)
        #expect(p.ftp == 200)
    }

    @Test func favoritesRoundTripAndToggle() throws {
        var p = UserProfile(name: "A")
        p.setFavorite("fat.steady45", true)
        p.setFavorite("custom.x", true)
        p.setFavorite("fat.steady45", true)          // no duplicate
        #expect(p.favorites == ["custom.x", "fat.steady45"])
        let back = try JSONDecoder().decode(UserProfile.self, from: try JSONEncoder().encode(p))
        #expect(back == p)
        p.setFavorite("custom.x", false)
        #expect(!p.isFavorite("custom.x") && p.isFavorite("fat.steady45"))
    }
}

// MARK: - Treadmills

@Suite struct HeartRateTests {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
    }
    private func day(_ y: Int, _ m: Int, _ d: Int, hour: Int = 9) -> Date {
        utc.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
    }

    @Test func ageCountsFullYears() {
        let p = UserProfile(birthday: day(1990, 6, 15, hour: 12))
        #expect(p.age(on: day(2026, 6, 14), calendar: utc) == 35)       // the day before the birthday
        #expect(p.age(on: day(2026, 6, 15), calendar: utc) == 36)       // the birthday itself
        #expect(p.age(on: day(2026, 12, 31), calendar: utc) == 36)
        #expect(UserProfile().age(on: day(2026, 1, 1), calendar: utc) == nil)
        #expect(UserProfile(birthday: day(2030, 1, 1)).age(on: day(2026, 1, 1), calendar: utc) == 0)   // never negative
    }

    @Test func birthdayIsTheSameDayInEveryTimeZone() {
        var tokyo = Calendar(identifier: .gregorian); tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        var la = Calendar(identifier: .gregorian); la.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let picked = tokyo.date(from: DateComponents(year: 1990, month: 6, day: 15))!        // the picker's value
        let stored = Birthday.stored(from: picked, calendar: tokyo)
        let comps = la.dateComponents([.year, .month, .day], from: Birthday.local(from: stored, calendar: la))
        #expect(comps.year == 1990 && comps.month == 6 && comps.day == 15)
    }

    @Test func maximumFollowsAgeUnlessSet() {
        // Tanaka: 208 - 0.7 x age; age 36 -> 182.8 -> 183
        var p = UserProfile(birthday: day(1990, 6, 15, hour: 12))
        let now = day(2026, 11, 27)
        #expect(p.estimatedMaxHeartRate(on: now, calendar: utc) == 183)
        #expect(p.effectiveMaxHeartRate(on: now, calendar: utc) == 183)
        p.maxHeartRate = 190
        #expect(p.effectiveMaxHeartRate(on: now, calendar: utc) == 190)
        p.maxHeartRate = 400                                              // nonsense from disk is held in range
        #expect(p.effectiveMaxHeartRate(on: now, calendar: utc) == HeartRate.allowedMax.upperBound)
        #expect(UserProfile().effectiveMaxHeartRate(on: now, calendar: utc) == HeartRate.defaultMax)
        #expect(HeartRate.estimatedMax(age: 20) == 194 && HeartRate.estimatedMax(age: 60) == 166)
    }

    @Test func zonesByShareOfMaximum() {
        #expect(HeartRateZone(bpm: 100, maxHeartRate: 190) == .zone1)     // 52.6 %
        #expect(HeartRateZone(bpm: 114, maxHeartRate: 190) == .zone2)     // exactly 60 %
        #expect(HeartRateZone(bpm: 132, maxHeartRate: 190) == .zone2)     // 69.5 %
        #expect(HeartRateZone(bpm: 133, maxHeartRate: 190) == .zone3)     // exactly 70 %
        #expect(HeartRateZone(bpm: 152, maxHeartRate: 190) == .zone4)     // 80 %
        #expect(HeartRateZone(bpm: 171, maxHeartRate: 190) == .zone5)     // 90 %
        #expect(HeartRateZone(bpm: 200, maxHeartRate: 190) == .zone5)     // above the maximum
        #expect(HeartRateZone(bpm: 150, maxHeartRate: 0) == .zone1)       // no usable maximum
    }

    @Test func zoneRangesAreSeamless() {
        for max in [150, 183, 190, 201] {
            let ranges = HeartRateZone.allCases.map { $0.bpmRange(maxHeartRate: max) }
            for (a, b) in zip(ranges, ranges.dropFirst()) { #expect(a.upperBound + 1 == b.lowerBound) }
            #expect(ranges.last?.upperBound == max)
            for zone in HeartRateZone.allCases {                          // every bpm in a range is in that zone
                let r = zone.bpmRange(maxHeartRate: max)
                if zone != .zone1 { #expect(HeartRateZone(bpm: r.lowerBound, maxHeartRate: max) == zone) }
                #expect(HeartRateZone(bpm: r.upperBound, maxHeartRate: max) == zone)
            }
        }
    }

    @Test func oldProfilesStillLoadAndNewFieldsSurvive() throws {
        let old = Data(#"{"name":"A","weightKg":70,"heightCm":170,"ftp":200}"#.utf8)
        let loaded = UserProfile.load(from: old)
        #expect(loaded.birthday == nil && loaded.maxHeartRate == nil && loaded.ftp == 200)
        let p = UserProfile(name: "B", birthday: day(1985, 3, 2, hour: 12), maxHeartRate: 188)
        #expect(UserProfile.load(from: p.encoded()) == p)
    }
}
