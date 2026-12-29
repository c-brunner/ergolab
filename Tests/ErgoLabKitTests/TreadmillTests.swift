// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
@testable import ErgoLabKit

@Suite struct TreadmillTests {
    @Test func calculatesElevationFromSpeedAndIncline() {
        // 10 minutes at 6 km/h and 5 % = 600 s x 1.667 m/s x 0.05 = 50 m up, then 5 minutes at -2 % = 10 m down
        let up = Array(repeating: RideSample(speedKmh: 6, inclinePercent: 5), count: 600)
        let down = Array(repeating: RideSample(speedKmh: 6, inclinePercent: -2), count: 300)
        let flat = Array(repeating: RideSample(speedKmh: 6, inclinePercent: 0), count: 60)
        let ride = RideRecording(start: TestData.start, samples: up + down + flat,
                                 calories: 100, sport: .running)
        #expect(abs(ride.elevation.ascent - 50) < 0.01)
        #expect(abs(ride.elevation.descent - 10) < 0.01)
        #expect(RideSample(speedKmh: 6).elevationDelta == 0)               // no incline reported
        #expect(FitEncoder.crc16([UInt8](FitEncoder.encode(ride))) == 0)  // the file with altitude and ascent is still valid
    }

    @Test func parsesTypedPace() {
        #expect(RunMath.speedKmh(paceText: "6:00") == 10.0)
        #expect(RunMath.speedKmh(paceText: "5:30") == 10.91)
        #expect(RunMath.speedKmh(paceText: "6") == 10.0)
        #expect(RunMath.speedKmh(paceText: "5:3") == nil)     // seconds need two digits
        #expect(RunMath.speedKmh(paceText: "5:75") == nil)
        #expect(RunMath.speedKmh(paceText: "1:00") == nil)    // faster than 2:00/km is not a threshold pace
        #expect(RunMath.speedKmh(paceText: "") == nil)
        #expect(RunMath.pace(speedKmh: 10) == "6:00")
    }

    @Test func parsesTreadmillData() {
        // flags 0x010C: speed present (bit 0 clear), distance, incline, heart rate
        let bytes: [UInt8] = [0x0C, 0x01, 0xE8, 0x03, 0xD2, 0x04, 0x00, 0x19, 0x00, 0x00, 0x00, 0x8C]
        let s = FTMS.parseTreadmillData(Data(bytes))
        #expect(s?.speedKmh == 10.0)
        #expect(s?.distanceMeters == 1234)
        #expect(s?.inclinePercent == 2.5)
        #expect(s?.heartRate == 140)
    }

    @Test func treadmillDataDropsUnavailableValuesAndRejectsTruncation() {
        // incline 0x7FFF = not available, heart rate 0 = no strap
        let bytes: [UInt8] = [0x08, 0x01, 0x10, 0x27, 0xFF, 0x7F, 0x00, 0x00, 0x00]
        let s = FTMS.parseTreadmillData(Data(bytes))
        #expect(s?.speedKmh == 100.0)
        #expect(s?.inclinePercent == nil)
        #expect(s?.heartRate == nil)
        #expect(FTMS.parseTreadmillData(Data([0x0C, 0x01, 0xE8])) == nil)
    }

    @Test func encodesSpeedAndInclinationCommands() {
        #expect(FTMS.ControlPoint.setTargetSpeed(10.5).encoded == Data([0x02, 0x1A, 0x04]))      // 1050 = 0x041A
        #expect(FTMS.ControlPoint.setTargetInclination(2.5).encoded == Data([0x03, 0x19, 0x00]))
        #expect(FTMS.ControlPoint.setTargetInclination(-1.5).encoded == Data([0x03, 0xF1, 0xFF])) // -15 = 0xFFF1
    }

    @Test func featuresIncludeTreadmillTargets() {
        // target settings: speed (bit 0) and inclination (bit 1)
        let data = Data([0x08, 0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00])
        let f = FTMS.parseFeatures(data)
        #expect(f?.inclination == true)
        #expect(f?.targetSpeed == true && f?.targetInclination == true)
        #expect(f?.targetPower == false)
    }

