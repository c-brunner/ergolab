// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
@testable import ErgoLabKit

// MARK: - Power maths

@Test func wattsRoundToTheNearestWatt() {
    #expect(PowerMath.watts(percent: 55, ftp: 110) == 61)
    #expect(PowerMath.watts(percent: 57, ftp: 110) == 63)
    #expect(PowerMath.watts(percent: 58, ftp: 110) == 64)
    #expect(PowerMath.watts(percent: 60, ftp: 110) == 66)
}

@Test func bmi() {
    let p = UserProfile(name: "T", weightKg: 80, heightCm: 180, ftp: 200)
    #expect(abs(p.bmi - 24.69) < 0.01)
}

@Test func builtInDurationsMatchTitles() {
    for w in BuiltInWorkouts.all {
        let minutes = Int(w.title.prefix { $0.isNumber }) ?? -1
        #expect(Int(w.totalDuration) == minutes * 60, "\(w.title) is \(w.totalDuration)s")
    }
}

// MARK: - Engine

@Test func engineWalksSegments() {
    let w = Workout(id: "t", title: "t", summary: "", goal: .endurance, difficulty: 1, segments: [
        Segment(duration: 30, startIntensity: 55),
        Segment(duration: 60, startIntensity: 100)
    ])
    var e = WorkoutEngine(workout: w, ftp: 200)
    #expect(e.state.targetWatts == 110)
    #expect(e.advance(by: 29) == false)
    #expect(e.advance(by: 1) == true)               // crossed into segment 2
    #expect(e.state.segmentIndex == 1)
    #expect(e.state.targetWatts == 200)
    #expect(e.state.totalRemaining == 60)
    e.advance(by: 1000)
    #expect(e.state.isFinished)
    #expect(e.state.totalRemaining == 0)
}

@Test func rampInterpolates() {
    let s = Segment(duration: 100, startIntensity: 50, endIntensity: 100)
    #expect(s.intensityPercent(at: 0) == 50)
    #expect(s.intensityPercent(at: 50) == 75)
    #expect(s.intensityPercent(at: 100) == 100)
}

@Test func freeSegmentHasNoTarget() {
    let w = FTPTest.twentyMinuteWorkout()
    var e = WorkoutEngine(workout: w, ftp: 200)
    e.advance(by: FTPTest.twentyMinuteTestStart() + 1)
    #expect(e.state.targetWatts == nil)
}

@Test func coaching() {
    #expect(CoachingHint.evaluate(averageWatts: 0, targetWatts: 61) == .tooLow)
    #expect(CoachingHint.evaluate(averageWatts: 62, targetWatts: 61) == .onTarget)
    #expect(CoachingHint.evaluate(averageWatts: 90, targetWatts: 61) == .tooHigh)
    #expect(CoachingHint.evaluate(averageWatts: 90, targetWatts: nil) == .free)
}

@Test func resistanceMapInterpolates() {
    let m = ResistanceMap(points: [.init(watts: 50, level: 5), .init(watts: 150, level: 15)])
    #expect(m.level(forWatts: 100) == 10)
    #expect(m.level(forWatts: 10) == 5)
    #expect(m.level(forWatts: 999) == 15)
}

// MARK: - FTMS

@Test func parsesIndoorBikeData() {
    // flags 0x0044: bit 2 cadence + bit 6 power; bit 0 = 0 → speed present
    let d = Data([0x44, 0x00,  0xC4, 0x09,  0xB4, 0x00,  0x96, 0x00])
    let s = FTMS.parseIndoorBikeData(d)
    #expect(s?.speedKmh == 25.0)
    #expect(s?.cadenceRpm == 90.0)
    #expect(s?.powerWatts == 150)
    #expect(s?.heartRate == nil)
}

@Test func truncatedPacketIsRejected() {
    #expect(FTMS.parseIndoorBikeData(Data([0x44, 0x00, 0xC4])) == nil)
}

@Test func controlPointEncoding() {
    #expect(FTMS.ControlPoint.requestControl.encoded == Data([0x00]))
    #expect(FTMS.ControlPoint.setTargetPower(200).encoded == Data([0x05, 0xC8, 0x00]))
    #expect(FTMS.ControlPoint.setTargetResistance(12.5).encoded == Data([0x04, 125]))
    #expect(FTMS.ControlPoint.start.encoded == Data([0x07]))
    #expect(FTMS.ControlPoint.pause.encoded == Data([0x08, 0x02]))
}

@Test func controlResponse() {
    let r = FTMS.parseControlResponse(Data([0x80, 0x05, 0x01]))
    #expect(r == FTMS.ControlResponse(requestOpCode: 0x05, result: .success))
    #expect(FTMS.parseControlResponse(Data([0x00, 0x05, 0x01])) == nil)
}

@Test func machineFeatures() {
    // features: cadence(1) + resistance level(7) + power measurement(14); targets: resistance(2) + power(3)
    let f: UInt32 = (1 << 1) | (1 << 7) | (1 << 14)
    let t: UInt32 = (1 << 2) | (1 << 3)
    var d = Data()
    for v in [f, t] { for i in 0..<4 { d.append(UInt8((v >> (8 * UInt32(i))) & 0xFF)) } }
    let m = FTMS.parseFeatures(d)
    #expect(m?.cadence == true)
    #expect(m?.powerMeasurement == true)
    #expect(m?.targetPower == true)
    #expect(m?.simulation == false)
    #expect(FTMS.parseFeatures(Data([1, 2, 3])) == nil)
}

@Test func heartRateAndPower() {
    #expect(Sensors.parseHeartRate(Data([0x00, 72])) == 72)
    #expect(Sensors.parseHeartRate(Data([0x01, 0x2C, 0x01])) == 300)   // u16 form
    #expect(Sensors.parseCyclingPower(Data([0x00, 0x00, 0xFA, 0x00])) == 250)
}

@Test func cadenceWrapsAround() {
    var c = CadenceCalculator()
    // flags 0x02: crank data. revs 65535 @ t=1000, then revs 1 @ t=1000+1024 (1 s later, counters wrapped)
    #expect(c.update(Data([0x02, 0xFF, 0xFF, 0xE8, 0x03])) == nil)     // first event: no baseline
    let rpm = c.update(Data([0x02, 0x01, 0x00, 0xE8, 0x07]))            // Δrevs=2, Δt=1024 ticks
    #expect(rpm == 120.0)
}

// MARK: - FTP

@Test func bestMinute() {
    let samples = Array(repeating: 100, count: 120) + Array(repeating: 200, count: 60) + Array(repeating: 100, count: 120)
    #expect(FTPTest.bestMinute(samples: samples) == 200)
    #expect(FTPTest.rampFTP(samples: samples) == 150)
    #expect(FTPTest.bestMinute(samples: [1, 2, 3]) == nil)
}

