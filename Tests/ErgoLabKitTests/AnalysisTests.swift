// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
@testable import ErgoLabKit

@Suite struct ExecutionScoreTests {
    private func bike(_ powers: [Int], target: Int) -> [RideSample] {
        powers.map { RideSample(power: $0, targetPower: target) }
    }

    @Test func perfectMatchScores100() throws {
        let score = try #require(ExecutionScore.evaluate(samples: bike(Array(repeating: 200, count: 120), target: 200), sport: .cycling))
        #expect(score.score == 100)
        #expect(score.withinToleranceShare == 1)
        #expect(abs(score.averageDeviationPercent) < 0.0001)
        #expect(score.label == "Excellent")
        // The first 8 seconds are settling time and not counted.
        #expect(score.scoredSeconds == 112)
    }

    @Test func withinFivePercentStillScores100() throws {
        let score = try #require(ExecutionScore.evaluate(samples: bike(Array(repeating: 209, count: 100), target: 200), sport: .cycling))
        #expect(score.score == 100)
        #expect(score.withinToleranceShare == 1)
    }

    @Test func fifteenPercentOffGivesHalfCredit() throws {
        // error 15 %: 1 - (0.15 - 0.05) / 0.20 = 0.5
        let score = try #require(ExecutionScore.evaluate(samples: bike(Array(repeating: 230, count: 100), target: 200), sport: .cycling))
        #expect(score.score == 50)
        #expect(score.withinToleranceShare == 0)
        #expect(abs(score.averageDeviationPercent - 15) < 0.0001)
        #expect(score.label == "Needs work")
    }

    @Test func farOffAndNotPedallingGiveNothing() throws {
        let off = try #require(ExecutionScore.evaluate(samples: bike(Array(repeating: 100, count: 100), target: 200), sport: .cycling))
        #expect(off.score == 0)
        #expect(abs(off.averageDeviationPercent + 50) < 0.0001)
        let noPower = (0..<100).map { _ in RideSample(power: nil, targetPower: 200) }
        #expect(ExecutionScore.evaluate(samples: noPower, sport: .cycling)?.score == 0)
    }

    @Test func settlingSecondsAfterAJumpAreIgnored() throws {
        // 60 s at 100 W (right), then the target jumps to 200 W and the rider needs 5 s to get there.
        var samples = bike(Array(repeating: 100, count: 60), target: 100)
        samples += bike([100, 120, 150, 180, 195], target: 200)
        samples += bike(Array(repeating: 200, count: 60), target: 200)
        let score = try #require(ExecutionScore.evaluate(samples: samples, sport: .cycling))
        #expect(score.score == 100)
    }

    @Test func smallTargetSteps_likeARamp_doNotRestartSettling() throws {
        let samples = (0..<120).map { RideSample(power: 100 + $0, targetPower: 100 + $0) }
        let score = try #require(ExecutionScore.evaluate(samples: samples, sport: .cycling))
        #expect(score.scoredSeconds == 112)
        #expect(score.score == 100)
    }

    @Test func freeSegmentsAndMissingTargetsAreNotScored() {
        let free = (0..<200).map { _ in RideSample(power: 150) }
        #expect(ExecutionScore.evaluate(samples: free, sport: .cycling) == nil)
        #expect(ExecutionScore.evaluate(samples: [], sport: .cycling) == nil)
        // Too little targeted time for a score.
        #expect(ExecutionScore.evaluate(samples: bike(Array(repeating: 200, count: 40), target: 200), sport: .cycling) == nil)
    }

    @Test func runsAreScoredOnBeltSpeed() throws {
        let onTarget = (0..<100).map { _ in RideSample(speedKmh: 10, targetSpeedKmh: 10) }
        #expect(ExecutionScore.evaluate(samples: onTarget, sport: .running)?.score == 100)
        let slow = (0..<100).map { _ in RideSample(speedKmh: 8, targetSpeedKmh: 10) }
        let score = ExecutionScore.evaluate(samples: slow, sport: .running)
        #expect(score?.score == 25)                                     // 20 % off: 1 - 0.15 / 0.20
        // A bike's power targets are ignored for a run and the other way round.
        #expect(ExecutionScore.evaluate(samples: onTarget, sport: .cycling) == nil)
    }

