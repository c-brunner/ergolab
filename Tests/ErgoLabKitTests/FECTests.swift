// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Testing
@testable import ErgoLabKit

/// Tacx FE-C over BLE (NEO 2T). The bytes follow the published protocol; they are not captures from a real trainer.
struct FECTests {
    private func trainerMessage(_ page: [UInt8]) -> Data { FEC.message(page: page) }

    @Test func targetPowerMessage() {
        // 200 W = 800 quarter watts = 0x0320
        let bytes = [UInt8](FEC.targetPower(200))
        #expect(Array(bytes.dropLast()) == [0xA4, 0x09, 0x4F, 0x05, 0x31, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x20, 0x03])
        #expect(bytes.reduce(0, ^) == 0)                        // XOR including its own checksum is 0
        #expect(FEC.targetPower(-10) == FEC.targetPower(0))
        #expect(FEC.targetPower(9000) == FEC.targetPower(4000))
    }

    @Test func resistanceAndGradeMessages() {
        #expect([UInt8](FEC.basicResistance(20))[4...11] == [0x30, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 20])
        #expect(FEC.basicResistance(999) == FEC.basicResistance(200))
        // flat = 20000 = 0x4E20, -5 % = 19500 = 0x4C2C
        #expect([UInt8](FEC.trackResistance(gradePercent: 0))[4...11] == [0x33, 0xFF, 0xFF, 0xFF, 0xFF, 0x20, 0x4E, 0xFF])
        #expect([UInt8](FEC.trackResistance(gradePercent: -5))[9...10] == [0x2C, 0x4C])
    }

    @Test func controlPointCommandsAreTranslated() {
        #expect(FEC.message(for: .setTargetPower(150)) == FEC.targetPower(150))
        #expect(FEC.message(for: .pause) == FEC.trackResistance(gradePercent: 0))
        #expect(FEC.message(for: .stop) == FEC.trackResistance(gradePercent: 0))
        #expect(FEC.message(for: .start) == nil)
        #expect(FEC.message(for: .requestControl) == nil)
    }

    @Test func liveValuesAreMergedFromBothPages() {
        var d = FEC.Decoder()
        // Page 16: 10.000 m/s = 0x2710, no heart rate.
        let first = d.update(trainerMessage([16, 25, 0, 0, 0x10, 0x27, 0xFF, 0x30]))
        #expect(abs((first?.speedKmh ?? 0) - 36) < 0.001)
        #expect(first?.heartRate == nil)
        #expect(first?.powerWatts == nil)
        // Page 25: 90 rpm, 300 W = 0x12C; the upper half of byte 6 holds status bits, byte 7 says "speed too low".
        let second = d.update(trainerMessage([25, 1, 90, 0, 0, 0x2C, 0x41, 0x31]))
        #expect(second?.powerWatts == 300)
        #expect(second?.cadenceRpm == 90)
        #expect(abs((second?.speedKmh ?? 0) - 36) < 0.001)      // kept from page 16
        #expect(d.targetPowerStatus == .speedTooLow)
    }

    @Test func invalidValuesAndForeignPagesAreDropped() {
        var d = FEC.Decoder()
        let s = d.update(trainerMessage([25, 1, 0xFF, 0, 0, 0xFF, 0x0F, 0]))
        #expect(s != nil)
        #expect(s?.powerWatts == nil)
        #expect(s?.cadenceRpm == nil)
        #expect(d.update(trainerMessage([80, 0, 0, 0, 0, 0, 0, 0])) == nil)     // manufacturer page
        #expect(d.update(Data([0xA4, 0x09, 0x4E])) == nil)                     // truncated
        #expect(d.update(Data(repeating: 0, count: 13)) == nil)
    }

    @Test func machinesAreRecognisedInAScan() {
        #expect(FEC.isMachine(name: "RQ002", advertisedServices: ["1826"]))
        #expect(FEC.isMachine(name: nil, advertisedServices: [FEC.service.lowercased()]))
        #expect(FEC.isMachine(name: "Tacx Neo 2T 12345", advertisedServices: ["1818"]))
        #expect(!FEC.isMachine(name: "Pedals", advertisedServices: ["1818"]))
        #expect(!FEC.isMachine(name: nil, advertisedServices: []))
    }
}