@Test func twentyMinute() {
    #expect(FTPTest.twentyMinuteFTP(samples: Array(repeating: 200, count: 1200)) == 190)
    #expect(FTPTest.twentyMinuteFTP(samples: Array(repeating: 200, count: 300)) == nil)
}

// MARK: - FIT

@Test func fitFileIsWellFormed() {
    let samples = (0..<120).map { RideSample(power: 150 + $0 % 5, cadence: 85, speedKmh: 28, heartRate: 140) }
    let data = FitEncoder.encode(RideRecording(start: TestData.start, samples: samples, calories: 40))
    let bytes = [UInt8](data)

    #expect(bytes[0] == 14)
    #expect(String(decoding: bytes[8..<12], as: UTF8.self) == ".FIT")

    let dataSize = Int(bytes[4]) | Int(bytes[5]) << 8 | Int(bytes[6]) << 16 | Int(bytes[7]) << 24
    #expect(bytes.count == 14 + dataSize + 2)

    // CRC property: running the CRC over the data *including* its own trailing CRC yields 0.
    #expect(FitEncoder.crc16(bytes) == 0)
    // Same for the header (12 bytes + its CRC).
    #expect(FitEncoder.crc16(Array(bytes[0..<14])) == 0)
}

@Test func fitTimestampEpoch() {
    // 1989-12-31T00:00:00Z is FIT time 0
    #expect(FitEncoder.fitTime(Date(timeIntervalSince1970: 631_065_600)) == 0)
}

// MARK: - Real R-Q002 captures (nRF Connect, 22 Nov 2026)

@Test func realBikeFeatures() {
    // 0x2ACC = 87 42 00 00 | 0C 20 00 00
    let m = FTMS.parseFeatures(Data([0x87, 0x42, 0x00, 0x00, 0x0C, 0x20, 0x00, 0x00]))
    #expect(m?.cadence == true)
    #expect(m?.totalDistance == true)
    #expect(m?.resistanceLevel == true)
    #expect(m?.expendedEnergy == true)
    #expect(m?.powerMeasurement == true)
    #expect(m?.heartRate == false)           // the bike has no HR sensor: use a strap
    #expect(m?.elapsedTime == false)
    #expect(m?.targetResistance == true)
    #expect(m?.targetPower == true)          // ERG is supported
    #expect(m?.simulation == true)           // grade simulation is supported
}

@Test func realBikeIdlePacket() {
    // 0x2AD2 = 64 00 | 00 00 | 00 00 | 14 00 | 00 00  (flags 0x0064: cadence, resistance, power)
    let s = FTMS.parseIndoorBikeData(Data([0x64, 0x00, 0x00, 0x00, 0x00, 0x00, 0x14, 0x00, 0x00, 0x00]))
    #expect(s?.speedKmh == 0)
    #expect(s?.cadenceRpm == 0)
    #expect(s?.resistanceLevel == 20)
    #expect(s?.powerWatts == 0)
}

@Test func rawResistanceCommand() {
    #expect(FTMS.ControlPoint.setTargetResistanceRaw(150).encoded == Data([0x04, 150]))
    #expect(FTMS.ControlPoint.setTargetResistanceRaw(400).encoded == Data([0x04, 255]))   // one-byte parameter: clamps
    #expect(FTMS.ControlPoint.setTargetResistanceRaw(-5).encoded == Data([0x04, 0]))
}

// MARK: - Stats & reports

private func utcCalendar() -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    c.firstWeekday = 2          // Monday
    return c
}

private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
    utcCalendar().date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
}

@Test func normalizedPowerAndTSS() {
    let steady = Array(repeating: 200, count: 3600)
    #expect(Metrics.normalizedPower(steady) == 200)
    #expect(abs(Metrics.tss(duration: 3600, normalizedPower: 200, ftp: 200)! - 100) < 0.001)
    #expect(Metrics.normalizedPower([1, 2, 3]) == nil)
    #expect(Metrics.tss(duration: 3600, normalizedPower: 200, ftp: 0) == nil)
    // Variable effort has NP above the average.
    let variable = Array(repeating: 100, count: 600) + Array(repeating: 300, count: 600)
    #expect(Metrics.normalizedPower(variable)! > 200)
}

@Test func statsFromRecording() {
    let samples = (0..<600).map { _ in RideSample(power: 150, cadence: 80, speedKmh: 36, heartRate: 130) }
    let rec = RideRecording(start: day(2026, 11, 22), samples: samples, calories: 90)
    let s = RideStats.from(recording: rec, ftp: 150)
    #expect(s.duration == 600)
    #expect(s.avgPower == 150 && s.maxPower == 150)
    #expect(s.avgCadence == 80 && s.avgHeartRate == 130 && s.maxHeartRate == 130)
    #expect(abs(s.distanceMeters - 6000) < 0.001)           // 36 km/h = 10 m/s for 600 s
    #expect(s.normalizedPower == 150)
    #expect(abs(s.tss! - (600.0 / 3600 * 100)) < 0.01)      // IF = 1
}

@Test func weeklyBuckets() {
    let cal = utcCalendar()
    // Sun 22 Nov belongs to the week starting Mon 16 Nov; Mon 23 and Tue 24 to the week starting Mon 23 Nov.
    let rides = [
        RideStats(start: day(2026, 11, 22), duration: 1800, distanceMeters: 10_000, calories: 200, avgPower: 100, tss: 30),
        RideStats(start: day(2026, 11, 23), duration: 1800, distanceMeters: 12_000, calories: 220, avgPower: 100, tss: 35),
        RideStats(start: day(2026, 11, 24), duration: 3600, distanceMeters: 25_000, calories: 500, avgPower: 160, tss: 60)
    ]
    let b = Reports.buckets(rides, period: .week, calendar: cal)
    #expect(b.count == 2)
    #expect(b[0].rides == 1 && b[1].rides == 2)
    #expect(b[1].duration == 5400)
    #expect(b[1].calories == 720)
    #expect(b[1].tss == 95)
    #expect(b[1].avgPower == 140)           // (100×1800 + 160×3600) / 5400 = 140

    let monthly = Reports.buckets(rides, period: .month, calendar: cal)
    #expect(monthly.count == 1 && monthly[0].rides == 3)
}

@Test func recentBucketsAreZeroFilled() {
    let cal = utcCalendar()
    let rides = [RideStats(start: day(2026, 11, 24), duration: 600)]
    let b = Reports.recentBuckets(rides, period: .week, count: 3, now: day(2026, 11, 25), calendar: cal)
    #expect(b.count == 3)
    #expect(b.map(\.rides) == [0, 0, 1])
}