    @Test func targetsSurviveTheJSONRoundTripAndOldSamplesDecode() throws {
        let sample = RideSample(power: 200, targetPower: 210)
        let back = try JSONDecoder().decode(RideSample.self, from: try JSONEncoder().encode(sample))
        #expect(back.targetPower == 210)
        let old = try JSONDecoder().decode(RideSample.self, from: Data("{\"power\":150}".utf8))
        #expect(old.power == 150 && old.targetPower == nil && old.targetSpeedKmh == nil)
    }
}

@Suite struct SmoothingTests {
    @Test func averagesTheLastValues() {
        let out = Smoothing.movingAverage([100, 200, 300, 400], window: 3)
        #expect(out == [100, 150, 200, 300])
    }

    @Test func skipsGapsAndKeepsEmptyWindowsNil() {
        let out = Smoothing.movingAverage([nil, 100, nil, nil, nil, 50], window: 2)
        #expect(out == [nil, 100, 100, nil, nil, 50])
    }

    @Test func windowOfOneChangesNothing() {
        let values: [Double?] = [1, nil, 3]
        #expect(Smoothing.movingAverage(values, window: 1) == values)
        #expect(Smoothing.movingAverage([], window: 3).isEmpty)
    }
}

@Suite struct RideAnalysisTests {
    private func run() -> [RideSample] {
        // 10 min at 12 km/h: 5 min at 5 % incline, then 5 min at -3 %, targets 12 km/h.
        (0..<300).map { _ in RideSample(speedKmh: 12, inclinePercent: 5, targetSpeedKmh: 12) }
        + (0..<300).map { _ in RideSample(speedKmh: 12, inclinePercent: -3, targetSpeedKmh: 12) }
    }

    @Test func runAnalysisHasElevationInclineAndScore() throws {
        let a = RideAnalysis(samples: run(), sport: .running)
        // 12 km/h = 3.333 m/s: 300 s x 3.333 m x 5 % = 50 m up, then 30 m down.
        #expect(abs(a.ascent - 50) < 0.5)
        #expect(abs(a.descent - 30) < 0.5)
        #expect(abs((a.averageIncline ?? 0) - 1) < 0.0001)
        #expect(a.hasIncline)
        #expect(a.maxSpeedKmh == 12)
        #expect(try #require(a.execution).score == 100)
    }

    @Test func bikeAnalysisHasNoElevationOrIncline() {
        let samples = (0..<100).map { _ in RideSample(power: 200, speedKmh: 30, targetPower: 200) }
        let a = RideAnalysis(samples: samples, sport: .cycling)
        #expect(a.ascent == 0 && a.descent == 0)
        #expect(a.averageIncline == nil)
        #expect(!a.hasIncline)
        #expect(a.maxSpeedKmh == 30)
        #expect(a.execution?.score == 100)
    }

    @Test func decodesTheStoredBlobAndSurvivesGarbage() throws {
        let data = try JSONEncoder().encode(run())
        let a = RideAnalysis.decode(data, sport: .running)
        #expect(a.samples.count == 600)
        let broken = RideAnalysis.decode(Data("not json".utf8), sport: .running)
        #expect(broken.samples.isEmpty)
        #expect(broken.execution == nil)
        #expect(broken.maxSpeedKmh == nil)
    }
}

@Suite struct LastAverageTests {
    @Test func matchesTheLastElementOfTheMovingAverage() {
        let values: [Double?] = [100, nil, 300, 400, nil, nil, 50]
        for n in 1...values.count {
            let part = Array(values[0..<n])
            #expect(Smoothing.lastAverage(part, window: 3) == Smoothing.movingAverage(part, window: 3).last!)
        }
    }

    @Test func emptyAndGapOnlyGiveNil() {
        #expect(Smoothing.lastAverage([], window: 3) == nil)
        #expect(Smoothing.lastAverage([nil, nil], window: 3) == nil)
    }
}

