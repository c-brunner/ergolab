// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Observation
import UIKit
import ErgoLabKit

/// Glue between the deterministic engine, the live bike data and the recorder.
/// Ticks once per second from a monotonic clock (so a late tick doesn't make the workout drift).
@MainActor
@Observable
final class RideSession {
    private(set) var engine: WorkoutEngine
    private(set) var state: EngineState
    private(set) var live = BikeSample()
    private(set) var hint: CoachingHint = .free
    private(set) var isRunning = false
    private(set) var samples: [RideSample] = []
    /// What the plan chart draws as the achieved line and the recorded incline, one value per sample, added as the
    /// samples are (power as % of FTP or belt speed as % of the threshold speed, 3 s average; incline for runs). Kept
    /// here so the chart does not rebuild them from all samples every second.
    private(set) var achievedHistory: [Double?] = []
    private(set) var inclineHistory: [Double?] = []
    /// Heart rate (bpm) of every second from the start; `nil` while no strap or machine reports one.
    private(set) var heartRateHistory: [Double?] = []
    /// The plan time (`engine.elapsed`) of every recorded second. In a distance segment the plan time does not follow the
    /// clock, so the chart places the lines of the three series above by this, not by the second.
    private(set) var planTimeHistory: [Double] = []
    /// True once any heart rate was recorded, so the chart only draws the line for riders who have a sensor.
    private(set) var hasHeartRate = false
    @ObservationIgnored private var rawAchieved: [Double?] = []
    var kilocalories: Double { energy.kilocalories }
    /// Distance so far: the bike's own counter when it has one, otherwise integrated from speed (the
    /// R-Q002 sends no distance), the same rule as the summary (`RideRecording.distanceMeters`).
    private(set) var distanceMeters = 0.0
    /// The route of a course ride, for the map; `nil` for every other workout.
    let track: CourseTrack?
    /// Manual resistance level (0...80), used in free segments.
    private(set) var manualResistance = 20
    /// A short message for the rider when the app changes how it controls the bike.
    private(set) var notice: String?
    private var ergMonitor = ERGMonitor()
    private var resistanceMonitor = ResistanceEffectMonitor()
    /// Level to set on the bike's own controls (same scale as the bike's reported resistance) when the bike
    /// ignores resistance commands. `nil` when the power is on target or nothing is being asked.
    private(set) var guidedResistance: Int?
    /// True when the app can only advise, not control, the bike's resistance.
    var isGuided: Bool { bike.resistanceControlUnavailable }
    /// Said for the first seconds of a course on a trainer that simulates the slope.
    var slopeNotice: String? {
        guard isSlopeMode, !isRunning || state.elapsed < 20 else { return nil }
        return "Slope simulation: the trainer follows the route's grade. The power is yours; the target guides you."
    }
    /// The bike is given the route's grade instead of a target power: a course on a trainer that simulates slopes, until the rider
    /// picks a power by hand. The target power then only guides the rider's effort (the coaching hint).
    var isSlopeMode: Bool {
        !isRun && state.targetGrade != nil && !powerPlan.overridden && bikeControl.usesSlope(bike.traits)
    }


    let workout: Workout
    let ftp: Int
    /// Treadmill rides: reference speed (km/h) and the rider's weight, for targets and calories.
    let thresholdSpeedKmh: Double
    let weightKg: Double
    /// For colouring the heart rate by zone.
    let maxHeartRate: Int
    let startDate = Date()
    var isRun: Bool { workout.sport == .running }
    /// Speed (km/h) and incline (%) the rider chose with the buttons in free segments of a run.
    private(set) var manualSpeed: Double
    private(set) var manualIncline = 0.0
    /// The rider picked a speed / incline during a workout segment that has its own target: the workout no longer
    /// drives that value until "Follow workout" is pressed.
    private(set) var controlPlan = TreadmillControlPlan()
    var speedOverridden: Bool { controlPlan.speedOverridden }
    var inclineOverridden: Bool { controlPlan.inclineOverridden }
    /// Bikes: the power the rider picked on the power column, and whether it replaces the workout's targets.
    private(set) var powerPlan = PowerTargetPlan()
    /// What the rider picked on the columns replaces the workout's targets (a button hands control back).
    var isOverridingWorkout: Bool { isRun ? controlPlan.isOverriding : powerPlan.overridden }
    /// The target power in use: the workout's, or the rider's pick (bikes). `nil` = free, the rider sets the resistance.
    var targetWatts: Int? { powerPlan.effectiveTarget(workoutTarget: state.targetWatts) }
    /// Stops of the power column (Devices > Cycling > Power steps), read when the ride starts.
    let powerStops: [Double]