@Test func ftpResultForTestWorkouts() {
    let start = Int(FTPTest.twentyMinuteTestStart())
    let power = Array(repeating: 0, count: start) + Array(repeating: 200, count: 1200)
    #expect(FTPTest.result(workoutID: "test.twenty", power: power) == 190)
    let ramp = Array(repeating: 100, count: 300) + Array(repeating: 200, count: 60)
    #expect(FTPTest.result(workoutID: "test.ramp", power: ramp) == 150)
    #expect(FTPTest.result(workoutID: "fat.steady45", power: ramp) == nil)
}

// MARK: - Workout builder

@Test func presetDurations() {
    #expect(SegmentPresets.warmup(minutes: 5).reduce(0) { $0 + $1.duration } == 300)
    #expect(SegmentPresets.cooldown(minutes: 3).reduce(0) { $0 + $1.duration } == 180)
    #expect(SegmentPresets.steady(minutes: 10, percent: 70).count == 1)
    let iv = SegmentPresets.intervals(repeats: 5, onSeconds: 30, onPercent: 120, offSeconds: 90, offPercent: 50)
    #expect(iv.count == 10)
    #expect(iv.reduce(0) { $0 + $1.duration } == 600)
    let w = SegmentPresets.warmup(minutes: 5, from: 40, to: 70)
    #expect(w.first?.startIntensity == 40 && w.last?.startIntensity == 70)
}

@Test func validation() {
    let ok = SegmentPresets.steady(minutes: 10, percent: 70)
    #expect(WorkoutValidation.issues(title: "Mine", segments: ok).isEmpty)
    #expect(WorkoutValidation.issues(title: "  ", segments: ok).count == 1)
    #expect(WorkoutValidation.issues(title: "Mine", segments: []).count == 1)
    #expect(!WorkoutValidation.issues(title: "Mine", segments: [Segment(duration: 2, startIntensity: 70)]).isEmpty)
    #expect(!WorkoutValidation.issues(title: "Mine", segments: [Segment(duration: 60, startIntensity: 250)]).isEmpty)
    // Free segments have no target, so their percentage is not validated.
    #expect(WorkoutValidation.issues(title: "Mine", segments: [Segment(duration: 60, startIntensity: 250, mode: .free)]).isEmpty)
    #expect(!WorkoutValidation.issues(title: "Mine", segments: SegmentPresets.steady(minutes: 300, percent: 60)).isEmpty)
}

@Test func suggestedDifficulty() {
    #expect(WorkoutValidation.suggestedDifficulty(SegmentPresets.steady(minutes: 30, percent: 55)) == 1)
    #expect(WorkoutValidation.suggestedDifficulty(SegmentPresets.steady(minutes: 30, percent: 85)) == 4)
    #expect(WorkoutValidation.suggestedDifficulty(SegmentPresets.steady(minutes: 30, percent: 105)) == 5)
    #expect(WorkoutValidation.suggestedDifficulty(SegmentPresets.free(minutes: 30)) == 1)
}

// MARK: - Resistance fallback, ranges, catalog

@Test func resistanceControllerSteps() {
    var c = ResistanceController(startLevel: 10, range: 0...40)
    #expect(c.update(targetWatts: 100, measuredWatts: 50, cadence: 80) == 13)      // big error: capped at 3 levels
    var d = ResistanceController(startLevel: 20, range: 0...40)
    #expect(d.update(targetWatts: 100, measuredWatts: 150, cadence: 80) == 17)     // too hard: ease off
    var e = ResistanceController(startLevel: 20, range: 0...40)
    #expect(e.update(targetWatts: 100, measuredWatts: 102, cadence: 80) == nil)    // within tolerance
    #expect(e.update(targetWatts: 100, measuredWatts: 10, cadence: 5) == nil)      // not pedalling: no wind-up
    var f = ResistanceController(startLevel: 0, range: 0...40)
    #expect(f.update(targetWatts: 100, measuredWatts: 0, cadence: 60) == 1)        // always moves at least one level
    var g = ResistanceController(startLevel: 40, range: 0...40)
    #expect(g.update(targetWatts: 100, measuredWatts: 50, cadence: 80) == nil)     // already at the top
}

@Test func resistanceControllerConverges() {
    // Simulated bike: power is 6 W per level at a steady cadence. Target 120 W means level 20.
    var c = ResistanceController(startLevel: 5, range: 0...40)
    var level = 5.0
    for _ in 0..<20 {
        if let next = c.update(targetWatts: 120, measuredWatts: 6 * level, cadence: 80) { level = next }
    }
    #expect(abs(level - 20) <= 1)
}

@Test func parsesRanges() {
    // 0x2AD6 as a bike might report it: 0 ... 400 in 0.1 units, step 10
    #expect(FTMS.parseRange(Data([0x00, 0x00, 0x90, 0x01, 0x0A, 0x00])) == FTMS.ValueRange(min: 0, max: 400, step: 10))
    // 0x2AD8: 0 ... 2000 W, step 1
    #expect(FTMS.parseRange(Data([0x00, 0x00, 0xD0, 0x07, 0x01, 0x00])) == FTMS.ValueRange(min: 0, max: 2000, step: 1))
    #expect(FTMS.parseRange(Data([0x00, 0x00])) == nil)
    #expect(FTMS.parseRange(Data([0x10, 0x00, 0x05, 0x00, 0x01, 0x00])) == nil)    // min > max
}

@Test func catalogIsConsistent() {
    let ids = BuiltInWorkouts.all.map(\.id)
    #expect(Set(ids).count == ids.count)
    for goal in WorkoutGoal.browsable {
        #expect(BuiltInWorkouts.workouts(for: goal).count >= 3, "\(goal.title)")
    }
    #expect(Set(WorkoutGoal.browsable).count == WorkoutGoal.browsable.count)
    #expect(!WorkoutGoal.browsable.contains(.test))
    for w in BuiltInWorkouts.all {
        #expect(WorkoutValidation.issues(title: w.title, segments: w.segments).isEmpty, "\(w.title)")
        // "45-minute ..." in the title must match the real length
        if let minutes = Double(w.title.prefix(while: \.isNumber)) {
            #expect(w.totalDuration == minutes * 60, "\(w.title): \(w.totalDuration / 60) min")
        }
    }
    #expect(BuiltInWorkouts.all.count >= 55)
}

// MARK: - Ride draft (crash recovery)

@Test func rideDraftRoundTrip() throws {
    let workout = BuiltInWorkouts.all[0]
    let samples = (0..<45).map { RideSample(power: 120 + $0, cadence: 80, speedKmh: 25, distanceMeters: Double($0) * 7, heartRate: 130) }
    let draft = RideDraft(workout: workout, ftp: 150, start: TestData.start,
                          samples: samples, calories: 22, savedAt: Date(timeIntervalSince1970: 1_790_000_045))
    let data = try #require(draft.encoded())
    let back = try #require(RideDraft.decode(data))
    #expect(back == draft)
    #expect(back.isWorthSaving)
    #expect(back.recording.samples.count == 45)
    #expect(back.recording.calories == 22)
}