@Suite("Clamping")
struct ClampingTests {
    @Test func limitsToTheRange() {
        #expect(5.clamped(to: 1...3) == 3)
        #expect((-2).clamped(to: 1...3) == 1)
        #expect(2.clamped(to: 1...3) == 2)
        #expect(0.7.clamped(to: 0.5...2.0) == 0.7)
        #expect(9.0.clamped(to: 0.5...2.0) == 2.0)
    }
}

@Suite struct SampleBuilderTests {
    private func live() -> BikeSample {
        var s = BikeSample()
        s.powerWatts = 150; s.cadenceRpm = 80.4; s.speedKmh = 12; s.heartRate = 140; s.inclinePercent = 3
        return s
    }

    @Test func bikeSecondRecordsThePowerTargetAndNoIncline() {
        let w = Workout(id: "t", title: "t", summary: "", goal: .endurance, difficulty: 1,
                        segments: [Segment(duration: 60, startIntensity: 75)])
        let state = WorkoutEngine(workout: w, ftp: 200).state
        let sample = SampleBuilder.sample(sport: .cycling, live: live(), distanceMeters: 500, state: state)
        #expect(sample.power == 150)
        #expect(sample.cadence == 80)
        #expect(sample.distanceMeters == 500)
        #expect(sample.targetPower == 150)              // 75 % of 200 W
        #expect(sample.targetSpeedKmh == nil)
        #expect(sample.inclinePercent == nil)
    }

    @Test func runSecondRecordsTheSpeedTargetAndIncline() {
        let w = Workout(id: "r", title: "r", summary: "", goal: .endurance, difficulty: 1,
                        segments: [Segment(duration: 60, startIntensity: 100, inclinePercent: 2)], sport: .running)
        let state = WorkoutEngine(workout: w, ftp: 200, thresholdSpeedKmh: 10).state
        let sample = SampleBuilder.sample(sport: .running, live: live(), distanceMeters: 500, state: state)
        #expect(sample.targetPower == nil)
        #expect(sample.targetSpeedKmh == 10)
        #expect(sample.inclinePercent == 3)             // what the treadmill reports, not the target
    }

    @Test func achievedPercentUsesEachSportsOwnUnit() {
        #expect(SampleBuilder.achievedPercent(sport: .cycling, live: live(), ftp: 200, thresholdSpeedKmh: 10) == 75)
        #expect(SampleBuilder.achievedPercent(sport: .running, live: live(), ftp: 200, thresholdSpeedKmh: 10) == 120)
        #expect(SampleBuilder.achievedPercent(sport: .cycling, live: BikeSample(), ftp: 200, thresholdSpeedKmh: 10) == nil)
    }
}

@Suite struct RideEnergyTests {
    @Test func bikeEnergyMatchesThePowerModel() {
        var energy = RideEnergy()
        var live = BikeSample()
        live.powerWatts = 100
        for _ in 0..<3600 { energy.add(sport: .cycling, live: live, targetInclinePercent: nil, weightKg: 75, seconds: 1) }
        #expect(energy.kilocalories.rounded() == PowerMath.kilocalories(joules: 360_000, seconds: 3600).rounded())
    }

    @Test func runEnergyAddsUpAndUsesTheTargetInclineWhenNoneIsReported() {
        var live = BikeSample()
        live.speedKmh = 10
        var flat = RideEnergy(), uphill = RideEnergy()
        for _ in 0..<600 {
            flat.add(sport: .running, live: live, targetInclinePercent: nil, weightKg: 70, seconds: 1)
            uphill.add(sport: .running, live: live, targetInclinePercent: 5, weightKg: 70, seconds: 1)
        }
        #expect(flat.kilocalories > 0)
        #expect(uphill.kilocalories > flat.kilocalories)
        let expected = RunMath.kilocalories(speedKmh: 10, inclinePercent: 0, weightKg: 70, seconds: 600)
        #expect(abs(flat.kilocalories - expected) < 0.01)
    }
}

@Suite struct SampleCodecTests {
    private func samples() -> [RideSample] {
        (0..<1200).map { RideSample(power: 100 + $0 % 50, cadence: 80, speedKmh: 25, distanceMeters: Double($0) * 7, heartRate: 140, targetPower: 150) }
    }