    @Test func workoutsWithoutSportAreCyclingAndRunsRoundTrip() throws {
        let old = #"{"id":"x","title":"T","summary":"","goal":"endurance","difficulty":2,"segments":[{"duration":60,"startPercentFTP":50,"endPercentFTP":50,"mode":"targeted"}]}"#
        let w = try JSONDecoder().decode(Workout.self, from: Data(old.utf8))
        #expect(w.sport == .cycling)
        let run = Workout(id: "run.t", title: "R", summary: "", goal: .endurance, difficulty: 2,
                          segments: [Segment(duration: 60, startIntensity: 80, inclinePercent: 1.5)], sport: .running)
        let back = try JSONDecoder().decode(Workout.self, from: try JSONEncoder().encode(run))
        #expect(back == run)
        #expect(back.segments[0].inclinePercent == 1.5)
    }

    @Test func engineTargetsSpeedAndInclineForRunningWorkouts() {
        let w = Workout(id: "run.t", title: "R", summary: "", goal: .hiit, difficulty: 3,
                        segments: [Segment(duration: 60, startIntensity: 100, inclinePercent: 2),
                                   Segment(duration: 60, startIntensity: 120),
                                   Segment(duration: 60, startIntensity: 60, mode: .free)], sport: .running)
        var e = WorkoutEngine(workout: w, ftp: 200, thresholdSpeedKmh: 10)
        #expect(e.state.targetWatts == nil)
        #expect(e.state.targetSpeedKmh == 10.0)
        #expect(e.state.targetIncline == 2)
        e.advance(by: 56)
        let next = e.upcoming(within: 5)
        #expect(next?.targetSpeedKmh == 12.0)
        #expect(next?.targetIncline == 0)
        e.advance(by: 10)
        #expect(e.state.targetSpeedKmh == 12.0)
        e.advance(by: 60)
        #expect(e.state.targetSpeedKmh == nil && e.state.targetIncline == nil)   // free segment
    }

    @Test func cyclingEngineHasNoSpeedTargets() {
        let w = Workout(id: "c", title: "C", summary: "", goal: .endurance, difficulty: 2,
                        segments: [Segment(duration: 60, startIntensity: 50)])
        let e = WorkoutEngine(workout: w, ftp: 200)
        #expect(e.state.targetWatts == 100)
        #expect(e.state.targetSpeedKmh == nil)
    }

    @Test func runningZonesAndMaths() {
        #expect(IntensityZone(intensityPercent: 70, sport: .running) == .recovery)
        #expect(IntensityZone(intensityPercent: 100, sport: .running) == .threshold)
        #expect(IntensityZone(intensityPercent: 130, sport: .running) == .neuromuscular)
        #expect(IntensityZone(intensityPercent: 100, sport: .cycling) == .threshold)
        #expect(RunMath.speedKmh(percent: 95, threshold: 10.5) == 10.0)
        #expect(RunMath.pace(speedKmh: 12) == "5:00")
        #expect(RunMath.pace(speedKmh: 10) == "6:00")
        #expect(RunMath.pace(speedKmh: 0) == nil)
        // 10 km/h level, 70 kg, one hour: about 770 kcal with the ACSM equation
        let kcal = RunMath.kilocalories(speedKmh: 10, inclinePercent: 0, weightKg: 70, seconds: 3600)
        #expect(abs(kcal - 773) < 5)
        #expect(RunMath.kilocalories(speedKmh: 10, inclinePercent: 5, weightKg: 70, seconds: 3600) > kcal)
    }

    @Test func profilesKeepThresholdSpeed() throws {
        let old = #"{"name":"A","weightKg":70,"heightCm":180,"ftp":200}"#
        #expect(try JSONDecoder().decode(UserProfile.self, from: Data(old.utf8)).thresholdSpeedKmh == 10)
        var p = UserProfile(); p.thresholdSpeedKmh = 11.5
        #expect(try JSONDecoder().decode(UserProfile.self, from: try JSONEncoder().encode(p)).thresholdSpeedKmh == 11.5)
    }
}