@Test func rideDraftThreshold() {
    let w = BuiltInWorkouts.all[0]
    let short = RideDraft(workout: w, ftp: 150, start: Date(), samples: Array(repeating: RideSample(power: 100), count: 29), calories: 1)
    let enough = RideDraft(workout: w, ftp: 150, start: Date(), samples: Array(repeating: RideSample(power: 100), count: 30), calories: 1)
    #expect(!short.isWorthSaving)
    #expect(enough.isWorthSaving)
    #expect(RideDraft.decode(Data("not json".utf8)) == nil)
}

@Test func aDraftOfASavedRideIsRecognised() {
    let w = BuiltInWorkouts.all[0]
    let start = Date(timeIntervalSince1970: 1_790_000_000)
    let draft = RideDraft(workout: w, ftp: 150, start: start, samples: Array(repeating: RideSample(power: 100), count: 60), calories: 1)
    #expect(draft.isAlreadySaved(inRidesStartingAt: [start.addingTimeInterval(-86_400), start]))
    #expect(draft.isAlreadySaved(inRidesStartingAt: [start.addingTimeInterval(0.4)]))
    #expect(!draft.isAlreadySaved(inRidesStartingAt: [start.addingTimeInterval(-3600), start.addingTimeInterval(5)]))
    #expect(!draft.isAlreadySaved(inRidesStartingAt: []))
}

@Test func deviceInfoLabels() {
    #expect(BLE.deviceInfoLabel(for: "2a26") == "Firmware")
    #expect(BLE.deviceInfoLabel(for: "2A29") == "Manufacturer")
    #expect(BLE.deviceInfoLabel(for: "2AD2") == nil)
}

// MARK: - Greeting and weekly goal

@Test func greetingByHour() {
    #expect(Greeting.text(hour: 7, name: "Christian") == "Good morning, Christian")
    #expect(Greeting.text(hour: 12, name: "") == "Good afternoon")
    #expect(Greeting.text(hour: 17, name: "  ") == "Good afternoon")
    #expect(Greeting.text(hour: 23, name: "Chris") == "Good evening, Chris")
    #expect(Greeting.text(hour: 3, name: "Chris") == "Good evening, Chris")
}

@Test func weeklyProgress() throws {
    var cal = Calendar(identifier: .gregorian)
    cal.firstWeekday = 2                                   // Monday
    cal.timeZone = TimeZone(identifier: "UTC")!
    // Wednesday 2026-11-25 12:00 UTC; the week runs Mon 23 Nov ... Sun 29 Nov
    let now = Date(timeIntervalSince1970: 1_795_608_000)
    func ride(_ dayOffset: Double, minutes: Double, kcal: Int = 100) -> RideStats {
        RideStats(start: now.addingTimeInterval(dayOffset * 86_400), duration: minutes * 60,
                  distanceMeters: 0, calories: kcal, avgPower: nil, maxPower: nil, avgCadence: nil,
                  avgHeartRate: nil, maxHeartRate: nil, normalizedPower: nil, tss: nil)
    }
    let stats = [ride(-2, minutes: 30), ride(0, minutes: 20), ride(-9, minutes: 60), ride(5, minutes: 10)]
    let p = WeeklyProgress.make(rides: stats, goal: WeeklyGoal(minutes: 100, rides: 3), now: now, calendar: cal)
    #expect(p.rides == 2)                                   // last week's and next week's rides don't count
    #expect(p.minutes == 50)
    #expect(p.kilocalories == 200)
    #expect(p.daysRidden == [true, false, true, false, false, false, false])
    #expect(p.todayIndex == 2)
    #expect(p.minutesFraction == 0.5)
    #expect(abs(p.ridesFraction - 2.0 / 3.0) < 1e-9)
    #expect(!p.isReached)
    #expect(p.summary == "50 min and 1 ride to go")

    let done = WeeklyProgress.make(rides: stats, goal: WeeklyGoal(minutes: 40, rides: 2), now: now, calendar: cal)
    #expect(done.isReached)
    #expect(done.summary == "Weekly goal reached. Great work!")
    #expect(WeeklyGoal(minutes: -5, rides: -1) == WeeklyGoal(minutes: 0, rides: 0))
}

@Test func weeklyStreak() {
    var cal = Calendar(identifier: .gregorian)
    cal.firstWeekday = 2
    cal.timeZone = TimeZone(identifier: "UTC")!
    let now = Date(timeIntervalSince1970: 1_795_608_000)            // Wednesday 2026-11-25
    func ride(weeksAgo: Double, minutes: Double) -> RideStats {
        RideStats(start: now.addingTimeInterval(-weeksAgo * 7 * 86_400), duration: minutes * 60)
    }
    let goal = WeeklyGoal(minutes: 30, rides: 1)

    // Goal met in the last two weeks, current week still empty: streak 2, not broken yet.
    var rides = [ride(weeksAgo: 1, minutes: 40), ride(weeksAgo: 2, minutes: 35)]
    #expect(WeeklyStreak.count(rides: rides, goal: goal, now: now, calendar: cal) == 2)

    // Reaching the goal this week extends it.
    rides.append(ride(weeksAgo: 0, minutes: 31))
    #expect(WeeklyStreak.count(rides: rides, goal: goal, now: now, calendar: cal) == 3)

    // A missed week (3 weeks ago too short) ends the run.
    rides.append(ride(weeksAgo: 3, minutes: 10))
    #expect(WeeklyStreak.count(rides: rides, goal: goal, now: now, calendar: cal) == 3)

    // No rides at all, even with a zero goal.
    #expect(WeeklyStreak.count(rides: [], goal: WeeklyGoal(minutes: 0, rides: 0), now: now, calendar: cal) == 0)
}

// MARK: - .zwo import