    @ObservationIgnored private let bike: MachineConnection
    @ObservationIgnored private var machineRequested = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var recentPower: [Int] = []
    private var energy = RideEnergy()
    /// Real riding time and the samples due for it (see `RideClock`); `lastTick` is the last time it was read.
    @ObservationIgnored private var clock = RideClock()
    @ObservationIgnored private var lastTick: ContinuousClock.Instant?
    @ObservationIgnored private var tickCount = 0
    @ObservationIgnored private var powerController: PowerResistanceController
    @ObservationIgnored private var guideController: PowerResistanceController
    /// How courses control a bike, and the power adjustment per machine (Devices > Cycling > Course control).
    @ObservationIgnored private let bikeControl = BikeControlSettings.load(from: UserDefaults.standard.data(forKey: BikeControlSettings.storageKey))
    /// The grade last sent to the machine in slope simulation; `nil` when the machine is not in that mode.
    @ObservationIgnored private var lastSentGrade: Double?

    init(workout: Workout, ftp: Int, profile: UserProfile = UserProfile(), bike: MachineConnection, course: [GeoPoint]? = nil) {
        self.workout = workout
        self.track = course.map { CourseTrack(points: $0) }
        self.ftp = ftp
        self.thresholdSpeedKmh = profile.thresholdSpeedKmh
        self.weightKg = profile.weightKg
        self.maxHeartRate = profile.effectiveMaxHeartRate()
        self.powerStops = PowerSteps.load(from: UserDefaults.standard.data(forKey: PowerSteps.storageKey)).stops.map(Double.init)
        let limits = TreadmillLimits.current
        self.speedStep = limits.speedStepWidth
        self.inclineStep = limits.inclineStepWidth
        self.manualSpeed = RunMath.speedKmh(percent: 60, threshold: profile.thresholdSpeedKmh)
        self.bike = bike
        let settings = ResistanceControlSettings.decode(UserDefaults.standard.data(forKey: ResistanceControlSettings.storageKey) ?? Data())
        powerController = PowerResistanceController(range: (MachineConnection.resistanceLevels.lowerBound + 1)...MachineConnection.resistanceLevels.upperBound,
                                                    settings: settings)
        guideController = PowerResistanceController(settings: settings)
        // Use a local: reading `self.engine` here would use `self` before every property is initialised.
        let engine = WorkoutEngine(workout: workout, ftp: ftp, thresholdSpeedKmh: profile.thresholdSpeedKmh)
        self.engine = engine
        self.state = engine.state
        refreshStops()
    }

    // MARK: Count-in

    /// The number on the count-in screen: 5 down to 1, then 0 for "GO"; `nil` when there is no count-in on screen.
    private(set) var countdown: Int?
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var hasBegun = false

    /// What the count-in screen says about the machine and the sensors, which connect while it counts.
    struct ConnectionLine: Identifiable {
        let id: String
        let text: String
        let ok: Bool
    }

    /// Set when the connected machine is of the other kind than the workout (a treadmill for a cycling workout, or the reverse).
    var machineMismatchNote: String? {
        guard let kind = bike.machineSport, kind != workout.sport else { return nil }
        return "The connected machine is a \(kind.machineName), this is a \(workout.sport.title.lowercased()) workout. Choose another under Devices."
    }

    var connectionLines: [ConnectionLine] {
        var lines: [ConnectionLine] = []
        switch bike.state {
        case .connected(let name):
            if let note = machineMismatchNote { lines.append(ConnectionLine(id: "machine", text: note, ok: false)) }
            else { lines.append(ConnectionLine(id: "machine", text: "\(name) connected", ok: true)) }
        case .connecting(let name): lines.append(ConnectionLine(id: "machine", text: "Connecting to \(name)…", ok: false))
        case .failed(let reason): lines.append(ConnectionLine(id: "machine", text: reason, ok: false))
        default:
            lines.append(ConnectionLine(id: "machine",
                                        text: bike.defaultMachine(for: workout.sport) == nil
                                            ? "No \(workout.sport.machineName) chosen (Devices tab)" : "Looking for the \(workout.sport.machineName)…",
                                        ok: false))
        }
        for sensor in bike.rememberedSensors where sensor.sports.contains(workout.sport) {
            let connected = bike.isConnected(sensor)
            lines.append(ConnectionLine(id: sensor.id.uuidString, text: connected ? "\(sensor.name) connected" : "Looking for \(sensor.name)…", ok: connected))
        }
        return lines
    }