@Suite struct QuickStepsTests {
    @Test func inclineStopsAreMultiplesOfTwoAndAHalf() {
        let stops = QuickSteps.inclines(in: -6...40)
        #expect(stops.first == -5 && stops.last == 40 && stops.count == 19)
        #expect(stops.contains(0) && stops.contains(2.5) && stops.contains(-2.5))
        #expect(QuickSteps.inclines(in: 0...15) == [0, 2.5, 5, 7.5, 10, 12.5, 15])
        #expect(QuickSteps.inclines(in: -6...(-5.5)).isEmpty)
    }

    @Test func speedStopsAreWholeKilometresFromOne() {
        #expect(QuickSteps.speeds(in: 0...20) == (1...20).map(Double.init))
        #expect(QuickSteps.speeds(in: 1.49...20).first == 2)            // the reported minimum is not a whole step
        #expect(QuickSteps.speeds(in: 0...16.4).last == 16)
        #expect(QuickSteps.speeds(in: 0...0.8).isEmpty)
    }

    @Test func nearestStop() {
        let stops = QuickSteps.speeds(in: 0...20)
        #expect(QuickSteps.nearestIndex(of: 7.4, in: stops) == 6)       // 7 km/h
        #expect(QuickSteps.nearestIndex(of: 7.6, in: stops) == 7)       // 8 km/h
        #expect(QuickSteps.nearestIndex(of: 99, in: stops) == 19)
        #expect(QuickSteps.nearestIndex(of: 3, in: []) == nil)
    }
}

@Suite struct TreadmillLimitsTests {
    @Test func defaultsFollowTheNordicTrack() {
        let l = TreadmillLimits()
        #expect(l.speedRange() == 0...20)
        #expect(l.inclineRange() == -6...40)
        #expect(WorkoutValidation.inclineRange == -6...40)
    }

    @Test func riderLimitsBeatReportedBeatStoredBeatDefault() {
        var l = TreadmillLimits()
        l.lastReportedSpeed = 1...18
        #expect(l.speedRange() == 1...18)                              // last reported
        #expect(l.speedRange(reported: 0...16) == 0...16)              // live report
        l.speedMax = 12
        #expect(l.speedRange(reported: 0...16) == 0...12)              // rider's own, one side
        l.speedMin = 2
        #expect(l.speedRange(reported: 0...16) == 2...12)
        l.resetOverrides()
        #expect(!l.hasOverrides && l.speedRange(reported: 0...16) == 0...16)
    }

    @Test func nonsenseFallsBackToTheDefault() {
        var l = TreadmillLimits()
        l.inclineMin = 20; l.inclineMax = 5                            // crossed
        #expect(l.inclineRange() == -6...40)
        l.inclineMin = -100; l.inclineMax = 500                        // outside what the screen allows
        #expect(l.inclineRange() == TreadmillLimits.inclineBounds)
    }

    @Test func survivesEncoding() {
        var l = TreadmillLimits()
        l.speedMax = 15; l.lastReportedIncline = -6...40
        #expect(TreadmillLimits.load(from: l.encoded()) == l)
        #expect(TreadmillLimits.load(from: nil) == TreadmillLimits())
    }

    @Test func runImportRespectsTheInclineLimit() throws {
        let v = 10.0 / 3.6
        let points = (0..<600).map { t in
            ActivityData.Point(time: Double(t), power: nil, speed: v, altitude: Double(t) * v * 0.12, distance: Double(t) * v)
        }
        let perSecond = ActivityData(points: points, sport: .running).runPerSecond()
        let free = try RideToWorkout.runSegments(perSecond: perSecond, thresholdSpeedKmh: 10)
        let capped = try RideToWorkout.runSegments(perSecond: perSecond, thresholdSpeedKmh: 10, inclineRange: -6...8)
        #expect(free.allSatisfy { abs(($0.inclinePercent ?? 0) - 12) <= 0.5 })
        #expect(capped.allSatisfy { ($0.inclinePercent ?? 0) == 8 })
    }
}

@Suite struct RunImportTests {
    /// 10 minutes level, then 10 minutes climbing 5 %, all at 10 km/h.
    private func climbingRun() -> ActivityData {
        let v = 10.0 / 3.6
        let points = (0..<1200).map { t -> ActivityData.Point in
            let climbing = max(t - 600, 0)
            return .init(time: TestData.startSeconds + Double(t), power: nil, speed: v,
                         altitude: 100 + Double(climbing) * v * 0.05, distance: Double(t) * v)
        }
        return ActivityData(points: points, sport: .running)
    }