/// Slope simulation and the power adjustment on bikes.
struct BikeControlTests2 {
    @Test func userConfigurationCarriesTheWeight() {
        // 75.5 kg = 7550 = 0x1D7E
        #expect([UInt8](FEC.userConfiguration(weightKg: 75.5))[4...6] == [0x37, 0x7E, 0x1D])
        #expect([UInt8](FEC.userConfiguration(weightKg: 75.5)).reduce(0, ^) == 0)
    }

    @Test func courseModeDecidesBetweenGradeAndPower() {
        let neo = BikeTraits(usesFEC: true, supportsTargetPower: true)
        let kickr = BikeTraits(supportsSimulation: true, supportsTargetPower: true)
        let simOnly = BikeTraits(supportsSimulation: true)
        let renpho = BikeTraits(supportsSimulation: true, supportsTargetPower: true, resistanceCommandsTrusted: true)
        var s = BikeControlSettings()
        #expect(s.usesSlope(neo) && !s.usesSlope(kickr) && s.usesSlope(simOnly) && !s.usesSlope(renpho))
        s.courseMode = .slope
        #expect(s.usesSlope(neo) && s.usesSlope(kickr) && s.usesSlope(renpho) && !s.usesSlope(BikeTraits()))
        s.courseMode = .power
        #expect(!s.usesSlope(neo) && !s.usesSlope(simOnly))
    }

    @Test func powerPercentIsPerMachineAndLimited() {
        var s = BikeControlSettings()
        #expect(s.commandedWatts(200, forMachine: "a") == 200)
        s.setPercent(95, forMachine: "a")
        #expect(s.commandedWatts(200, forMachine: "a") == 190)
        #expect(s.commandedWatts(200, forMachine: "b") == 200 && s.commandedWatts(200, forMachine: nil) == 200)
        s.setPercent(300, forMachine: "a")
        #expect(s.percent(forMachine: "a") == 120)
        s.setPercent(100, forMachine: "a")
        #expect(s.powerPercent.isEmpty)
        #expect(BikeControlSettings.load(from: Data()) == BikeControlSettings())
        #expect(BikeControlSettings.load(from: Data("{\"courseMode\":\"x\"}".utf8)).courseMode == .automatic)
    }

    @Test func cyclingCourseStateCarriesTheGrade() {
        let w = Workout(id: "g", title: "g", summary: "", goal: .endurance, difficulty: 1,
                        segments: [Segment(duration: 60, startIntensity: 70, inclinePercent: 3.5),
                                   Segment(duration: 60, startIntensity: 70, mode: .free)], sport: .cycling)
        var e = WorkoutEngine(workout: w, ftp: 200, thresholdSpeedKmh: 10)
        #expect(e.state.targetGrade == 3.5)
        _ = e.advance(by: 90)
        #expect(e.state.targetGrade == nil)
    }
}

struct CourseGradeDisplayTests {
    @Test func bikeCoursesShowTheirGrade() {
        func w(_ s: [Segment], _ sport: Sport) -> Workout {
            Workout(id: "x", title: "x", summary: "", goal: .endurance, difficulty: 1, segments: s, sport: sport)
        }
        let plain = w([Segment(duration: 60, startIntensity: 70)], .cycling)
        let course = w([Segment(duration: 60, startIntensity: 70, inclinePercent: 4)], .cycling)
        #expect(!plain.showsIncline && course.showsIncline && w([Segment(duration: 60, startIntensity: 70)], .running).showsIncline)
        #expect(SegmentTable.rows(for: course, ftp: 200, thresholdSpeedKmh: 10)[0].incline == "4 %")
        #expect(SegmentTable.rows(for: plain, ftp: 200, thresholdSpeedKmh: 10)[0].incline == nil)
    }
}