@Test func zwoImport() throws {
    let xml = """
    <workout_file>
      <author>Someone</author>
      <name>Sweet spot 30</name>
      <description>Two blocks at 90 %.</description>
      <workout>
        <Warmup Duration="300" PowerLow="0.40" PowerHigh="0.70"/>
        <IntervalsT Repeat="2" OnDuration="60" OffDuration="30" OnPower="1.10" OffPower="0.50"/>
        <SteadyState Duration="600" Power="0.90"><textevent timeoffset="0" message="Hold it"/></SteadyState>
        <FreeRide Duration="120"/>
        <Cooldown Duration="240" PowerLow="0.65" PowerHigh="0.35"/>
      </workout>
    </workout_file>
    """
    let r = try ZwoImporter.parse(Data(xml.utf8))
    #expect(r.title == "Sweet spot 30")
    #expect(r.summary == "Two blocks at 90 %.")
    #expect(r.segments.count == 8)
    #expect(r.segments[0] == Segment(duration: 300, startIntensity: 40, endIntensity: 70))
    #expect(r.segments[1] == Segment(duration: 60, startIntensity: 110))
    #expect(r.segments[2] == Segment(duration: 30, startIntensity: 50))
    #expect(r.segments[5] == Segment(duration: 600, startIntensity: 90))
    #expect(r.segments[6].mode == .free)
    #expect(r.segments[7] == Segment(duration: 240, startIntensity: 65, endIntensity: 35))
    let total: TimeInterval = r.segments.map(\.duration).reduce(0, +)
    let expectedTotal: TimeInterval = 300 + 180 + 600 + 120 + 240
    #expect(total == expectedTotal)
    #expect(WorkoutValidation.issues(title: r.title, segments: r.segments).isEmpty)
}

@Test func zwoImportErrors() {
    #expect(throws: ZwoImporter.Failure.notXML) { try ZwoImporter.parse(Data("not xml <<".utf8)) }
    #expect(throws: ZwoImporter.Failure.noWorkout) {
        try ZwoImporter.parse(Data("<workout_file><workout></workout></workout_file>".utf8))
    }
    #expect(ZwoImporter.percent("0.75") == 75)
    #expect(ZwoImporter.percent("75") == 75)
    #expect(ZwoImporter.percent("x") == nil)
}

// MARK: - Recommender and catalog

@Test func recommenderRules() throws {
    let now = Date(timeIntervalSince1970: 1_795_608_000)
    func ride(hoursAgo: Double, minutes: Double = 30, tss: Double? = 40, title: String) -> WorkoutRecommender.RecentRide {
        .init(start: now.addingTimeInterval(-hoursAgo * 3600), duration: minutes * 60, tss: tss, workoutTitle: title)
    }

    // No rides: short and easy.
    let first = try #require(WorkoutRecommender.suggest(rides: [], now: now))
    #expect(first.workout.difficulty <= 2)
    #expect(first.workout.totalDuration <= 20 * 60)

    // Hard ride yesterday: recovery.
    let recovery = try #require(WorkoutRecommender.suggest(rides: [ride(hoursAgo: 10, tss: 90, title: "x")], now: now))
    #expect(recovery.workout.difficulty <= 2)
    #expect(recovery.workout.totalDuration <= 35 * 60)
    #expect(recovery.reason.contains("Recovery"))

    // Away for a week: gentle return.
    let back = try #require(WorkoutRecommender.suggest(rides: [ride(hoursAgo: 24 * 7, title: "x")], now: now))
    #expect(back.reason.contains("back in"))

    // Normal training: never repeats the last workout, and rotates the goal.
    let tempo = try #require(BuiltInWorkouts.all.first { $0.goal == .endurance && (3...4).contains($0.difficulty) })
    let next = try #require(WorkoutRecommender.suggest(rides: [ride(hoursAgo: 30, title: tempo.title)], now: now))
    #expect(next.workout.title != tempo.title)
    #expect(next.workout.goal != .endurance)
    #expect(WorkoutValidation.issues(title: next.workout.title, segments: next.workout.segments).isEmpty)
    #expect(WorkoutRecommender.suggest(rides: [], now: now, catalog: []) == nil)
}

// MARK: - Real R-Q002 trace (BikeTracer, 23 Nov 2026) and ERG monitor

@Test func realBikeRanges() {
    // 0x2AD6 = 00 00 | 20 03 | 05 00  -> 0 ... 800 raw (0.1 units), step 5
    #expect(FTMS.parseRange(Data([0x00, 0x00, 0x20, 0x03, 0x05, 0x00])) == FTMS.ValueRange(min: 0, max: 800, step: 5))
    // 0x2AD8 = 00 00 | 58 02 | 01 00  -> 0 ... 600 W, step 1
    #expect(FTMS.parseRange(Data([0x00, 0x00, 0x58, 0x02, 0x01, 0x00])) == FTMS.ValueRange(min: 0, max: 600, step: 1))
}

@Test func realBikePedallingPackets() {
    // 64 00 | DD 03 | 4E 00 | 14 00 | 27 00: 9.89 km/h, 39 rpm, resistance 20, 39 W
    let s = FTMS.parseIndoorBikeData(Data([0x64, 0x00, 0xDD, 0x03, 0x4E, 0x00, 0x14, 0x00, 0x27, 0x00]))
    #expect(s?.speedKmh == 9.89)
    #expect(s?.cadenceRpm == 39)
    #expect(s?.resistanceLevel == 20)
    #expect(s?.powerWatts == 39)
    // 64 00 | 25 06 | 78 00 | 14 00 | 3D 00: 15.73 km/h, 60 rpm, 61 W
    let t = FTMS.parseIndoorBikeData(Data([0x64, 0x00, 0x25, 0x06, 0x78, 0x00, 0x14, 0x00, 0x3D, 0x00]))
    #expect(t?.cadenceRpm == 60)
    #expect(t?.powerWatts == 61)
}

@Test func realBikePowerAndCrankPackets() {
    // Cycling Power Measurement: 20 00 | 18 00 | ...  -> 24 W
    #expect(Sensors.parseCyclingPower(Data([0x20, 0x00, 0x18, 0x00, 0xED, 0xDC, 0xFF, 0xDE])) == 24)
    #expect(Sensors.parseCyclingPower(Data([0x20, 0x00, 0x3D, 0x00, 0xF4, 0xDC, 0xBD, 0xFD])) == 61)
    // CSC with wheel and crank data (flags 03): two crank events 1280/1024 s apart, one revolution -> 48 rpm
    var calc = CadenceCalculator()
    #expect(calc.update(Data([0x03, 0xA1, 0x50, 0x04, 0x00, 0xFF, 0xDE, 0xED, 0xDC, 0xFF, 0xDE])) == nil)
    let rpm = calc.update(Data([0x03, 0xA6, 0x50, 0x04, 0x00, 0xFF, 0xE3, 0xEE, 0xDC, 0xFF, 0xE3]))
    #expect(abs((rpm ?? 0) - 48) < 0.01)
}

@Test func controlPointCommandBytesFromTrace() {
    #expect(FTMS.ControlPoint.setTargetPower(100).encoded == Data([0x05, 0x64, 0x00]))
    #expect(FTMS.ControlPoint.setTargetPower(150).encoded == Data([0x05, 0x96, 0x00]))
    #expect(FTMS.ControlPoint.setTargetResistanceRaw(250).encoded == Data([0x04, 0xFA]))
    #expect(FTMS.parseControlResponse(Data([0x80, 0x05, 0x01]))?.result == .success)
    #expect(FTMS.parseControlResponse(Data([0x80, 0x05, 0x01]))?.requestOpCode == 0x05)
}