    @Test func climbsBecomeIncline() throws {
        let a = climbingRun()
        #expect(a.isRun && a.hasSpeed && a.hasAltitude && !a.hasPower)
        let segments = try RideToWorkout.runSegments(perSecond: a.runPerSecond(), thresholdSpeedKmh: 10)
        let first = try #require(segments.first), last = try #require(segments.last)
        #expect(abs(first.startIntensity - 100) <= 1)
        #expect((first.inclinePercent ?? 0) == 0)
        #expect(abs(last.startIntensity - 100) <= 1)
        #expect(abs((last.inclinePercent ?? 0) - 5) <= 0.5)
        let total: TimeInterval = segments.map(\.duration).reduce(0, +)
        #expect(abs(total - 1200) <= 5)
        // 600 s x 2.78 m/s x 5 % = 83 m
        let climbed = RunMath.ascent(segments: segments, thresholdSpeedKmh: 10)
        #expect(abs(climbed - 83) <= 10)
    }

    @Test func descentsBecomeNegativeIncline() throws {
        let v = 8.0 / 3.6
        let points = (0..<600).map { t in
            ActivityData.Point(time: TestData.startSeconds + Double(t), power: nil, speed: v,
                               altitude: 200 - Double(t) * v * 0.03, distance: Double(t) * v)
        }
        let a = ActivityData(points: points, sport: .running)
        let segments = try RideToWorkout.runSegments(perSecond: a.runPerSecond(), thresholdSpeedKmh: 10)
        #expect(segments.allSatisfy { abs(($0.inclinePercent ?? 0) + 3) <= 0.5 })
        #expect(segments.allSatisfy { abs($0.startIntensity - 80) <= 1 })
    }

    @Test func withoutAltitudeEveryStepIsLevel() throws {
        let points = (0..<300).map { t in
            ActivityData.Point(time: Double(t), power: nil, speed: 3, altitude: nil, distance: nil)
        }
        let a = ActivityData(points: points, sport: .running)
        let segments = try RideToWorkout.runSegments(perSecond: a.runPerSecond(), thresholdSpeedKmh: 10)
        #expect(!a.hasAltitude)
        #expect(segments.allSatisfy { $0.inclinePercent == nil })
    }

    @Test func speedFromDistanceWhenTheFileHasNoSpeed() {
        let points = (0..<120).map { t in
            ActivityData.Point(time: Double(t), power: nil, speed: nil, altitude: nil, distance: Double(t) * 3)   // 10.8 km/h
        }
        let perSecond = ActivityData(points: points, sport: .running).runPerSecond()
        #expect(abs(perSecond[10].speedKmh - 10.8) < 0.01)
    }

    @Test func ownFitExportOfARunReadsBackAsARun() throws {
        let samples = (0..<300).map { _ in RideSample(speedKmh: 10, heartRate: 140, inclinePercent: 4) }
        let rec = TestData.recording(samples, calories: 100, sport: .running)
        let a = try FitDecoder.decode(FitEncoder.encode(rec))
        #expect(a.sport == .running && a.isRun && a.hasAltitude)
        let climbed = (a.points.last?.altitude ?? 0) - (a.points.first?.altitude ?? 0)
        #expect(abs(climbed - 300 * 10 / 3.6 * 0.04) < 1)          // 33 m
        let segments = try RideToWorkout.runSegments(perSecond: a.runPerSecond(), thresholdSpeedKmh: 10)
        #expect(segments.allSatisfy { abs(($0.inclinePercent ?? 0) - 4) <= 0.5 })
    }