    @Test func roundTrips() {
        let original = samples()
        #expect(SampleCodec.decode(SampleCodec.encode(original)) == original)
    }

    @Test func stillReadsPlainJsonFromEarlierVersions() throws {
        let original = samples()
        let plain = try JSONEncoder().encode(original)
        #expect(SampleCodec.decode(plain) == original)
    }

    @Test func garbageAndEmptyGiveNoSamples() {
        #expect(SampleCodec.decode(Data()).isEmpty)
        #expect(SampleCodec.decode(Data("not json".utf8)).isEmpty)
        #expect(SampleCodec.decode(SampleCodec.marker + Data([1, 2, 3])).isEmpty)
    }

    #if canImport(Darwin)
    @Test func compressedBlobIsMuchSmaller() throws {
        let original = samples()
        let plain = try JSONEncoder().encode(original)
        #expect(SampleCodec.encode(original).count * 4 < plain.count)
    }
    #endif
}

@Suite struct RideChartDataTests {
    private func bikeRide() -> [RideSample] {
        (0..<600).map { i in
            RideSample(power: 100 + i % 50, cadence: 80, speedKmh: 25, heartRate: i < 300 ? nil : 140, targetPower: 120)
        }
    }

    private func run() -> [RideSample] {
        (0..<600).map { _ in RideSample(speedKmh: 10, inclinePercent: -2, targetSpeedKmh: 11) }
    }

    @Test func availableMetricsFollowTheData() {
        #expect(RideChartData.availableMetrics(samples: bikeRide(), sport: .cycling) == [.power, .planned, .cadence, .speed, .heartRate])
        #expect(RideChartData.availableMetrics(samples: run(), sport: .running) == [.speed, .planned, .incline])
        let bare = [RideSample(power: 0, cadence: 0, heartRate: 0)]
        #expect(RideChartData.availableMetrics(samples: bare, sport: .cycling).isEmpty)
        #expect(RideChartData.availableMetrics(samples: [], sport: .cycling).isEmpty)
    }

    @Test func defaultsAreWhatWasDoneAndPlanned() {
        let bike = RideChartData.availableMetrics(samples: bikeRide(), sport: .cycling)
        #expect(RideChartData.defaultMetrics(available: bike, sport: .cycling) == [.power, .planned])
        let noPlan = RideChartData.availableMetrics(samples: [RideSample(power: 100)], sport: .cycling)
        #expect(RideChartData.defaultMetrics(available: noPlan, sport: .cycling) == [.power])
    }

    @Test func seriesAreThinnedAndGapsStayGaps() {
        let long = (0..<3000).map { RideSample(power: 100 + $0 % 10, heartRate: $0 < 1500 ? nil : 150) }
        let power = RideChartData.series(samples: long, metric: .power, sport: .cycling)
        #expect(power.points.count <= 300)
        let heart = RideChartData.series(samples: long, metric: .heartRate, sport: .cycling)
        #expect(heart.points.allSatisfy { $0.minute >= 25 })          // nothing drawn before the strap reported
        #expect(heart.value(atMinute: 5) == nil)
        #expect(heart.value(atMinute: 40) == 150)
    }

    @Test func aGapSplitsTheLine() {
        let samples = (0..<600).map { RideSample(power: 100, heartRate: ($0 < 100 || $0 >= 300) ? 140 : nil) }
        let heart = RideChartData.series(samples: samples, metric: .heartRate, sport: .cycling, maxPoints: 600)
        #expect(heart.segments.count == 2)
        let power = RideChartData.series(samples: samples, metric: .power, sport: .cycling, maxPoints: 600)
        #expect(power.segments.count == 1)
        #expect(RideChartData.series(samples: [], metric: .power, sport: .cycling).segments.isEmpty)
    }

    @Test func aPlanAndItsMetricShareOneScale() {
        let samples = [RideSample(power: 100, targetPower: 300), RideSample(power: 200, targetPower: 250)]
        let power = RideChartData.series(samples: samples, metric: .power, sport: .cycling)
        let planned = RideChartData.series(samples: samples, metric: .planned, sport: .cycling)
        #expect(power.scale == planned.scale)
        #expect(power.scale == 0...300)
        #expect(power.normalised(150) == 0.5)
        #expect(power.recorded == 100...200)
    }