    /// Opens the workout: connects the machine and the sensors at once and counts in. The workout starts at "GO", also when
    /// a machine is not connected yet (it then joins as soon as it answers).
    func begin() {
        guard !hasBegun, !isRunning else { return }
        hasBegun = true
        connectMachine()
        UIApplication.shared.isIdleTimerDisabled = true
        countdown = Tuning.countdownSeconds
        RideSounds.shared.prepare()
        RideSounds.shared.play(.tick)
        countdownTask = Task { [weak self] in
            for number in stride(from: Tuning.countdownSeconds - 1, through: 0, by: -1) {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.countdown = number
                RideSounds.shared.play(number > 0 ? .tick : .go)
            }
            self?.start()                                    // 0 = "GO": the workout begins now
            try? await Task.sleep(for: .seconds(Tuning.countdownGoSeconds))
            guard !Task.isCancelled else { return }
            self?.countdown = nil
        }
    }

    /// Starts the workout now, without waiting for the rest of the count-in.
    func skipCountdown() {
        guard let number = countdown, number > 0 else { return }
        countdownTask?.cancel()
        countdown = nil
        RideSounds.shared.play(.go)
        start()
    }

    /// Leaves before the workout started: nothing was recorded, so nothing is saved, and the machine is released.
    func abortBeforeStart() {
        ended = true
        countdownTask?.cancel()
        liveTask?.cancel()
        countdown = nil
        bike.onReady = nil
        bike.endWorkout()
        RideSounds.shared.shutdown(after: 0)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func connectMachine() {
        guard !machineRequested else { return }              // the machine and the sensors are connected for this workout only
        machineRequested = true
        bike.onReady = { [weak self] in self?.machineReady() }
        bike.beginWorkout(sport: workout.sport)
        startLiveUpdates()
    }

    /// Keeps the live values (tiles, steppers, hints) following the machine for as long as the workout screen is open: also
    /// during the count-in, while the workout is paused and after it has ended. The clock and the recording are separate
    /// (`tick()`), so a pause stops them but not the display.
    @ObservationIgnored private var liveTask: Task<Void, Never>?

    private func startLiveUpdates() {
        liveTask?.cancel()
        liveTask = Task { [weak self] in
            while !Task.isCancelled {
                if let self, self.live != self.bike.latest { self.live = self.bike.latest }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        connectMachine()                                     // normally done by begin() already
        refreshStops()                                       // the treadmill may have reported its ranges since
        UIApplication.shared.isIdleTimerDisabled = true      // keep the screen on during a ride
        bike.send(.start)                                    // start/resume the machine (after control was granted)
        bike.configureRider(weightKg: weightKg)
        lastSentGrade = nil                                  // a resumed trainer gets its grade again
        controlPlan.resend()                                 // a resumed treadmill gets its targets again
        if !isRun, bike.usesResistanceFallback { bike.setResistanceLevel(manualResistance) }
        applyTarget()
        lastTick = ContinuousClock().now
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }       // a cancelled sleep ends early: no last tick after a pause or the end
                self?.tick()
            }
        }
    }

    /// The machine accepted control (the connection was just made or restored): send what could not be delivered before.
    private func machineReady() {
        guard isRunning else { return }                      // paused: resume() sends everything again
        refreshStops()
        bike.send(.start)
        bike.configureRider(weightKg: weightKg)
        lastSentGrade = nil
        controlPlan.resend()
        if !isRun, bike.usesResistanceFallback { bike.setResistanceLevel(manualResistance) }
        applyTarget()
    }

    func pause() {
        flush()                                              // the part of a second since the last tick counts too
        saveDraft()
        isRunning = false
        task?.cancel()
        bike.send(.pause)
        // The screen stays on while paused: the screen is switched off only by finishing or leaving the workout
        // (`finish()`, `abortBeforeStart()`), so a pause cannot lock the phone in the middle of a workout.
    }

    func resume() { start() }

    /// A treadmill that does not accept speed commands: the ride shows the targets and the rider sets them.
    var treadmillNeedsManualControl: Bool {
        guard isRun, let f = bike.features else { return false }
        return !f.targetSpeed
    }

    /// The treadmill cannot be started or stopped over Bluetooth (NordicFTMS): tells the rider to use its own buttons.
    var treadmillBeltNotice: String? {
        guard isRun, bike.startStopUnsupported, !isRunning || state.elapsed < 20 else { return nil }
        return "Start and stop the belt on the treadmill itself. The app still sets speed and incline."
    }