    @Test func tcxRunWithSpeedAndAltitude() throws {
        let xml = """
        <TrainingCenterDatabase><Activities><Activity Sport="Running"><Lap><Track>
         <Trackpoint><Time>2026-11-01T10:00:00Z</Time><AltitudeMeters>100.5</AltitudeMeters><DistanceMeters>0</DistanceMeters>
          <Extensions><ns3:TPX><ns3:Speed>2.5</ns3:Speed></ns3:TPX></Extensions></Trackpoint>
         <Trackpoint><Time>2026-11-01T10:00:01Z</Time><AltitudeMeters>100.6</AltitudeMeters><DistanceMeters>2.5</DistanceMeters>
          <Extensions><ns3:TPX><ns3:Speed>2.5</ns3:Speed></ns3:TPX></Extensions></Trackpoint>
        </Track></Lap></Activity></Activities></TrainingCenterDatabase>
        """
        let a = try TcxDecoder.decode(Data(xml.utf8))
        #expect(a.sport == .running && a.isRun)
        #expect(a.points.map(\.speed) == [2.5, 2.5])
        #expect(a.points.map(\.altitude) == [100.5, 100.6])
        #expect(a.points.map(\.distance) == [0, 2.5])
    }

    @Test func aRideWithPowerStaysARide() {
        let a = ActivityData(points: [.init(time: 0, power: 150, speed: 8, distance: 8)], sport: nil)
        #expect(!a.isRun)
    }
}

@Suite struct RunRecordingTests {
    private func run(_ seconds: Int, kmh: Double = 10) -> RideRecording {
        RideRecording(start: TestData.start,
                      samples: (0..<seconds).map { _ in RideSample(speedKmh: kmh, heartRate: 140, inclinePercent: 1.5) },
                      calories: 700, sport: .running)
    }

    @Test func runsExportAsFitWithoutPower() throws {
        let data = FitEncoder.encode(run(120))
        #expect(data.dropFirst(8).starts(with: Array(".FIT".utf8)))
        let activity = try FitDecoder.decode(data)
        #expect(!activity.hasPower)
    }

    @Test func runStatsUseSpeedForTrainingStress() {
        let stats = RideStats.from(recording: run(3600), ftp: 200, thresholdSpeedKmh: 10)
        #expect(stats.avgPower == nil && stats.normalizedPower == nil)
        #expect(abs((stats.tss ?? 0) - 100) < 1)                 // an hour at threshold speed = 100
        #expect(abs(stats.distanceMeters - 10_000) < 1)
        #expect(stats.avgHeartRate == 140)
        let easy = RideStats.from(recording: run(3600, kmh: 7), ftp: 200, thresholdSpeedKmh: 10)
        #expect((easy.tss ?? 0) < 60)
    }

    @Test func draftsRememberTheSport() {
        let w = Workout(id: "run.t", title: "R", summary: "", goal: .endurance, difficulty: 2,
                        segments: [Segment(duration: 60, startIntensity: 80)], sport: .running)
        let d = RideDraft(workout: w, ftp: 200, start: Date(), samples: [], calories: 0, thresholdSpeedKmh: 10.5)
        #expect(d.recording.sport == .running)
        #expect(RideDraft.decode(d.encoded()!)?.thresholdSpeedKmh == 10.5)
    }
}

@Suite struct RunningCatalogueTests {
    @Test func idsAreUniqueAndAllWorkoutsAreRunning() {
        let ids = BuiltInWorkouts.everything.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(BuiltInWorkouts.running.allSatisfy { $0.sport == .running && $0.id.hasPrefix("run.") })
        #expect(BuiltInWorkouts.all.allSatisfy { $0.sport == .cycling })
        #expect(BuiltInWorkouts.freeRun.sport == .running)
    }

    @Test func everyRunIsValidAndSpeedsAreSensible() {
        for w in BuiltInWorkouts.running {
            #expect(WorkoutValidation.issues(title: w.title, segments: w.segments).isEmpty, "\(w.id)")
            #expect(w.totalDuration >= 15 * 60 && w.totalDuration <= 70 * 60, "\(w.id)")
            for s in w.segments {
                let kmh = RunMath.speedKmh(percent: s.averageIntensity, threshold: 10)
                #expect(kmh >= 3.5 && kmh <= 14, "\(w.id) \(kmh)")
                #expect((s.inclinePercent ?? 0) >= 0 && (s.inclinePercent ?? 0) <= 10, "\(w.id)")
            }
        }
    }

