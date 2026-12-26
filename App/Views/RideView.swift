// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import SwiftData
import ErgoLabKit

struct RideView: View {
    let session: RideSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(ProfileStore.self) private var store
    @State private var finished: FinishedRide?
    @State private var askingToFinish = false
    @Environment(CloudSync.self) private var cloud

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            HStack(spacing: 10) {
                if showsRails { inclineRail(landscape: landscape) }
                Group {
                if landscape {
                    // Left: heart rate, cadence, speed (runs: heart rate, pace, incline). Middle: timer, plan, hints and controls (all the width that is
                    // left). Right: power, FTP, distance (runs: speed, % of threshold speed, distance). Calories and resistance are not shown here.
                    let valueSize = min(84, max(40, (geo.size.height - 52) / 3 * 0.5))
                    // Just wide enough for three digits and the unit at this font size (the tiles used to be wider than their
                    // numbers, which left empty space that the chart can use). Longer values shrink a little instead.
                    let sideWidth = min(max(valueSize * 2.1 + 60, 120), geo.size.width * 0.24)
                    HStack(alignment: .top, spacing: 12) {
                        sideTiles(valueSize: valueSize) { live, st in leftColumn(live, st, valueSize: valueSize) }
                        .frame(width: sideWidth)
                        VStack(spacing: 10) {
                            header(timerSize: min(88, max(44, geo.size.height * 0.18)))
                            if let track = session.track {
                                CourseRideMap(track: track, distanceMeters: session.state.distanceElapsed ?? 0, sport: session.workout.sport).frame(height: min(150, geo.size.height * 0.3))
                            }
                            WorkoutProfileView(workout: session.workout, progress: session.state.elapsed, showsTargetLine: true, window: Tuning.chartWindowSeconds,
                                                actualPercent: session.achievedHistory, actualTimes: session.planTimeHistory, showsIncline: session.workout.showsIncline, actualIncline: session.inclineHistory,
                                                actualHeartRate: session.hasHeartRate ? session.heartRateHistory : [], maxHeartRate: session.maxHeartRate)
                                .frame(minHeight: 50, maxHeight: .infinity)
                                .overlay(alignment: .bottom) { bannerOverlay }
                            manualControls
                            controls
                        }
                        .frame(maxWidth: .infinity)
                        sideTiles(valueSize: valueSize) { live, st in rightColumn(live, st, valueSize: valueSize) }
                        .frame(width: sideWidth)
                    }
                } else {
                    VStack(spacing: 16) {
                        header(timerSize: 88)
                        if let track = session.track {
                            CourseRideMap(track: track, distanceMeters: session.state.distanceElapsed ?? 0, sport: session.workout.sport).frame(height: 180)
                        }
                        WorkoutProfileView(workout: session.workout, progress: session.state.elapsed, showsTargetLine: true, window: Tuning.chartWindowSeconds,
                                                actualPercent: session.achievedHistory, actualTimes: session.planTimeHistory, showsIncline: session.workout.showsIncline, actualIncline: session.inclineHistory,
                                                actualHeartRate: session.hasHeartRate ? session.heartRateHistory : [], maxHeartRate: session.maxHeartRate)
                            .frame(minHeight: 120, maxHeight: .infinity)
                            .overlay(alignment: .bottom) { bannerOverlay }
                        // The chart takes all the free height. The tiles sit right below it and the slot under them has a
                        // fixed height, so "Follow workout" or the resistance stepper appearing there moves and resizes nothing.
                        tiles(compact: false, valueSize: portraitValueSize(width: geo.size.width))
                        VStack(spacing: 8) { manualControls }
                            .frame(maxWidth: .infinity, minHeight: Tuning.controlSlotHeight, alignment: .top)
                        controls
                    }
                }
                }
                .frame(maxWidth: .infinity)
                if showsRails { speedRail(landscape: landscape) }
                else if showsPowerRail { powerRail(landscape: landscape) }
            }
            .padding()
        }
        .background(Color.surface.ignoresSafeArea())
        .confirmationDialog("End this ride?", isPresented: $askingToFinish, titleVisibility: .visible) {
            Button("Save ride") { finish() }
            Button("Discard ride", role: .destructive) { discard() }
            Button("Keep riding", role: .cancel) {}
        } message: {
            Text("Discarding deletes this ride completely: it is not saved to your history, Health or reports.")
        }
        .fullScreenCover(item: $finished) { f in
            RideSummaryView(finished: f, onDone: { dismiss() })
        }
        .overlay {
            if let number = session.countdown {
                CountdownOverlay(number: number, title: session.workout.title, lines: session.connectionLines,
                                 skip: { session.skipCountdown() },
                                 cancel: { session.abortBeforeStart(); dismiss() })
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: session.countdown == nil)
        .sensoryFeedback(trigger: session.countdown) { _, new in
            guard let new else { return nil }
            return new == 0 ? .success : .impact(weight: .medium)
        }
        .onAppear { session.begin() }
        .onChange(of: session.state.isFinished) { _, done in
            // The last segment is over: end the ride and save it, as if the rider had pressed Finish > Save.
            if done, finished == nil {
                askingToFinish = false
                finish()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { session.saveDraft() }              // the system may kill the app there
        }
    }

    // MARK: Pieces (shared by both orientations)

    private func header(timerSize: CGFloat) -> some View {
        let st = session.state
        return VStack(spacing: 2) {
            Text(st.distanceRemaining.map { "Remaining \(CourseFormat.distance($0))" }
                 ?? "Remaining \(session.workout.hasDistanceSegments ? "≈ " : "")\(formatClock(st.totalRemaining))")
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
            // A course shows the distance covered; a distance segment of another workout counts down its metres; a time
            // segment counts down its time.
            Text(st.distanceElapsed != nil ? CourseFormat.distance(st.distanceElapsed ?? 0)
                 : st.segmentDistanceRemaining.map { SegmentTable.distanceText($0) } ?? formatClock(st.segmentRemaining))
                .font(.system(size: timerSize, weight: .bold, design: .rounded)).monospacedDigit()
                .minimumScaleFactor(0.5)
            Text(st.zone.label).foregroundStyle(.secondary)
        }
    }

    /// The coaching hint, notices and warnings float over the bottom of the chart, so showing or hiding
    /// one never changes the size of the chart or of anything else on the screen.
    private var bannerOverlay: some View {
        let upcoming = session.engine.upcoming(speedMetersPerSecond: (session.live.speedKmh ?? 0) / 3.6)                 // once per render, not once per use
        return banner(upcoming: upcoming)
            .padding(.bottom, 6)
            .padding(.horizontal, 8)
            .allowsHitTesting(false)
            .animation(.easeInOut(duration: 0.2), value: session.hint.message)
            .animation(.easeInOut(duration: 0.2), value: upcoming != nil)
            .animation(.easeInOut(duration: 0.2), value: session.notice)
    }

    /// "Next in 4 s: 150 W, Threshold": shown for the last 5 s of a segment, gone when the next one starts.
    private func nextSegmentBadge(_ next: UpcomingSegment) -> some View {
        let seconds = Int(next.startsIn.rounded(.up))
        let target: String = session.isRun
            ? (next.targetSpeedKmh.map { String(format: "%.1f km/h", $0) + ((next.targetIncline ?? 0) != 0 ? String(format: " · %g%%", next.targetIncline ?? 0) : "") } ?? "free run")
            : (next.targetWatts.map { "\($0) W" } ?? "free ride")
        return HStack(spacing: 10) {
            Circle().fill(next.zone.color).frame(width: 14, height: 14)
            VStack(alignment: .leading, spacing: 0) {
                Text("Next in \(seconds) s: \(target)").font(.headline).monospacedDigit()
                Text(session.isRun
                     ? (next.targetSpeedKmh == nil ? "Choose speed and incline yourself" : "\(next.zone.label), \(session.workout.sport.intensityLabel(Int(next.intensityPercent.rounded())))")
                     : (next.targetWatts == nil ? "Set the resistance yourself" : "\(next.zone.label), \(session.workout.sport.intensityLabel(Int(next.intensityPercent.rounded())))"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(next.zone.color, lineWidth: 2))
    }

    @ViewBuilder private func banner(upcoming: UpcomingSegment?) -> some View {
        if case .failed(let reason) = session.bikeState {
            Label(reason, systemImage: "bolt.horizontal.circle")
                .font(.headline).foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Color.orange, in: Capsule())
        } else if let note = session.machineMismatchNote {
            Label(note, systemImage: "exclamationmark.triangle")
                .font(.headline).foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Color.orange, in: Capsule())
        } else if case .connecting(let name) = session.bikeState {
            Label("Connecting to \(name)…", systemImage: "antenna.radiowaves.left.and.right")
                .font(.headline).foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Color.orange, in: Capsule())
        } else if let next = upcoming {
            nextSegmentBadge(next)
        } else if session.isRun, session.treadmillNeedsManualControl, let speed = session.state.targetSpeedKmh {
            Label(String(format: "Set %.1f km/h and %.1f %% on the treadmill", speed, session.state.targetIncline ?? 0),
                  systemImage: "slider.horizontal.3")
                .font(.title3.weight(.bold)).foregroundStyle(.white)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(Color.accent, in: Capsule())
        } else if let notice = session.treadmillBeltNotice {
            Label(notice, systemImage: "figure.run")
                .font(.footnote.weight(.semibold)).multilineTextAlignment(.center)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
        } else if let notice = session.slopeNotice {
            Label(notice, systemImage: "mountain.2")
                .font(.footnote.weight(.semibold)).multilineTextAlignment(.center)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
        } else if let level = session.guidedResistance, let current = session.live.resistanceLevel, level != current {
            Label("Resistance \(current) → \(level)", systemImage: level > current ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                .font(.title3.weight(.bold)).foregroundStyle(.white)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(Color.accent, in: Capsule())
        } else if let notice = session.notice {
            Label(notice, systemImage: "slider.horizontal.3")
                .font(.footnote.weight(.semibold)).multilineTextAlignment(.center)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
        } else if let message = session.hint.message {
            Text(message).font(.headline).padding(.horizontal, 16).padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
        }
    }

    /// Zone colour of the current power (by % of FTP); nil while not pedalling.
    private var powerZoneColor: Color? {
        guard let watts = session.live.powerWatts, watts > 0, session.ftp > 0 else { return nil }
        return IntensityZone(intensityPercent: Double(watts) / Double(session.ftp) * 100).color
    }

    /// Heart rate, coloured by zone (% of the maximum heart rate in the profile) with the zone as the small line.
    private func heartRateTile(_ live: BikeSample, compact: Bool, valueSize: CGFloat) -> some View {
        let zone = live.heartRate.flatMap { $0 > 0 ? HeartRateZone(bpm: $0, maxHeartRate: session.maxHeartRate) : nil }
        return Tile(title: "Heart rate", value: live.heartRate.map(String.init) ?? "--", unit: "bpm",
                    target: zone.map { "zone \($0.rawValue)" }, compact: compact, valueSize: valueSize,
                    valueColor: zone?.color)
    }

    // MARK: Landscape columns

    @ViewBuilder private func leftColumn(_ live: BikeSample, _ st: EngineState, valueSize: CGFloat) -> some View {
        if session.isRun {
            heartRateTile(live, compact: true, valueSize: valueSize)
            paceTile(live, compact: true, valueSize: valueSize)
            inclineTile(live, st, compact: true, valueSize: valueSize)
        } else {
            heartRateTile(live, compact: true, valueSize: valueSize)
            Tile(title: "Cadence", value: live.cadenceRpm.map { String(Int($0.rounded())) } ?? "0", unit: "rpm",
                 target: st.targetCadence.map { "target \($0)" }, compact: true, valueSize: valueSize)
            Tile(title: "Speed", value: live.speedKmh.map { String(format: "%.1f", $0) } ?? "0.0", unit: "km/h", compact: true, valueSize: valueSize)
        }
    }

    @ViewBuilder private func rightColumn(_ live: BikeSample, _ st: EngineState, valueSize: CGFloat) -> some View {
        if session.isRun {
            speedTile(live, st, compact: true, valueSize: valueSize)
            thresholdTile(live, compact: true, valueSize: valueSize)
            Tile(title: "Distance", value: String(format: "%.2f", session.distanceMeters / 1000), unit: "km", compact: true, valueSize: valueSize)
        } else {
            Tile(title: "Power", value: live.powerWatts.map(String.init) ?? "0", unit: "W",
                 target: session.targetWatts.map { "target \($0)" }, compact: true, valueSize: valueSize, valueColor: powerZoneColor)
            Tile(title: "FTP", value: String(Int((Double(live.powerWatts ?? 0) / Double(session.ftp) * 100).rounded())), unit: "%", compact: true, valueSize: valueSize, valueColor: powerZoneColor)
            Tile(title: "Distance", value: String(format: "%.2f", session.distanceMeters / 1000), unit: "km", compact: true, valueSize: valueSize)
        }
    }

    // MARK: Treadmill tiles

    /// Zone colour of the current speed (by % of the threshold speed); nil while standing still.
    private var runZoneColor: Color? {
        guard let kmh = session.live.speedKmh, kmh > 0.5, session.thresholdSpeedKmh > 0 else { return nil }
        return IntensityZone(intensityPercent: kmh / session.thresholdSpeedKmh * 100, sport: .running).color
    }

    private func speedTile(_ live: BikeSample, _ st: EngineState, compact: Bool, valueSize: CGFloat) -> some View {
        Tile(title: "Speed", value: live.speedKmh.map { String(format: "%.1f", $0) } ?? "0.0", unit: "km/h",
             target: st.targetSpeedKmh.map { String(format: "target %.1f", $0) }, compact: compact, valueSize: valueSize,
             valueColor: runZoneColor)
    }

    private func paceTile(_ live: BikeSample, compact: Bool, valueSize: CGFloat) -> some View {
        Tile(title: "Pace", value: live.speedKmh.flatMap { RunMath.pace(speedKmh: $0) } ?? "--", unit: "min/km",
             compact: compact, valueSize: valueSize)
    }

    private func inclineTile(_ live: BikeSample, _ st: EngineState, compact: Bool, valueSize: CGFloat) -> some View {
        Tile(title: "Incline", value: String(format: "%.1f", live.inclinePercent ?? st.targetIncline ?? 0), unit: "%",
             target: st.targetIncline.map { String(format: "target %.1f", $0) }, compact: compact, valueSize: valueSize)
    }

    private func thresholdTile(_ live: BikeSample, compact: Bool, valueSize: CGFloat) -> some View {
        let pct = session.thresholdSpeedKmh > 0 ? (live.speedKmh ?? 0) / session.thresholdSpeedKmh * 100 : 0
        return Tile(title: "Threshold", value: String(Int(pct.rounded())), unit: "%", compact: compact, valueSize: valueSize,
                    valueColor: runZoneColor)
    }

    /// One column of three tiles over the full height (landscape).
    private func sideTiles<Content: View>(valueSize: CGFloat,
                                          @ViewBuilder _ content: (BikeSample, EngineState) -> Content) -> some View {
        VStack(spacing: 10) { content(session.live, session.state) }
            .frame(maxHeight: .infinity)
    }

    @ViewBuilder private func tiles(compact: Bool, valueSize: CGFloat) -> some View {
        let st = session.state
        let live = session.live
        if session.isRun {
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    speedTile(live, st, compact: compact, valueSize: valueSize)
                    paceTile(live, compact: compact, valueSize: valueSize)
                    inclineTile(live, st, compact: compact, valueSize: valueSize)
                }
                GridRow {
                    heartRateTile(live, compact: compact, valueSize: valueSize)
                    thresholdTile(live, compact: compact, valueSize: valueSize)
                    Tile(title: "Distance", value: String(format: "%.2f", session.distanceMeters / 1000), unit: "km", compact: compact, valueSize: valueSize)
                }
                GridRow {
                    Tile(title: "Calories", value: String(Int(session.kilocalories.rounded())), unit: "CAL", compact: compact, valueSize: valueSize)
                    Color.clear.frame(height: 0)             // an empty cell must not claim the free height (it made the row grow)
                    Color.clear.frame(height: 0)
                }
            }
        } else {
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                heartRateTile(live, compact: compact, valueSize: valueSize)
                Tile(title: "Cadence", value: live.cadenceRpm.map { String(Int($0.rounded())) } ?? "0", unit: "rpm",
                     target: st.targetCadence.map { "target \($0)" }, compact: compact, valueSize: valueSize)
                Tile(title: "Power", value: live.powerWatts.map(String.init) ?? "0", unit: "W",
                     target: session.targetWatts.map { "target \($0)" }, compact: compact, valueSize: valueSize, valueColor: powerZoneColor)
            }
            GridRow {
                Tile(title: "FTP", value: String(Int((Double(live.powerWatts ?? 0) / Double(session.ftp) * 100).rounded())), unit: "%", compact: compact, valueSize: valueSize, valueColor: powerZoneColor)
                Tile(title: "Speed", value: live.speedKmh.map { String(format: "%.1f", $0) } ?? "0.0", unit: "km/h", compact: compact, valueSize: valueSize)
                Tile(title: "Calories", value: String(Int(session.kilocalories.rounded())), unit: "CAL", compact: compact, valueSize: valueSize)
            }
            GridRow {
                Tile(title: "Resistance", value: live.resistanceLevel.map(String.init) ?? "--", unit: "level", compact: compact, valueSize: valueSize)
                Tile(title: "Distance", value: String(format: "%.2f", session.distanceMeters / 1000), unit: "km", compact: compact, valueSize: valueSize)
                Color.clear.frame(height: 0)             // an empty cell must not claim the free height (it made the row grow)
            }
        }
        }
    }

    /// One number size for every tile in portrait, chosen so that the widest value ("12.34" km, "1234" kcal) fits the
    /// tile next to the side column. The units sit beside the titles there, so the numbers have the whole tile width and
    /// no tile has to shrink its number on its own (which made speed, resistance and distance look different).
    private func portraitValueSize(width: CGFloat) -> CGFloat {
        let railWidth: CGFloat = (showsRails || showsPowerRail) ? 52 + 10 : 0
        let tileWidth = (width - 32 - railWidth - 20) / 3                 // screen padding, side column, two grid gaps
        let textWidth = tileWidth - 24                                    // tile padding
        return min(64, max(24, textWidth / 2.8))                           // "12.34" is about 2.7 em wide
    }

    /// Manual resistance only in free segments; in targeted segments the bike holds the power (ERG).
    private var resistanceStepper: some View {
        HStack {
            Text("Resistance").font(.headline)
            Spacer()
            Stepper(value: Binding(get: { session.manualResistance }, set: { session.setResistance($0) }),
                    in: MachineConnection.resistanceLevels) {
                Text("\(session.manualResistance)").monospacedDigit().frame(minWidth: 32, alignment: .trailing)
            }
            .fixedSize()
        }
        .padding(12).background(Color.surfaceRaised, in: RoundedRectangle(cornerRadius: 14))
    }

    /// Free segments: the rider sets the resistance (bike) or the belt speed and incline (treadmill) by hand.
    @ViewBuilder private var manualControls: some View {
        if session.isOverridingWorkout {                 // the columns on the sides replaced the workout's targets
            Button { session.followWorkout() } label: {
                Label("Follow workout", systemImage: session.workout.sport.symbolName)
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        if !session.isRun, session.state.targetWatts == nil, !session.isGuided {
            resistanceStepper
        }
    }

    // MARK: Power column (bike)

    /// A column of target powers on the right for bikes. A pick inside a workout segment overrides the workout until
    /// "Follow workout" is pressed; the segment's own target stays visible as an outlined button.
    private var showsPowerRail: Bool { !session.isRun }

    private func powerRail(landscape: Bool) -> some View {
        let target = session.targetWatts
        let zone = target.map { IntensityZone(intensityPercent: Double($0) / Double(max(session.ftp, 1)) * 100).color }
        return StepRail(title: "Power", unit: "W", stops: session.powerStops,
                        current: target.map(Double.init),
                        target: session.powerPlan.overridden ? session.state.targetWatts.map(Double.init) : nil,
                        scrollAnchor: Double(session.live.powerWatts ?? session.ftp),
                        tint: zone ?? .accentColor,
                        width: landscape ? Tuning.railWidthLandscape : Tuning.powerRailWidthPortrait, format: formatStop, onSelect: session.setPower)
    }

    // MARK: Speed and incline sliders (treadmill)

    /// Sliders on both sides for runs, unless the treadmill cannot take commands (the banner says what to do then).
    private var showsRails: Bool { session.isRun && !session.treadmillNeedsManualControl }

    private func formatStop(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    private func inclineRail(landscape: Bool) -> some View {
        StepRail(title: "Incline", unit: "%", stops: session.inclineStops,
                 current: session.live.inclinePercent ?? (session.inclineOverridden ? nil : session.state.targetIncline) ?? session.manualIncline,
                 target: session.state.targetIncline, tint: .orange,
                 width: landscape ? Tuning.railWidthLandscape : Tuning.speedInclineRailWidthPortrait, format: formatStop, onSelect: session.setIncline)
    }

    private func speedRail(landscape: Bool) -> some View {
        StepRail(title: "Speed", unit: "km/h", stops: session.speedStops,
                 current: session.live.speedKmh ?? (session.speedOverridden ? nil : session.state.targetSpeedKmh) ?? session.manualSpeed,
                 target: session.state.targetSpeedKmh, tint: runZoneColor ?? .accentColor,
                 width: landscape ? Tuning.railWidthLandscape : Tuning.speedInclineRailWidthPortrait, format: formatStop, onSelect: session.setSpeed)
    }

    private var controls: some View {
        HStack(spacing: 16) {
            Button(session.isRunning ? "Pause" : "Start") {
                session.isRunning ? session.pause() : (session.elapsedIsZero ? session.start() : session.resume())
            }.buttonStyle(.borderedProminent)
            Button("Skip") { session.skipSegment() }.buttonStyle(.bordered)
            Button("Finish", role: .destructive) { askingToFinish = true }.buttonStyle(.bordered)
        }
        .controlSize(.large)
    }

    /// Ends the ride without keeping anything: no record, no draft, nothing for Health or reports.
    private func discard() {
        _ = session.finish()
        RideDraftStore.clear()
        dismiss()
    }

    private func finish() {
        let rec = session.finish()
        guard rec.samples.count >= RideDraft.minimumSamples else {   // too short to be worth saving
            RideDraftStore.clear()
            dismiss()
            return
        }

        // Stats use the rider's real FTP (the ramp test runs against a 100 W reference).
        let ftp = store.profile.ftp
        let threshold = session.isRun ? session.thresholdSpeedKmh : 0
        let ride = RideRecord(stats: RideStats.from(recording: rec, ftp: ftp, thresholdSpeedKmh: threshold),
                              workoutTitle: session.workout.title, ftp: ftp, samples: rec.samples,
                              sport: rec.sport, thresholdSpeedKmh: threshold)
        context.insert(ride)
        context.saveLogged()
        RideDraftStore.clear()                                       // stored for real: the draft is obsolete
        cloud.requestSync(force: true)                               // FIT file on the device, then iCloud
        finished = FinishedRide(ride: ride, workoutID: session.workout.id, beltNeedsStopping: session.beltNeedsStopping)
    }
}

extension RideSession { var elapsedIsZero: Bool { engine.elapsed == 0 } }

struct Tile: View {
    let title: String, value: String, unit: String
    var target: String? = nil
    var compact = false
    /// Point size of the number; the caller scales it with the space available.
    var valueSize: CGFloat = 36
    /// Colour of the number (the power zone for power and FTP); the normal text colour when nil.
    var valueColor: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 0 : 2) {
            if compact {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
            } else {                                   // portrait: the unit sits beside the title, the number gets the full width
                HStack(spacing: 4) {
                    Text(title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    Text(unit).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: valueSize, weight: .semibold, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.5).lineLimit(1)
                    .foregroundStyle(valueColor ?? Color.primary)
                if compact { Text(unit).font(.callout).foregroundStyle(.secondary) }
            }
            if !compact || target != nil { Text(target ?? " ").font(.footnote).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, maxHeight: compact ? .infinity : nil, alignment: compact ? .center : .leading)
        .padding(compact ? 8 : 12)
        .background(Color.surfaceRaised, in: RoundedRectangle(cornerRadius: 14))
    }
}
