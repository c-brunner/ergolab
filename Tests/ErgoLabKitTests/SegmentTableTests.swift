// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
@testable import ErgoLabKit

@Suite struct SegmentTableTests {
    private func workout(_ segments: [Segment], sport: Sport = .cycling) -> Workout {
        Workout(id: "t", title: "t", summary: "", goal: .endurance, difficulty: 1, segments: segments, sport: sport)
    }

    @Test func cyclingRowShowsDurationWattsAndCadence() {
        let rows = SegmentTable.rows(for: workout([Segment(duration: 180, startIntensity: 110, cadenceTarget: 90)]),
                                     ftp: 200, thresholdSpeedKmh: 10)
        #expect(rows == [SegmentTableRow(number: 1, zone: .vo2max, duration: "3:00", power: "220 W", incline: nil, cadence: "90 rpm")])
    }

    @Test func rampShowsStartAndEndWatts() {
        let rows = SegmentTable.rows(for: workout([Segment(duration: 1200, startIntensity: 50, endIntensity: 75)]),
                                     ftp: 200, thresholdSpeedKmh: 10)
        #expect(rows[0].power == "100–150 W")
        #expect(rows[0].duration == "20:00")
        #expect(rows[0].cadence == nil)
    }

    @Test func freeSegmentIsLabelled() {
        let rows = SegmentTable.rows(for: workout([Segment(duration: 60, startIntensity: 100, mode: .free)]),
                                     ftp: 200, thresholdSpeedKmh: 10)
        #expect(rows[0].power == "Free ride")
    }

    @Test func runningRowShowsPaceAndIncline() {
        let segments = [Segment(duration: 300, startIntensity: 100, inclinePercent: 2),
                        Segment(duration: 120, startIntensity: 100),
                        Segment(duration: 60, startIntensity: 100, mode: .free)]
        let rows = SegmentTable.rows(for: workout(segments, sport: .running), ftp: 200, thresholdSpeedKmh: 12)
        #expect(rows[0].power == "5:00 /km")
        #expect(rows[0].incline == "2 %")
        #expect(rows[1].incline == "0 %")          // level
        #expect(rows[2].power == "Free run")
        #expect(rows[2].incline == "–")
    }

    @Test func hoursAndRounding() {
        #expect(SegmentTable.clock(3900) == "1:05:00")
        #expect(SegmentTable.clock(59.2) == "1:00")
        #expect(SegmentTable.clock(-5) == "0:00")
    }

    @Test func loopsStayLoops() {
        let hard = Segment(duration: 30, startIntensity: 120)
        let easy = Segment(duration: 90, startIntensity: 50)
        let warm = Segment(duration: 300, startIntensity: 60)
        let items: [WorkoutItem] = [.segment(warm), .loop(count: 5, items: [.segment(hard), .segment(easy)])]
        let entries = SegmentTable.entries(for: items, sport: .cycling, ftp: 200, thresholdSpeedKmh: 10)
        #expect(entries.count == 2)
        guard case .segment(let first) = entries[0], case .loop(_, let count, let total, let inner) = entries[1] else {
            Issue.record("expected a segment and a loop"); return
        }
        #expect(first.number == 1)
        #expect(count == 5)
        #expect(total == "10:00")                 // 5 x 2:00
        #expect(inner.count == 2)
        if case .segment(let row) = inner[0] { #expect(row.number == 2 && row.power == "240 W") } else { Issue.record("segment") }
        if case .segment(let row) = inner[1] { #expect(row.number == 3 && row.duration == "1:30") } else { Issue.record("segment") }
    }

    @Test func nestedLoopsAreNumberedInOrder() {
        let a = Segment(duration: 10, startIntensity: 100), b = Segment(duration: 20, startIntensity: 60)
        let items: [WorkoutItem] = [.loop(count: 3, items: [.loop(count: 2, items: [.segment(a)]), .segment(b)])]
        let entries = SegmentTable.entries(for: items, sport: .cycling, ftp: 100, thresholdSpeedKmh: 10)
        guard case .loop(let outerID, _, let total, let inner) = entries[0], case .loop(let innerID, let c, _, _) = inner[0] else {
            Issue.record("expected nested loops"); return
        }
        #expect(outerID == 1 && innerID == 2 && c == 2)
        #expect(total == "2:00")                  // 3 x (2 x 10 s + 20 s)
        #expect(Set(entries.map(\.id)).count == entries.count)
    }
}