    @Test func vo2SessionsHaveTheirRepeats() throws {
        func hard(_ id: String, above percent: Double) throws -> [Segment] {
            let w = try #require(BuiltInWorkouts.running.first { $0.id == id })
            return w.segments.filter { $0.startIntensity >= percent }
        }
        #expect(try hard("run.norwegian4x4", above: 90).map(\.duration) == Array(repeating: 240, count: 4))
        #expect(try hard("run.long4x8", above: 90).map(\.duration) == Array(repeating: 480, count: 4))
        #expect(try hard("run.thirty30", above: 90).map(\.duration) == Array(repeating: 30, count: 20))
        #expect(try hard("run.km5x1", above: 90).map(\.distanceMeters) == Array(repeating: 1000, count: 5))
        #expect(try hard("run.six3", above: 90).map(\.duration) == Array(repeating: 180, count: 6))
        #expect(try hard("run.hillreps43", above: 90).map(\.inclinePercent) == Array(repeating: 6, count: 8))
    }

    @Test func everyRunningCategoryHasWorkouts() {
        for goal in BuiltInWorkouts.browsableGoals(for: .running) {
            #expect(!BuiltInWorkouts.workouts(for: goal, sport: .running).isEmpty, "\(goal.title)")
        }
        #expect(BuiltInWorkouts.browsableGoals(for: .cycling) == WorkoutGoal.browsable)
    }

    @Test func runLoopsAreFoundToo() {
        let hills = BuiltInWorkouts.running.first { $0.id == "run.hills35" }!
        let items = WorkoutItem.compress(hills.segments)
        #expect(WorkoutItem.flatten(items) == hills.segments)
        #expect(items.contains { $0.isLoop })
    }

    @Test func energyEstimateUsesWeightAndIncline() {
        let flat = BuiltInWorkouts.running.first { $0.id == "run.easy45" }!
        let light = flat.estimatedKilocalories(profile: UserProfile(weightKg: 60))
        let heavy = flat.estimatedKilocalories(profile: UserProfile(weightKg: 90))
        #expect(heavy > light && light > 200)
    }
}

@Suite struct TreadmillControlPlanTests {
    @Test func sendsTargetsOnceAndAgainWhenTheyChange() {
        var plan = TreadmillControlPlan()
        let first = plan.commands(targetSpeedKmh: 8, targetInclinePercent: 2)
        #expect(first.speedKmh == 8)
        #expect(first.inclinePercent == 2)
        let repeated = plan.commands(targetSpeedKmh: 8, targetInclinePercent: 2)
        #expect(repeated.isEmpty)
        let changed = plan.commands(targetSpeedKmh: 10, targetInclinePercent: 2)
        #expect(changed.speedKmh == 10)
        #expect(changed.inclinePercent == nil)
    }

    @Test func rampSteps_belowTheToleranceAreNotSent() {
        var plan = TreadmillControlPlan()
        _ = plan.commands(targetSpeedKmh: 8.0, targetInclinePercent: nil)
        let tiny = plan.commands(targetSpeedKmh: 8.05, targetInclinePercent: nil)
        #expect(tiny.isEmpty)
        let step = plan.commands(targetSpeedKmh: 8.2, targetInclinePercent: nil)
        #expect(step.speedKmh == 8.2)
    }

    @Test func freeSegmentsSendNothing() {
        var plan = TreadmillControlPlan()
        let due = plan.commands(targetSpeedKmh: nil, targetInclinePercent: nil)
        #expect(due.isEmpty)
    }

    @Test func resendSendsTheSameTargetsAgain() {
        var plan = TreadmillControlPlan()
        _ = plan.commands(targetSpeedKmh: 9, targetInclinePercent: 1)
        plan.resend()
        let due = plan.commands(targetSpeedKmh: 9, targetInclinePercent: 1)
        #expect(due.speedKmh == 9)
        #expect(due.inclinePercent == 1)
    }

    @Test func pickInsideATargetOverridesIt() {
        var plan = TreadmillControlPlan()
        _ = plan.commands(targetSpeedKmh: 8, targetInclinePercent: 2)
        plan.noteSpeedPick(targetSpeedKmh: 8)
        #expect(plan.speedOverridden)
        #expect(!plan.inclineOverridden)
        #expect(plan.isOverriding)
        // A new segment (resend) must not take the speed back, but still sets the incline.
        plan.resend()
        let due = plan.commands(targetSpeedKmh: 12, targetInclinePercent: 4)
        #expect(due.speedKmh == nil)
        #expect(due.inclinePercent == 4)
    }