@Test func ergMonitorDetectsIgnoredTargets() {
    // The bike answers SUCCESS but power stays at ~58 W for a 100 W target (as in the first bench test).
    var m = ERGMonitor()
    var verdict = ERGMonitor.Verdict.unknown
    var seconds = 0
    while verdict != .notFollowing && seconds < 60 {
        verdict = m.update(targetWatts: 100, measuredWatts: 58, cadence: 57)
        seconds += 1
    }
    #expect(verdict == .notFollowing)
    #expect(seconds == 10 + 12)                     // grace, then the window
    // The verdict is sticky.
    #expect(m.update(targetWatts: 100, measuredWatts: 100, cadence: 60) == .notFollowing)
}

@Test func ergMonitorAcceptsFollowingAndForgivesLag() {
    var m = ERGMonitor()
    // Lag: far from the target during the grace period, then on target: never gives up.
    for _ in 0..<10 { m.update(targetWatts: 150, measuredWatts: 60, cadence: 70) }
    for _ in 0..<30 { m.update(targetWatts: 150, measuredWatts: 148, cadence: 70) }
    #expect(m.verdict == .following)
    // A new target restarts the grace period.
    for _ in 0..<10 { m.update(targetWatts: 200, measuredWatts: 150, cadence: 70) }
    #expect(m.verdict == .following)
    // No pedalling: nothing is counted.
    var idle = ERGMonitor()
    for _ in 0..<100 { idle.update(targetWatts: 100, measuredWatts: 0, cadence: 0) }
    #expect(idle.verdict == .unknown)
}

// MARK: - Resistance effect monitor