    @Test func heartRateAndInclineUseTheirOwnLowestValue() {
        let hr = RideChartData.series(samples: [RideSample(heartRate: 120), RideSample(heartRate: 170)], metric: .heartRate, sport: .cycling)
        #expect(hr.scale == 120...170)
        let incline = RideChartData.series(samples: run(), metric: .incline, sport: .running)
        #expect(incline.scale.lowerBound == -2)
        #expect(incline.scale.upperBound > incline.scale.lowerBound)     // a flat series still has a usable scale
        #expect(incline.normalised(-2) == 0)
    }

    @Test func formattingFollowsTheMetric() {
        #expect(RideChartData.formatted(187.4, metric: .power, sport: .cycling) == "187 W")
        #expect(RideChartData.formatted(10.25, metric: .speed, sport: .running) == "10.2 km/h" || RideChartData.formatted(10.25, metric: .speed, sport: .running) == "10.3 km/h")
        #expect(RideChartData.formatted(240, metric: .planned, sport: .cycling) == "240 W")
        #expect(RideChartData.formatted(11, metric: .planned, sport: .running) == "11.0 km/h")
        #expect(ChartMetric.planned.title(sport: .running) == "Planned speed")
    }
}


@Suite struct PlannedBarTests {
    private func plan(_ watts: [Int?]) -> [RideSample] { watts.map { RideSample(power: 150, targetPower: $0) } }

    @Test func stepsBecomeOneBarEachWithTheirZone() {
        let samples = plan(Array(repeating: 100, count: 120) + Array(repeating: 200, count: 60))
        let bars = RideChartData.plannedBars(samples: samples, sport: .cycling, zoneReference: 200)
        #expect(bars.count == 2)
        #expect(bars[0].startMinute == 0 && bars[0].endMinute == 2 && bars[0].value == 100)
        #expect(bars[0].zone == .recovery)                    // 50 % of FTP
        #expect(bars[1].startMinute == 2 && bars[1].endMinute == 3 && bars[1].zone == .threshold)   // 100 %
    }

    @Test func aRampIsCutIntoShortBars() {
        let samples = plan((0..<120).map { 100 + $0 })        // 100 to 219 W in two minutes
        let bars = RideChartData.plannedBars(samples: samples, sport: .cycling, zoneReference: 200)
        #expect(bars.count >= 4)
        #expect(bars.allSatisfy { ($0.endMinute - $0.startMinute) * 60 <= 30.001 })
        #expect(bars.map(\.value) == bars.map(\.value).sorted())      // rising
        #expect(bars.first?.zone == .recovery)
        #expect(bars.last.map { $0.zone != .recovery } == true)
    }

    @Test func aStretchWithoutATargetLeavesAGap() {
        let samples = plan(Array(repeating: 150, count: 30) + Array(repeating: nil, count: 20) + Array(repeating: 150, count: 30))
        let bars = RideChartData.plannedBars(samples: samples, sport: .cycling, zoneReference: 200)
        #expect(bars.count == 2)
        #expect(bars[0].endMinute == 0.5 && abs(bars[1].startMinute - 50.0 / 60) < 1e-9)
    }

    @Test func withoutAReferenceThereIsNoZone() {
        let bars = RideChartData.plannedBars(samples: plan([120, 120]), sport: .cycling, zoneReference: 0)
        #expect(bars.count == 1 && bars[0].zone == nil)
    }

    @Test func aRunUsesTheTargetSpeedAndTheThresholdSpeed() {
        let samples = (0..<60).map { _ in RideSample(speedKmh: 10, targetSpeedKmh: 10) }
        let bars = RideChartData.plannedBars(samples: samples, sport: .running, zoneReference: 10)
        #expect(bars.count == 1 && bars[0].value == 10 && bars[0].zone == .threshold)    // 100 % of the threshold speed
    }

    @Test func aRideWithoutAPlanHasNoBars() {
        #expect(RideChartData.plannedBars(samples: plan([nil, nil]), sport: .cycling, zoneReference: 200).isEmpty)
    }
}