    /// True when the ride is a run on a treadmill that cannot be stopped over Bluetooth: when the ride ends the belt keeps
    /// moving at its last speed until the rider stops it on the treadmill.
    var beltNeedsStopping: Bool { isRun && bike.startStopUnsupported }

    /// For the ride screen's "bike disconnected" banner.
    var bikeState: MachineConnection.State { bike.state }

    func setResistance(_ level: Int) {
        manualResistance = level.clamped(to: MachineConnection.resistanceLevels)
        powerPlan.followWorkout()                            // picking a resistance by hand ends a picked target power
        resistanceMonitor.commandSent(commandedLevel: manualResistance, reportedLevel: live.resistanceLevel)
        bike.setResistanceLevel(manualResistance)
    }

    /// The stops of the speed and incline columns (steps inside the treadmill's limits). Worked out when the session is
    /// made and when the ride starts, not on every render.
    private(set) var speedStops: [Double] = []
    private(set) var inclineStops: [Double] = []

    private func refreshStops() {
        guard isRun else { return }
        speedStops = QuickSteps.speeds(in: bike.effectiveSpeedRange, step: speedStep)
        inclineStops = QuickSteps.inclines(in: bike.effectiveInclineRange, step: inclineStep)
    }
    /// Button widths of the two columns (Devices > Running > Speed and incline limits), read when the ride starts.
    private let speedStep: Double
    private let inclineStep: Double

    /// Free segments of a run: the rider picked a belt speed on the slider.
    func setSpeed(_ kmh: Double) {
        let range = bike.effectiveSpeedRange
        manualSpeed = kmh.clamped(to: range)
        controlPlan.noteSpeedPick(targetSpeedKmh: state.targetSpeedKmh)
        bike.setTargetSpeed(manualSpeed)
    }

    /// Free segments of a run: the rider picked an incline on the slider.
    func setIncline(_ percent: Double) {
        let range = bike.effectiveInclineRange
        manualIncline = percent.clamped(to: range)
        controlPlan.noteInclinePick(targetInclinePercent: state.targetIncline)
        bike.setTargetIncline(manualIncline)
    }

    /// Hands speed and incline back to the workout: the current segment's targets are sent again at once.
    func followWorkout() {
        if isRun { controlPlan.followWorkout() } else { powerPlan.followWorkout() }
        applyTarget()                                        // bikes without ERG adjust the resistance on the next tick
    }

    /// Bikes: the rider picked a target power on the power column. Inside a workout segment this overrides the workout.
    func setPower(_ watts: Double) {
        powerPlan.pick(Int(watts.rounded()), workoutTarget: state.targetWatts)
        applyTarget()
    }

    func skipSegment() {
        engine.skipToNextSegment()
        state = engine.state
        controlPlan.resend()
        powerPlan.segmentChanged(workoutTarget: state.targetWatts)
        applyTarget()
    }

    /// Set when the ride is saved, discarded or abandoned: nothing may write a draft after that, or the next launch would offer
    /// to recover a ride that was finished long ago.
    @ObservationIgnored private var ended = false

    /// Snapshot of the ride so far, for crash recovery.
    func saveDraft() {
        guard !ended else { return }
        RideDraftStore.save(RideDraft(workout: workout, ftp: ftp, start: startDate, samples: samples,
                                      calories: Int(kilocalories.rounded()),
                                      thresholdSpeedKmh: isRun ? thresholdSpeedKmh : nil))
    }

    /// Ends the ride and returns what should be saved / exported.
    func finish() -> RideRecording {
        flush()
        ended = true
        task?.cancel()
        liveTask?.cancel()
        isRunning = false
        windDown()                                           // lowest speed, resistance or power first ...
        bike.send(.stop)                                     // ... then stop (a belt the app cannot stop stays at the lowest speed)
        bike.onReady = nil
        bike.endWorkout()                                    // let go of the machine and the sensors for other devices
        RideSounds.shared.shutdown()
        UIApplication.shared.isIdleTimerDisabled = false
        return RideRecording(start: startDate, samples: samples, calories: Int(kilocalories.rounded()), sport: workout.sport)
    }

    // MARK: -

    /// Real time since the clock was last read; 0 when the ride is not running.
    private func takeElapsed() -> TimeInterval {
        let now = ContinuousClock().now
        defer { lastTick = now }
        guard isRunning, let last = lastTick else { return 0 }
        return (now - last).seconds
    }