@Test func resistanceMonitorDetectsIgnoredCommands() {
    var m = ResistanceEffectMonitor()
    m.commandSent(commandedLevel: 30, reportedLevel: 20)
    for _ in 0..<9 { #expect(m.update(reportedLevel: 20, cadence: 60) == .unknown) }
    #expect(m.update(reportedLevel: 20, cadence: 60) == .unknown)       // first failure only
    m.commandSent(commandedLevel: 30, reportedLevel: 20)
    for _ in 0..<10 { m.update(reportedLevel: 20, cadence: 60) }       // second failure
    m.commandSent(commandedLevel: 30, reportedLevel: 20)
    var verdict = ResistanceEffectMonitor.Verdict.unknown
    for _ in 0..<10 { verdict = m.update(reportedLevel: 20, cadence: 60) }
    #expect(verdict == .unresponsive)
}

@Test func resistanceMonitorAcceptsAChange() {
    var m = ResistanceEffectMonitor()
    m.commandSent(commandedLevel: 30, reportedLevel: 20)
    m.update(reportedLevel: 20, cadence: 60)
    #expect(m.update(reportedLevel: 24, cadence: 60) == .responsive)
    // Sticky: later silence does not turn it into "unresponsive".
    m.commandSent(commandedLevel: 40, reportedLevel: 24)
    for _ in 0..<20 { m.update(reportedLevel: 24, cadence: 60) }
    #expect(m.verdict == .responsive)
}

@Test func resistanceMonitorIgnoresTimeWithoutPedalling() {
    var m = ResistanceEffectMonitor()
    m.commandSent(commandedLevel: 30, reportedLevel: 20)
    for _ in 0..<60 { m.update(reportedLevel: 20, cadence: 0) }
    #expect(m.verdict == .unknown)
    // Commands sent while one is being judged do not restart the clock.
    for _ in 0..<9 { m.commandSent(commandedLevel: 30, reportedLevel: 20); m.update(reportedLevel: 20, cadence: 60) }
    m.update(reportedLevel: 20, cadence: 60)                            // 10th pedalling second: failure 1
    for _ in 0..<2 {
        m.commandSent(commandedLevel: 30, reportedLevel: 20)
        for _ in 0..<10 { m.update(reportedLevel: 20, cadence: 60) }
    }
    #expect(m.verdict == .unresponsive)
}

@Test func resistanceMonitorIgnoresCommandsCloseToTheReportedLevel() {
    var m = ResistanceEffectMonitor()
    for _ in 0..<10 {
        m.commandSent(commandedLevel: 21, reportedLevel: 20)
        for _ in 0..<12 { m.update(reportedLevel: 20, cadence: 60) }
    }
    #expect(m.verdict == .unknown)
}

@Test func wideResistanceCommand() {
    #expect(FTMS.ControlPoint.setTargetResistanceWide(400).encoded == Data([0x04, 0x90, 0x01]))
    #expect(FTMS.ControlPoint.setTargetResistanceWide(250).encoded == Data([0x04, 0xFA, 0x00]))
    #expect(FTMS.ControlPoint.setTargetResistanceWide(-3).encoded == Data([0x04, 0x00, 0x00]))
}

// MARK: - Cadence targets

@Test func cadenceTargetsInEngineAndCatalog() throws {
    let w = Workout(id: "c", title: "c", summary: "", goal: .cadence, difficulty: 1, segments: [
        Segment(duration: 60, startIntensity: 60),
        Segment(duration: 60, startIntensity: 62, cadenceTarget: 105),
    ])
    var e = WorkoutEngine(workout: w, ftp: 200)
    #expect(e.state.targetCadence == nil)
    _ = e.advance(by: 61)
    #expect(e.state.targetCadence == 105)
    let spin = try #require(BuiltInWorkouts.all.first { $0.id == "cad.spinups30" })
    #expect(spin.segments.contains { $0.cadenceTarget == 105 })
}

@Test func segmentsWithoutCadenceStillDecode() throws {
    // JSON written before cadenceTarget existed (older saved rides and custom workouts)
    let old = Data(#"{"duration":60,"startPercentFTP":70,"endPercentFTP":70,"mode":"targeted"}"#.utf8)
    let s = try JSONDecoder().decode(Segment.self, from: old)
    #expect(s.cadenceTarget == nil)
    let withCadence = Segment(duration: 60, startIntensity: 70, cadenceTarget: 95)
    let back = try JSONDecoder().decode(Segment.self, from: JSONEncoder().encode(withCadence))
    #expect(back == withCadence)
}

@Test func zwoCadenceAttributes() throws {
    let xml = """
    <workout_file><name>c</name><workout>
      <SteadyState Duration="300" Power="0.70" Cadence="90"/>
      <IntervalsT Repeat="1" OnDuration="60" OffDuration="60" OnPower="1.0" OffPower="0.5" Cadence="100" CadenceResting="80"/>
      <SteadyState Duration="60" Power="0.6" Cadence="500"/>
    </workout></workout_file>
    """
    let r = try ZwoImporter.parse(Data(xml.utf8))
    #expect(r.segments.map(\.cadenceTarget) == [90, 100, 80, nil])
}

// MARK: - PowerResistanceController

/// A bike whose power follows `gain × level × cadence` with a lag, like the R-Q002.
private func simulate(target: Int, trueGain: Double, cadence: Double, seconds: Int,
                      controller: inout PowerResistanceController, startLevel: Int = 20)
-> (level: Int, power: Double, maxLevel: Int, commands: Int) {
    var level = startLevel
    var power = trueGain * Double(level) * cadence
    var maxLevel = level
    var commands = 0
    for _ in 0..<seconds {
        let ideal = trueGain * Double(level) * cadence
        power += (ideal - power) * 0.35                                   // ~3 s lag
        if let new = controller.update(targetWatts: target, power: power, cadence: cadence, reportedLevel: level) {
            level = new; commands += 1
        }
        maxLevel = max(maxLevel, level)
    }
    return (level, power, maxLevel, commands)
}

@Test func powerControllerReachesTargetWithoutRunningAway() {
    var c = PowerResistanceController()
    let r = simulate(target: 120, trueGain: 0.05, cadence: 80, seconds: 60, controller: &c)
    #expect(abs(r.power - 120) <= 8)
    #expect(r.maxLevel <= 34)                       // 120 / (0.05 × 80) = 30; never anywhere near 40+
    #expect(r.commands <= 12)
}

@Test func powerControllerLearnsADifferentGain() {
    var c = PowerResistanceController()
    let r = simulate(target: 150, trueGain: 0.04, cadence: 75, seconds: 90, controller: &c)
    #expect(abs(r.power - 150) <= 10)
    #expect(abs(c.gain - 0.04) < 0.006)
}

@Test func powerControllerFollowsTargetAndCadenceChanges() {
    var c = PowerResistanceController()
    _ = simulate(target: 100, trueGain: 0.05, cadence: 70, seconds: 40, controller: &c)
    let r = simulate(target: 180, trueGain: 0.05, cadence: 90, seconds: 40, controller: &c, startLevel: 29)
    #expect(abs(r.power - 180) <= 10)
}

@Test func powerControllerIdlesWithoutTargetOrPedalling() {
    var c = PowerResistanceController()
    for _ in 0..<20 {
        #expect(c.update(targetWatts: nil, power: 50, cadence: 80, reportedLevel: 20) == nil)
        #expect(c.update(targetWatts: 150, power: 0, cadence: 5, reportedLevel: 20) == nil)
    }
}

@Test func powerControllerStepsAreLimited() {
    var c = PowerResistanceController()
    let first = c.update(targetWatts: 400, power: 60, cadence: 60, reportedLevel: 20)
    #expect(first == 24)                            // wants 133, capped at +4 per second
}

@Test func resistanceEncodings() {
    #expect(ResistanceEncoding.le16Raw.payload(level: 20) == Data([0x04, 0x64, 0x00]))
    #expect(ResistanceEncoding.le16Raw.payload(level: 80) == Data([0x04, 0x90, 0x01]))
    #expect(ResistanceEncoding.be16Raw.payload(level: 20) == Data([0x04, 0x00, 0x64]))
    #expect(ResistanceEncoding.oneByteRaw.payload(level: 20) == Data([0x04, 0x64]))
    #expect(ResistanceEncoding.oneByteRaw.payload(level: 80) == Data([0x04, 0xFF]))
    #expect(ResistanceEncoding.le16Level.payload(level: 35) == Data([0x04, 0x23, 0x00]))
    #expect(ResistanceEncoding.be16Level.payload(level: 35) == Data([0x04, 0x00, 0x23]))
    #expect(ResistanceEncoding.oneByteLevel.payload(level: 35) == Data([0x04, 0x23]))
    #expect(FTMS.ControlPoint.rawPayload(Data([0x04, 0x01])).encoded == Data([0x04, 0x01]))
}

@Test func r_q002ResistanceWritesMatchTheBench() {
    // From the user's calibration log: these two writes made the bike report 20 and 35.
    #expect(ResistanceEncoding.le16Level.payload(level: 20) == Data([0x04, 0x14, 0x00]))
    #expect(ResistanceEncoding.le16Level.payload(level: 35) == Data([0x04, 0x23, 0x00]))
    #expect(ResistanceEncoding.allCases.first == .le16Level)
}

@Test func powerControllerActsEverySecond() {
    var c = PowerResistanceController()
    var levels: [Int] = []
    var level = 20
    for _ in 0..<5 {
        if let n = c.update(targetWatts: 150, power: 80, cadence: 80, reportedLevel: level) { level = n; levels.append(n) }
    }
    #expect(levels == [24, 28, 32, 36, 38])         // 150 / (0.05 × 80) = 37.5, at most 4 levels per second
}

@Test func resistanceSettingsRoundTripAndClamp() {
    var s = ResistanceControlSettings()
    s.maxStep = 99; s.hysteresis = 0; s.initialGain = 5; s.calibrateAfter = 0; s.minCadence = 500
    let back = ResistanceControlSettings.decode(s.encoded())
    #expect(back.maxStep == 10 && back.hysteresis == 0.3 && back.initialGain == 0.10)
    #expect(back.calibrateAfter == 4 && back.minCadence == 40)
    #expect(ResistanceControlSettings.decode(Data()) == ResistanceControlSettings())
}

@Test func powerControllerUsesSettings() {
    var s = ResistanceControlSettings()
    s.maxStep = 2
    var c = PowerResistanceController(settings: s)
    #expect(c.update(targetWatts: 400, power: 60, cadence: 60, reportedLevel: 20) == 22)
    var fixed = ResistanceControlSettings(); fixed.learnsGain = false; fixed.initialGain = 0.04
    var f = PowerResistanceController(settings: fixed)
    for _ in 0..<30 { _ = f.update(targetWatts: 100, power: 20, cadence: 80, reportedLevel: 30) }
    #expect(f.gain == 0.04)
}

// MARK: - Loops

@Test func workoutLoopsFlattenAndRoundTrip() throws {
    let on = Segment(duration: 30, startIntensity: 120)
    let off = Segment(duration: 90, startIntensity: 50)
    let warm = Segment(duration: 300, startIntensity: 55)
    let items: [WorkoutItem] = [.segment(warm), .loop(count: 3, items: [.segment(on), .segment(off)]), .segment(warm)]
    #expect(WorkoutItem.flatten(items) == [warm, on, off, on, off, on, off, warm])
    let data = try JSONEncoder().encode(items)
    #expect(try JSONDecoder().decode([WorkoutItem].self, from: data) == items)
    #expect(WorkoutItem.issues(items).isEmpty)
    #expect(!WorkoutItem.issues([.loop(count: 3, items: [])]).isEmpty)
    #expect(!WorkoutItem.issues([.loop(count: 1, items: [.segment(on)])]).isEmpty)
    #expect(WorkoutItem.flatten([.loop(count: 1000, items: [.segment(on)])]).count == 99)
}

@Test func nestedLoops() throws {
    let on = Segment(duration: 30, startIntensity: 120)
    let off = Segment(duration: 30, startIntensity: 50)
    let rest = Segment(duration: 180, startIntensity: 40)
    // 2 sets of (3 × (on + off)) with a rest after each set
    let set: WorkoutItem = .loop(count: 3, items: [.segment(on), .segment(off)])
    let items: [WorkoutItem] = [.loop(count: 2, items: [set, .segment(rest)])]
    let flat = WorkoutItem.flatten(items)
    #expect(flat.count == 2 * (3 * 2 + 1))
    #expect(flat[6] == rest && flat[13] == rest)
    #expect(WorkoutItem.expandedCount(items) == flat.count)
    #expect(WorkoutItem.issues(items).isEmpty)
    #expect(try JSONDecoder().decode([WorkoutItem].self, from: JSONEncoder().encode(items)) == items)
    // An empty loop deep inside is found; huge expansions are reported and capped.
    #expect(!WorkoutItem.issues([.loop(count: 2, items: [.loop(count: 2, items: [])])]).isEmpty)
    let huge: [WorkoutItem] = [.loop(count: 99, items: [.loop(count: 99, items: [.segment(on)])])]
    #expect(!WorkoutItem.issues(huge).isEmpty)
    #expect(WorkoutItem.flatten(huge).count == WorkoutItem.maxSegments)
}

@Test func guidedAdviceIsStableAndDoesNotClimb() {
    var c = PowerResistanceController()
    var advice: [Int?] = []
    for _ in 0..<6 { advice.append(c.advise(targetWatts: 150, power: 80, cadence: 80, reportedLevel: 20)) }
    #expect(advice.allSatisfy { $0 == 38 })               // 150 / (0.05 × 80) = 37.5; same advice while the bike stays at 20
    #expect(c.advise(targetWatts: 150, power: 150, cadence: 80, reportedLevel: 37) == nil)
    #expect(c.advise(targetWatts: nil, power: 150, cadence: 80, reportedLevel: 37) == nil)
}

@Test func oldSettingsWithMissingKeysKeepTheirValues() {
    let json = Data(#"{"maxStep": 6}"#.utf8)
    let s = ResistanceControlSettings.decode(json)
    #expect(s.maxStep == 6 && s.hysteresis == 0.6 && s.learnsGain)
}

// MARK: - Calories

/// One hour at 100 W: 360 kJ x 0.001315 + 3600 s x 0.01955 = 543.78, rounded down.
@Test func workoutEnergyFollowsTheModel() {
    let hour = Workout(id: "t", title: "t", summary: "", goal: .endurance, difficulty: 1,
                       segments: [Segment(duration: 3600, startIntensity: 50)])
    #expect(hour.estimatedKilocalories(ftp: 200) == 543)
}

/// Pins the effort tables of the seven workouts restored on 30 Dec 2026: length, energy at an FTP of 110 W, first steps.
@Test func restoredWorkoutsKeepTheirEffortTables() throws {
    let expected: [(id: String, minutes: Int, kcal: Int, watts: [Int])] = [
        ("fat.burning30", 30, 201, [28, 33, 39]), ("cad.wake30", 30, 221, [61, 63, 64]),
        ("fat.continuous45", 45, 318, [55, 61]), ("str.sprint15", 15, 113, [55, 61]),
        ("end.pyramid35", 35, 242, [39, 44, 50]), ("hiit.challenge30", 30, 217, [39, 44, 50]),
        ("end.pyramid30e", 30, 230, [55, 61, 66])]
    for e in expected {
        let w = try #require(BuiltInWorkouts.all.first { $0.id == e.id }, "\(e.id)")
        #expect(w.totalDuration == Double(e.minutes * 60), "\(e.id) duration")
        #expect(w.estimatedKilocalories(ftp: 110) == e.kcal, "\(e.id)")
        #expect(w.segments.prefix(e.watts.count).map { PowerMath.watts(percent: $0.startIntensity, ftp: 110) } == e.watts, "\(e.id)")
    }
}

@Test func calorieEstimatesOfAllWorkoutsAreSane() {
    for w in BuiltInWorkouts.all {
        let perMinute = Double(w.estimatedKilocalories(ftp: 110)) / (w.totalDuration / 60)
        #expect((3...13).contains(perMinute), "\(w.title): \(perMinute) kcal/min")
    }
}

@Test func rideCaloriesIncludeTheRestingShare() {
    #expect(PowerMath.kilocalories(joules: 0, seconds: 3600).rounded() == 70)           // 1.17 kcal per minute
    #expect(PowerMath.kilocalories(joules: 360_000, seconds: 3600).rounded() == 544)    // 100 W for an hour
}

@Suite("Stored settings")
struct StoredSettingsTests {
    @Test func encodingTheSameValueGivesTheSameBytes() {
        // The profile store and the sync compare saved data, so the key order must not change between encodes.
        var profile = UserProfile(name: "Rider")
        profile.favorites = ["a", "b"]
        let first = profile.encoded()
        for _ in 0..<20 { #expect(profile.encoded() == first) }
    }

    @Test func emptyOrBrokenDataGivesDefaults() {
        #expect(PowerSteps.load(from: nil) == PowerSteps())
        #expect(PowerSteps.load(from: Data("nonsense".utf8)) == PowerSteps())
        #expect(TreadmillLimits.load(from: Data()) == TreadmillLimits())
        #expect(UserProfile.load(from: Data()) == UserProfile())
    }

    @Test func roundTripsAndNormalizes() {
        var steps = PowerSteps()
        steps.stepWatts = 25
        #expect(PowerSteps.load(from: steps.encoded()).stepWatts == 25)
        steps.stepWatts = 9_999                       // outside the allowed range: pulled back when loaded
        #expect(PowerSteps.load(from: steps.encoded()).stepWatts == PowerSteps.stepRange.upperBound)
    }
}

@Suite("Segment file format")
struct SegmentFormatTests {
    @Test func savedKeysKeepTheirOriginalNames() throws {
        let data = try JSONEncoder().encode(Segment(duration: 60, startIntensity: 70, endIntensity: 80))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"startPercentFTP\""))
        #expect(text.contains("\"endPercentFTP\""))
        #expect(!text.contains("Intensity"))
        let back = try JSONDecoder().decode(Segment.self, from: data)
        #expect(back.startIntensity == 70)
        #expect(back.endIntensity == 80)
    }
}
