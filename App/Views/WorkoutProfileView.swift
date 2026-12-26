// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import ErgoLabKit

/// The coloured bar profile. One view serves the list thumbnail, the detail "Course Plan"
/// and the ride screen (pass `progress` to dim what has already been ridden).
struct WorkoutProfileView: View {
    let workout: Workout
    /// `nil` = fit the workout (at least 125 %).
    var maxPercent: Double? = nil
    var progress: TimeInterval? = nil
    var showsTargetLine = false
    /// Seconds of the workout shown at once. With a `progress` and a workout longer than this, the chart scrolls
    /// so that the playhead, and with it the current segment, stays in the middle. `nil` = show everything.
    var window: TimeInterval? = nil
    /// What was actually achieved up to the playhead, one value per second from the start, in the chart's own unit
    /// (% of FTP for a bike's power, % of the threshold speed for a run's belt speed); drawn as a line over the bars.
    var actualPercent: [Double?] = []
    /// The plan time of every second of the three series (power or speed, incline, heart rate) (`RideSession.planTimeHistory`). In a distance segment the plan
    /// time moves with the distance covered, not with the clock, so the lines are drawn at these times. Empty = the second
    /// itself is the time (rides on the clock only).
    var actualTimes: [TimeInterval] = []
    /// Runs: draws the planned incline of the segments (orange) and, up to the playhead, the incline actually recorded.
    /// Both share one scale from the lowest to the highest value.
    var showsIncline = false
    /// The incline actually recorded, one value per second from the start (`nil` = none).
    var actualIncline: [Double?] = []
    /// The heart rate (bpm) of every second from the start, drawn as a red line up to the playhead on a scale from 50 % to
    /// 100 % of `maxHeartRate`. Empty = no sensor, nothing is drawn.
    var actualHeartRate: [Double?] = []
    var maxHeartRate: Int? = nil