    /// Counts the time since the last tick before a pause or the end of the ride.
    private func flush() {
        guard isRunning else { return }
        live = bike.latest
        _ = account(takeElapsed())
    }

    /// Moves the workout and the recording forward by `dt` real seconds. A late tick (screen locked, app in the
    /// background) records every second it missed, with the values the bike delivered last, so the saved
    /// duration equals the time ridden. Returns true when the workout entered a new segment.
    private func account(_ dt: TimeInterval) -> Bool {
        // A distance segment (a course, or a segment with a length) advances with the distance covered (speed times time),
        // so it stands still while the rider does; a time segment advances with the clock.
        let changed = engine.advance(by: dt, meters: (live.speedKmh ?? 0) / 3.6 * dt)
        state = engine.state

        let due = clock.advance(by: dt)
        if due > 0 {
            // Every sample carries the power, speed and the distance so far (the ride screen's distance), also when the
            // bike reports no distance (R-Q002): then it is added up from the speed, second by second.
            for _ in 0..<due {
                if let d = live.distanceMeters { distanceMeters = Double(d) }
                else if let kmh = live.speedKmh { distanceMeters += kmh / 3.6 }
                samples.append(SampleBuilder.sample(sport: workout.sport, live: live, distanceMeters: distanceMeters, state: state))
                let achieved = SampleBuilder.achievedPercent(sport: workout.sport, live: live, ftp: ftp,
                                                             thresholdSpeedKmh: thresholdSpeedKmh)
                rawAchieved.append(achieved)
                achievedHistory.append(Smoothing.lastAverage(rawAchieved, window: Tuning.achievedSmoothingSeconds))
                inclineHistory.append(isRun ? live.inclinePercent : nil)
                heartRateHistory.append(live.heartRate.map(Double.init))
                planTimeHistory.append(engine.elapsed)
                if live.heartRate != nil { hasHeartRate = true }
            }
        }

        energy.add(sport: workout.sport, live: live, targetInclinePercent: state.targetIncline,
                   weightKg: weightKg, seconds: dt)
        return changed
    }

    private func tick() {
        guard isRunning, !ended else { return }
        live = bike.latest
        let dt = takeElapsed()
        let changed = account(dt)
        tickCount += 1

        if tickCount % Tuning.draftIntervalSeconds == 0 { saveDraft() }
        if tickCount % 5 == 0 { logDiagnostics() }                      // one diagnostics line per 5 s

        if isRun { controlRun(segmentChanged: changed) } else { controlBike(segmentChanged: changed) }
        if state.isFinished {
            RideSounds.shared.play(.finish)                             // the workout ended by itself
            windDown()                                                  // the workout is over: ease the machine off at once
            pause()
        }
    }

    /// Brings the machine to its easiest setting when the workout ends, so a belt is not left at the last speed
    /// and a bike is not left pushing against the last target. A treadmill goes to its lowest speed (also when it
    /// cannot be stopped from the app: then this is as far as the app can go), a bike to its lowest resistance or
    /// target power, whichever the app was using. It is sent at the end of the workout and again when the ride is
    /// saved, because some machines ignore a command that arrives right after a pause.
    private func windDown() {
        if isRun {
            bike.setTargetSpeed(bike.effectiveSpeedRange.lowerBound)
        } else if lastSentGrade != nil {
            bike.setSimulationGrade(0)                                  // flat road: nothing left pushing back
            lastSentGrade = nil
        } else if bike.resistanceControlUnavailable {
            return                                                      // the app never commanded this bike
        } else if bike.usesResistanceFallback {
            bike.setResistanceLevel(max(1, MachineConnection.resistanceLevels.lowerBound))
        } else if bike.supportsERG {
            bike.setTargetPower(bike.powerRange?.lowerBound ?? 0)
        }
    }

    private func logDiagnostics() {
        if isRun {
            bike.note("RUN target=\(state.targetSpeedKmh.map { String($0) } ?? "free") km/h incline=\(state.targetIncline.map { String($0) } ?? "free") speed=\(live.speedKmh ?? -1) incline=\(live.inclinePercent ?? -1) hr=\(live.heartRate ?? -1)")
        } else {
            let mode = bike.resistanceControlUnavailable ? "guided" : bike.usesResistanceFallback ? "resistance" : "ERG"
            bike.note("RIDE \(mode) target=\(targetWatts.map(String.init) ?? "free")\(powerPlan.overridden ? " (picked)" : "") power=\(live.powerWatts ?? -1) cadence=\(Int(live.cadenceRpm ?? -1)) resistance=\(live.resistanceLevel ?? -1) manual=\(manualResistance)")
        }
    }