    @Test func inclineOverrideLeavesSpeedToTheWorkout() {
        var plan = TreadmillControlPlan()
        _ = plan.commands(targetSpeedKmh: 8, targetInclinePercent: 2)
        plan.noteInclinePick(targetInclinePercent: 2)
        #expect(plan.inclineOverridden)
        #expect(!plan.speedOverridden)
        let due = plan.commands(targetSpeedKmh: 9, targetInclinePercent: 5)
        #expect(due.speedKmh == 9)
        #expect(due.inclinePercent == nil)
    }

    @Test func pickInAFreeSegmentOverridesNothing() {
        var plan = TreadmillControlPlan()
        plan.noteSpeedPick(targetSpeedKmh: nil)
        plan.noteInclinePick(targetInclinePercent: nil)
        #expect(!plan.isOverriding)
        let due = plan.commands(targetSpeedKmh: 7, targetInclinePercent: 1)
        #expect(due.speedKmh == 7)
        #expect(due.inclinePercent == 1)
    }

    @Test func followWorkoutSendsTheCurrentTargetsAgain() {
        var plan = TreadmillControlPlan()
        _ = plan.commands(targetSpeedKmh: 8, targetInclinePercent: 2)
        plan.noteSpeedPick(targetSpeedKmh: 8)
        plan.noteInclinePick(targetInclinePercent: 2)
        let blocked = plan.commands(targetSpeedKmh: 8, targetInclinePercent: 2)
        #expect(blocked.isEmpty)
        plan.followWorkout()
        #expect(!plan.isOverriding)
        let due = plan.commands(targetSpeedKmh: 8, targetInclinePercent: 2)
        #expect(due.speedKmh == 8)
        #expect(due.inclinePercent == 2)
    }

    @Test func overrideSurvivesRampTargetsUntilFollowing() {
        var plan = TreadmillControlPlan()
        plan.noteSpeedPick(targetSpeedKmh: 8)
        var sent = 0
        for step in 0..<10 {
            let target = 8.0 + Double(step)
            if plan.commands(targetSpeedKmh: target, targetInclinePercent: nil).speedKmh != nil { sent += 1 }
        }
        #expect(sent == 0)
    }
}

@Suite struct QuickStepWidthTests {
    @Test func defaultWidthsMatchTheOriginalSteps() {
        let limits = TreadmillLimits()
        #expect(limits.speedStepWidth == 1)
        #expect(limits.inclineStepWidth == 2.5)
        #expect(!limits.hasOverrides)
    }

    @Test func customWidthsChangeTheStops() {
        #expect(QuickSteps.speeds(in: 0...3, step: 0.5) == [0.5, 1, 1.5, 2, 2.5, 3])
        #expect(QuickSteps.speeds(in: 0...20, step: 5) == [5, 10, 15, 20])
        #expect(QuickSteps.inclines(in: 0...3, step: 0.5) == [0, 0.5, 1, 1.5, 2, 2.5, 3])
        #expect(QuickSteps.inclines(in: -2...2, step: 1) == [-2, -1, 0, 1, 2])
        #expect(QuickSteps.speeds(in: 0...20, step: 0).isEmpty)
    }

    @Test func widthsAreStoredClampedAndReset() {
        var limits = TreadmillLimits()
        limits.speedStep = 0.5
        limits.inclineStep = 1
        #expect(limits.hasOverrides)
        let back = TreadmillLimits.load(from: limits.encoded())
        #expect(back.speedStepWidth == 0.5)
        #expect(back.inclineStepWidth == 1)
        limits.speedStep = 99
        limits.inclineStep = 0
        #expect(limits.speedStepWidth == 5)
        #expect(limits.inclineStepWidth == 0.5)
        limits.resetOverrides()
        #expect(limits.speedStepWidth == 1)
        #expect(limits.inclineStepWidth == 2.5)
        #expect(!limits.hasOverrides)
    }