    var body: some View {
        Canvas { ctx, size in
            let total = workout.totalDuration
            guard total > 0 else { return }
            // The time span that is drawn across the full width: the whole workout, or a window around "now".
            let scrolls = (window.map { $0 < total } ?? false) && progress != nil
            let span = scrolls ? (window ?? total) : total
            let origin = scrolls ? (progress ?? 0) - span / 2 : 0
            func x(at time: TimeInterval) -> CGFloat { CGFloat((time - origin) / span) * size.width }
            /// The seconds of a one-value-per-second series that can be seen (a little more on each side).
            func visibleSeconds(count: Int) -> ClosedRange<Int>? {
                guard count > 0 else { return nil }
                guard scrolls else { return 0...(count - 1) }
                if actualTimes.count >= count {                     // plan times rise, so search them
                    func firstIndex(atOrAfter time: TimeInterval) -> Int {
                        var low = 0, high = count
                        while low < high { let mid = (low + high) / 2; if actualTimes[mid] < time { low = mid + 1 } else { high = mid } }
                        return low
                    }
                    let first = max(0, firstIndex(atOrAfter: origin) - 5)
                    let last = min(count - 1, firstIndex(atOrAfter: origin + span) + 5)
                    return first <= last ? first...last : nil
                }
                let first = max(0, Int(origin) - 5)
                let last = min(count - 1, Int(origin + span) + 5)
                return first <= last ? first...last : nil
            }
            /// The plan time at which second `second` of a series is drawn.
            func time(ofSecond second: Int) -> TimeInterval {
                second < actualTimes.count ? actualTimes[second] : TimeInterval(second)
            }

            let maxP = maxPercent ?? max(125, workout.segments.map { max($0.startIntensity, $0.endIntensity) }.max() ?? 125)
            let slices = workout.chartSlices()
            let gap: CGFloat = size.width > 200 ? 1.5 : 0.5

            for s in slices {
                if scrolls, s.start + s.duration < origin || s.start > origin + span { continue }   // out of view
                let left = x(at: s.start)
                let w = max(CGFloat(s.duration / span) * size.width - gap, 1)
                let h = CGFloat(min(s.percent, maxP) / maxP) * size.height
                let rect = CGRect(x: left, y: size.height - h, width: w, height: h)
                var color = s.zone.color
                if let progress, s.start + s.duration <= progress { color = color.opacity(0.35) }
                ctx.fill(Path(roundedRect: rect, cornerRadius: min(2, w / 2)), with: .color(color))
            }

            // The length of each distance segment at its start, where it is wide enough to read.
            if size.height >= 80 {
                var t: TimeInterval = 0
                for seg in workout.segments {
                    let begin = t
                    t += seg.duration
                    guard seg.isDistanceBased else { continue }
                    if scrolls, t < origin || begin > origin + span { continue }
                    let width = CGFloat(seg.duration / span) * size.width
                    guard width >= 44 else { continue }
                    ctx.draw(Text(SegmentTable.distanceText(seg.distanceMeters ?? 0)).font(.caption2.weight(.semibold)).foregroundStyle(.primary.opacity(0.75)),
                             at: CGPoint(x: max(x(at: begin), 0) + 4, y: size.height - 3), anchor: .bottomLeading)
                }
            }

            if actualPercent.count > 1 {
                var achieved = Path()
                var started = false
                if let seconds = visibleSeconds(count: actualPercent.count) {
                    for second in seconds {
                        guard let value = actualPercent[second] else { started = false; continue }
                        let level = CGFloat(min(max(value, 0), maxP) / maxP)
                        let point = CGPoint(x: x(at: time(ofSecond: second)), y: size.height * (1 - level))
                        if started { achieved.addLine(to: point) } else { achieved.move(to: point); started = true }
                    }
                }
                ctx.stroke(achieved, with: .color(.black.opacity(0.4)), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                ctx.stroke(achieved, with: .color(.white), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if let maxHeartRate, actualHeartRate.count > 1 {
                let hi = Double(maxHeartRate), lo = hi * 0.5
                var line = Path()
                var started = false
                if let seconds = visibleSeconds(count: actualHeartRate.count) {
                    for second in seconds {
                        guard let bpm = actualHeartRate[second] else { started = false; continue }
                        let level = CGFloat(((bpm - lo) / (hi - lo)).clamped(to: 0...1))
                        let point = CGPoint(x: x(at: time(ofSecond: second)), y: size.height * (1 - level))
                        if started { line.addLine(to: point) } else { line.move(to: point); started = true }
                    }
                }
                ctx.stroke(line, with: .color(.black.opacity(0.4)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                ctx.stroke(line, with: .color(.red), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                ctx.draw(Text("heart rate \(Int(lo)) to \(Int(hi)) bpm").font(.caption2).foregroundStyle(.red),
                         at: CGPoint(x: size.width - 4, y: 2), anchor: .topTrailing)
            }
            if showsIncline {
                let planned = workout.segments.compactMap(\.inclinePercent)
                let recorded = actualIncline.lazy.compactMap { $0 }       // no copy: this runs on every redraw
                let highest = max(planned.max() ?? -.infinity, recorded.max() ?? -.infinity)
                let lowest = min(planned.min() ?? .infinity, recorded.min() ?? .infinity)
                if highest.isFinite, lowest.isFinite {
                    let compact = size.height < 80                  // list thumbnails: thinner line, no caption
                    let lo = min(0, lowest)
                    let hi = max(highest, lo + 5)
                    let inset: CGFloat = 8
                    func y(of value: Double) -> CGFloat {
                        inset + CGFloat(1 - (value - lo) / (hi - lo)) * (size.height - 2 * inset)
                    }
                    if lo < 0 {                                     // level (0 %) reference
                        var zero = Path()
                        zero.move(to: CGPoint(x: 0, y: y(of: 0))); zero.addLine(to: CGPoint(x: size.width, y: y(of: 0)))
                        ctx.stroke(zero, with: .color(.orange.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    }
                    // Planned: a stepped line over the segments that have an incline.
                    var plan = Path()
                    var t: TimeInterval = 0
                    var previous: CGFloat?
                    for seg in workout.segments {
                        let begin = t
                        let end = t + seg.duration
                        t = end
                        guard let incline = seg.inclinePercent else { previous = nil; continue }
                        if scrolls, end < origin || begin > origin + span { previous = nil; continue }
                        let level = y(of: incline)
                        if let previous {
                            plan.addLine(to: CGPoint(x: x(at: begin), y: previous))
                            plan.addLine(to: CGPoint(x: x(at: begin), y: level))
                        } else {
                            plan.move(to: CGPoint(x: x(at: begin), y: level))
                        }
                        plan.addLine(to: CGPoint(x: x(at: end), y: level))
                        previous = level
                    }
                    ctx.stroke(plan, with: .color(.black.opacity(0.35)), style: StrokeStyle(lineWidth: compact ? 3 : 4.5, lineCap: .round, lineJoin: .round))
                    ctx.stroke(plan, with: .color(.orange), style: StrokeStyle(lineWidth: compact ? 1.5 : 2.5, lineCap: .round, lineJoin: .round))
                    // Recorded: a thin line over the part already run.
                    if actualIncline.count > 1 {
                        var done = Path()
                        var started = false
                        if let seconds = visibleSeconds(count: actualIncline.count) {
                            for second in seconds {
                                guard let value = actualIncline[second] else { started = false; continue }
                                let point = CGPoint(x: x(at: time(ofSecond: second)), y: y(of: value))
                                if started { done.addLine(to: point) } else { done.move(to: point); started = true }
                            }
                        }
                        ctx.stroke(done, with: .color(.primary), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    }
                    if !compact {
                    ctx.draw(Text(String(format: "incline %.0f to %.0f %%", lo, hi)).font(.caption2).foregroundStyle(.orange),
                             at: CGPoint(x: 4, y: 2), anchor: .topLeading)
                    }
                }
            }
            if showsTargetLine {                                    // dashed 100 % FTP reference
                var p = Path()
                let y = size.height * (1 - 100 / maxP)
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(p, with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            if let progress {                                       // playhead
                let px = x(at: progress)
                var p = Path(); p.move(to: CGPoint(x: px, y: 0)); p.addLine(to: CGPoint(x: px, y: size.height))
                ctx.stroke(p, with: .color(.primary), lineWidth: 2)
            }
        }
        .accessibilityLabel("Workout profile, \(Int(workout.totalDuration / 60)) minutes")
    }
}