    /// Treadmill: the belt holds its speed, so there is no coaching and no resistance.
    private func controlRun(segmentChanged changed: Bool) {
        hint = .free
        if changed { controlPlan.resend() }                             // a new segment sets its targets again
        applyTarget()                                                   // sends changes only (segment change, ramps)
    }

    /// Bike: coaching, then ERG, automatic resistance or guided advice, whichever this bike supports.
    private func controlBike(segmentChanged changed: Bool) {
        // Coaching: 3 s rolling average
        if changed { powerPlan.segmentChanged(workoutTarget: state.targetWatts) }
        recentPower.append(live.powerWatts ?? 0)
        if recentPower.count > 3 { recentPower.removeFirst() }
        let avg = Double(recentPower.reduce(0, +)) / Double(recentPower.count)
        hint = CoachingHint.evaluate(averageWatts: avg, targetWatts: targetWatts)

        if isSlopeMode {
            // The trainer follows the grade; the power is the rider's. Nothing to hold or judge.
            applyTarget()
            return
        }

        if !bike.usesResistanceFallback, bike.supportsERG, !bike.usesFEC {   // a Tacx trainer is known to hold the power
            let verdict = ergMonitor.update(targetWatts: targetWatts, measuredWatts: avg,
                                            cadence: live.cadenceRpm ?? 0)
            if verdict == .notFollowing {
                bike.markERGUnreliable()
                notice = "The bike ignores target power, so the app now adjusts resistance itself."
            }
        }

        if bike.usesResistanceFallback, !bike.resistanceCommandsTrusted, !bike.resistanceControlUnavailable {
            let v = resistanceMonitor.update(reportedLevel: live.resistanceLevel, cadence: live.cadenceRpm ?? 0)
            if v == .unresponsive {
                bike.markResistanceControlUnavailable()
                notice = "The bike does not react to resistance commands. Set the resistance on the bike itself; the app tells you which level."
            }
        }

        if bike.resistanceControlUnavailable {
            adviseResistance()
        } else if bike.usesResistanceFallback {
            adjustResistance()
        } else if changed || Int(engine.elapsed) % 5 == 0 {
            applyTarget()                                              // re-assert every 5 s; some bikes drop ERG
        }
    }

    private func applyTarget() {
        if isRun {
            let due = controlPlan.commands(targetSpeedKmh: state.targetSpeedKmh, targetInclinePercent: state.targetIncline)
            if let incline = due.inclinePercent { bike.setTargetIncline(incline) }
            if let speed = due.speedKmh { bike.setTargetSpeed(speed) }
            return
        }
        if isSlopeMode, let grade = state.targetGrade {
            if grade != lastSentGrade || tickCount % 5 == 0 {          // like ERG, asserted every 5 s
                bike.setSimulationGrade(grade)
                lastSentGrade = grade
            }
            return
        }
        lastSentGrade = nil
        guard !bike.usesResistanceFallback else { return }
        if let watts = targetWatts {
            bike.setTargetPower(bikeControl.commandedWatts(watts, forMachine: bike.connectedID ?? bike.defaultMachine(for: .cycling)?.id.uuidString))
        } else if bike.usesFEC {
            bike.setResistanceLevel(manualResistance)                  // free segment: a trainer would go on holding the last target
        }
    }

    /// Bikes that ignore resistance commands: work out which level the rider should set on the bike.
    /// Same model as `adjustResistance`, but the result is shown on screen instead of being sent.
    private func adviseResistance() {
        guidedResistance = guideController.advise(targetWatts: targetWatts, power: Double(live.powerWatts ?? 0),
                                                  cadence: live.cadenceRpm ?? 0, reportedLevel: live.resistanceLevel)
    }

    /// Bikes without ERG: set the resistance level that gives the target power (see `PowerResistanceController`).
    private func adjustResistance() {
        guard let level = powerController.update(targetWatts: targetWatts,
                                                 power: Double(live.powerWatts ?? 0),
                                                 cadence: live.cadenceRpm ?? 0,
                                                 reportedLevel: live.resistanceLevel) else { return }
        manualResistance = level
        resistanceMonitor.commandSent(commandedLevel: level, reportedLevel: live.resistanceLevel)
        bike.setResistanceLevel(level)
        bike.note("RESISTANCE -> \(level) (gain \(String(format: "%.3f", powerController.gain)))")
    }
}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
