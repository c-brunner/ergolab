// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
@testable import ErgoLabKit

@Suite struct PowerTargetPlanTests {
    @Test func usesTheWorkoutTargetByDefault() {
        let plan = PowerTargetPlan()
        #expect(plan.effectiveTarget(workoutTarget: 150) == 150)
        #expect(plan.effectiveTarget(workoutTarget: nil) == nil)
    }

    @Test func pickInsideATargetOverridesItInLaterSegmentsToo() {
        var plan = PowerTargetPlan()
        plan.pick(200, workoutTarget: 150)
        #expect(plan.overridden)
        #expect(plan.effectiveTarget(workoutTarget: 150) == 200)
        plan.segmentChanged(workoutTarget: 300)
        #expect(plan.effectiveTarget(workoutTarget: 300) == 200)
        // Even a free segment keeps the picked power while the override is active.
        #expect(plan.effectiveTarget(workoutTarget: nil) == 200)
    }

    @Test func pickInAFreeSegmentIsDroppedWhenATargetSegmentStarts() {
        var plan = PowerTargetPlan()
        plan.pick(120, workoutTarget: nil)
        #expect(!plan.overridden)
        #expect(plan.effectiveTarget(workoutTarget: nil) == 120)
        plan.segmentChanged(workoutTarget: 180)
        #expect(plan.effectiveTarget(workoutTarget: 180) == 180)
        #expect(plan.effectiveTarget(workoutTarget: nil) == nil)
    }

    @Test func pickInAFreeSegmentSurvivesAnotherFreeSegment() {
        var plan = PowerTargetPlan()
        plan.pick(120, workoutTarget: nil)
        plan.segmentChanged(workoutTarget: nil)
        #expect(plan.effectiveTarget(workoutTarget: nil) == 120)
    }

    @Test func followWorkoutGivesTheTargetsBack() {
        var plan = PowerTargetPlan()
        plan.pick(250, workoutTarget: 150)
        plan.followWorkout()
        #expect(!plan.overridden)
        #expect(plan.manualWatts == nil)
        #expect(plan.effectiveTarget(workoutTarget: 150) == 150)
        #expect(plan.effectiveTarget(workoutTarget: nil) == nil)
    }

    @Test func aLaterPickInAFreeSegmentKeepsAnActiveOverride() {
        var plan = PowerTargetPlan()
        plan.pick(250, workoutTarget: 150)
        plan.pick(260, workoutTarget: nil)
        #expect(plan.overridden)
        #expect(plan.effectiveTarget(workoutTarget: 150) == 260)
    }
}

@Suite struct PowerStepsTests {
    @Test func defaultsAre50To450In10WattSteps() {
        let steps = PowerSteps().stops
        #expect(steps.count == 41)
        #expect(steps.first == 50)
        #expect(steps.last == 450)
        #expect(steps[1] == 60)
    }

    @Test func highestStopNeverPassesTheMaximum() {
        var s = PowerSteps()
        s.minWatts = 50
        s.maxWatts = 200
        s.stepWatts = 25
        #expect(s.stops == [50, 75, 100, 125, 150, 175, 200])
        s.stepWatts = 40
        #expect(s.stops == [50, 90, 130, 170])
    }

    @Test func clampingKeepsValuesInRangeAndMaxAboveMin() {
        var s = PowerSteps()
        s.minWatts = 900
        s.maxWatts = 10
        s.stepWatts = 1
        let c = s.clamped
        #expect(c.minWatts == 600)
        #expect(c.stepWatts == 5)
        #expect(c.maxWatts >= c.minWatts + c.stepWatts)
        #expect(!c.stops.isEmpty)
    }

    @Test func roundTripsAndOldDataKeepsDefaults() {
        var s = PowerSteps()
        s.minWatts = 80
        s.stepWatts = 20
        let back = PowerSteps.load(from: s.encoded())
        #expect(back == s.clamped)
        let partial = Data("{\"maxWatts\":300}".utf8)
        let loaded = PowerSteps.load(from: partial)
        #expect(loaded.maxWatts == 300)
        #expect(loaded.minWatts == 50)
        #expect(loaded.stepWatts == 10)
        #expect(PowerSteps.load(from: nil) == PowerSteps())
    }
}

@Suite struct BikeRecordingTests {
    private let start = TestData.start

    /// 60 s at 30 km/h and 200 W with the distance so far on every sample (8.333 m per second).
    private func ride() -> RideRecording {
        let samples = (1...60).map { RideSample(power: 200, cadence: 80, speedKmh: 30, distanceMeters: Double($0) * 30 / 3.6) }
        return RideRecording(start: start, samples: samples, calories: 50)
    }

    @Test func fitRecordsHoldPowerSpeedAndDistance() throws {
        let a = try FitDecoder.decode(FitEncoder.encode(ride()))
        #expect(a.points.count == 60)
        #expect(a.points.allSatisfy { $0.power == 200 })
        #expect(a.points.allSatisfy { abs(($0.speed ?? 0) - 30 / 3.6) < 0.01 })
        #expect(abs((a.points.last?.distance ?? 0) - 500) < 0.1)
        #expect(FitEncoder.crc16([UInt8](FitEncoder.encode(ride()))) == 0)
    }

    @Test func distanceIsAddedUpFromSpeedWhenTheBikeReportsNone() throws {
        let samples = Array(repeating: RideSample(power: 150, speedKmh: 36), count: 30)
        let rec = RideRecording(start: start, samples: samples, calories: 20)
        #expect(abs(rec.distanceMeters - 300) < 0.001)
        let a = try FitDecoder.decode(FitEncoder.encode(rec))
        #expect(abs((a.points.last?.distance ?? 0) - 300) < 0.1)
    }

    @Test func recordedDistanceWinsOverSpeed() {
        let samples = [RideSample(power: 100, speedKmh: 36, distanceMeters: 10), RideSample(power: 100, speedKmh: 36, distanceMeters: 25)]
        let rec = RideRecording(start: start, samples: samples, calories: 1)
        #expect(rec.distanceMeters == 25)
    }

    @Test func samplesRoundTripThroughJSON() throws {
        let sample = RideSample(power: 220, cadence: 85, speedKmh: 31.4, distanceMeters: 1234.5, heartRate: 150)
        let back = try JSONDecoder().decode(RideSample.self, from: try JSONEncoder().encode(sample))
        #expect(back == sample)
    }
}