    @Test func limitsSavedBeforeStepWidthsExistKeepTheDefaults() {
        let old = Data("{\"speedMax\":16}".utf8)
        let limits = TreadmillLimits.load(from: old)
        #expect(limits.speedMax == 16)
        #expect(limits.speedStepWidth == 1)
    }
}

@Suite struct InclineSummaryTests {
    private func run(_ inclines: [Double?]) -> RideRecording {
        let samples = inclines.map { RideSample(speedKmh: 8, inclinePercent: $0) }
        return TestData.recording(samples, calories: 50, sport: .running)
    }

    @Test func summarisesAverageSteepestClimbAndDescent() throws {
        let summary = try #require(run([0, 4, 8, -2, -4]).inclineSummary)
        #expect(abs(summary.average - 1.2) < 0.0001)
        #expect(summary.maxClimb == 8)
        #expect(summary.maxDescent == -4)
    }

    @Test func ignoresSamplesWithoutInclineAndHasNoSummaryWithoutAny() throws {
        let summary = try #require(run([nil, 2, nil, 4]).inclineSummary)
        #expect(summary.average == 3)
        #expect(run([nil, nil]).inclineSummary == nil)
        let bike = RideRecording(start: TestData.start, samples: [RideSample(power: 100)], calories: 10)
        #expect(bike.inclineSummary == nil)
    }

    @Test func climbsOnlyGiveZeroDescent() throws {
        let summary = try #require(run([1, 2, 3]).inclineSummary)
        #expect(summary.maxDescent == 0)
        #expect(summary.maxClimb == 3)
    }

    @Test func fitFileWithGradeSummaryAndLapAscentIsValid() {
        let ride = run(Array(repeating: 6.0, count: 120) + Array(repeating: -3.0, count: 60))
        #expect(FitEncoder.crc16([UInt8](FitEncoder.encode(ride))) == 0)
        let flat = run([nil, nil, nil])
        #expect(FitEncoder.crc16([UInt8](FitEncoder.encode(flat))) == 0)
    }
}

@Suite struct ThresholdSpeedTestTests {
    private func run(warmup: Int = Int(ThresholdSpeedTest.blockStart()), block: [Double]) -> [Double] {
        [Double](repeating: 8, count: warmup) + block
    }

    @Test func workoutIsARunningTestWithAFreeThirtyMinuteBlock() {
        let w = ThresholdSpeedTest.workout()
        #expect(w.sport == .running)
        #expect(w.goal == .test)
        let free = w.segments.filter { $0.mode == .free }
        #expect(free.count == 1)
        #expect(free[0].duration == 1800)
        #expect(ThresholdSpeedTest.blockStart() == 480 + 240 + 180)
    }

    @Test func resultIsTheAverageOfTheLastTwentyMinutes() {
        // first 10 minutes slow (settling in), last 20 minutes at 11 km/h
        let block = [Double](repeating: 9, count: 600) + [Double](repeating: 11, count: 1200)
        #expect(ThresholdSpeedTest.result(workoutID: "test.threshold", speedKmh: run(block: block)) == 11.0)
    }

    @Test func resultIsRoundedToOneDecimal() {
        let block = [Double](repeating: 8, count: 600) + (0..<1200).map { $0 % 3 == 0 ? 11.1 : 10.9 }
        let result = ThresholdSpeedTest.result(workoutID: "test.threshold", speedKmh: run(block: block))
        #expect(result == 10.9 || result == 11.0)
    }

    @Test func noResultForOtherWorkoutsOrShortBlocks() {
        let full = [Double](repeating: 11, count: 1800)
        #expect(ThresholdSpeedTest.result(workoutID: "free.run", speedKmh: run(block: full)) == nil)
        #expect(ThresholdSpeedTest.result(workoutID: "test.threshold", speedKmh: run(block: Array(full.prefix(1500)))) == nil)
        #expect(ThresholdSpeedTest.result(workoutID: "test.threshold", speedKmh: [8, 9, 10]) == nil)
        // a minute of dropouts at the end is still allowed
        #expect(ThresholdSpeedTest.result(workoutID: "test.threshold", speedKmh: run(block: Array(full.prefix(1745)))) == 11.0)
    }
}
