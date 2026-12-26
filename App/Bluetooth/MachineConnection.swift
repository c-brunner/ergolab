// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import CoreBluetooth
import Observation
import ErgoLabKit

/// Scans for, connects to and talks to an FTMS machine (bike or treadmill) or a Tacx trainer (`FEC`), plus optional
/// HR / power / cadence sensors.
///
/// The app holds a Bluetooth connection only while a workout runs: `beginWorkout(sport:)` connects to the sport's default machine and
/// sensors, `endWorkout()` lets go of them again. Between workouts nothing is connected, so another phone or tablet can
/// use the machine and the sensors. (A connection made by hand on the Devices tab ends by itself after a few minutes.)
@MainActor
@Observable
final class MachineConnection: NSObject {

    enum State: Equatable {
        case idle, scanning, connecting(String), connected(String), failed(String)
    }

    struct Discovered: Identifiable, Equatable {
        let id: UUID
        let name: String
        let rssi: Int
    }

    // MARK: Published state
    private(set) var state: State = .idle
    private(set) var discovered: [Discovered] = []
    /// Merged latest values (bike + external sensors, see `mergedSample`).
    private(set) var latest = BikeSample()
    private(set) var controlGranted = false
    /// Called (main actor) each time the machine has granted control, also after the connection was restored: the ride
    /// then sends start and its current targets, which could not be delivered before the connection was up.
    @ObservationIgnored var onReady: (() -> Void)?
    /// The machine answered Start/Resume or Stop/Pause with "not supported" (the NordicTrack X16 with NordicFTMS does):
    /// the belt must be started and stopped on the treadmill itself, speed and incline still work.
    private(set) var startStopUnsupported = false
    /// External sensors (heart-rate strap, power meter, cadence sensor) that are connected.
    private(set) var connectedSensors: [String] = []
    private(set) var isSensorScan = false
    /// Raw range from 0x2AD6 (protocol units, 0.1 resolution). Needed to map the UI scale to the bike.
    private(set) var resistanceRawRange: ClosedRange<Int>?
    /// Resistance on the same scale as the level the bike reports in Indoor Bike Data (R-Q002: 1...80).
    /// The ride's closed loop and the stepper work in these units.
    static let resistanceLevels = 0...80
    /// Slowest belt speed of a NordicTrack X16 running NordicFTMS (km/h); the treadmill reports 1.49.
    static let nordicMinimumSpeedKmh = 1.4
    /// Raw command units (0.1) per reported level: raw 250 gave a reported level of 50 on the R-Q002.
    private(set) var powerRange: ClosedRange<Int>?
    /// Read from 0x2ACC after connecting. `nil` until known.
    private(set) var features: FTMS.MachineFeatures?
    /// What kind of machine is connected, known once its data characteristic has been found:
    /// Indoor Bike Data means a bike, Treadmill Data a treadmill. `nil` while unknown.
    private(set) var machineSport: Sport?
    /// The connected bike is a Tacx trainer controlled with FE-C messages instead of FTMS (NEO 2T). It really holds target
    /// power, and it keeps the last target until it gets another command.
    private(set) var usesFEC = false
    /// Identifier of the connected machine (the key of its power adjustment in `BikeControlSettings`).
    var connectedID: String? { bike?.identifier.uuidString }
    /// What a course needs to know to choose between target power and slope simulation.
    var traits: BikeTraits {
        BikeTraits(usesFEC: usesFEC, supportsSimulation: features?.simulation ?? false,
                   supportsTargetPower: features?.targetPower ?? false, resistanceCommandsTrusted: resistanceCommandsTrusted)
    }
    /// Treadmills: supported belt speed (km/h) and incline (%), read from 0x2AD4 / 0x2AD5.
    private(set) var speedRangeKmh: ClosedRange<Double>?
    private(set) var inclineRangePercent: ClosedRange<Double>?
    /// Speed and incline limits in force: the rider's own (the Devices tab), else what the treadmill reports.
    var effectiveSpeedRange: ClosedRange<Double> { TreadmillLimits.current.speedRange(reported: speedRangeKmh) }
    var effectiveInclineRange: ClosedRange<Double> { TreadmillLimits.current.inclineRange(reported: inclineRangePercent) }
    /// Smallest incline step the treadmill reports (NordicTrack X16: 0.5 %); targets are rounded to it.
    private(set) var inclineStepPercent = 0.1
    /// Device Information of the bike (manufacturer, model, firmware...), in display order.
    private(set) var deviceInfo: [(label: String, value: String)] = []
    var supportsERG: Bool { features?.targetPower ?? false }
    /// True when the bike cannot hold a target power but accepts resistance commands:
    /// the ride then steers the resistance level itself (see `ResistanceController`).
    var usesResistanceFallback: Bool {
        guard let f = features else { return false }
        return (!f.targetPower || ergUnreliable) && f.targetResistance
    }
    /// Set by the ride when the bike accepted target-power commands but never followed them
    /// (see `ERGMonitor`). Reset on disconnect.
    private(set) var ergUnreliable = false
    func markERGUnreliable() { ergUnreliable = true }
    /// Set when resistance commands are accepted but never change the bike's resistance (R-Q002 bench tests).
    /// The ride then shows which level to set on the bike itself instead of sending commands.
    private(set) var resistanceControlUnavailable = false
    /// Bikes known to follow resistance commands (confirmed R-Q002): never switched to guided mode.
    private(set) var resistanceCommandsTrusted = false

    /// Rolling log of what was sent to the bike and what came back (and what the ride was doing), newest last.
    /// Shown under Devices > Diagnostics so a bike's behaviour can be shared and analysed.
    private(set) var diagnostics: [String] = []
    func note(_ text: String) {
        let stamp = Self.logFormat.string(from: Date())
        diagnostics.append("\(stamp) \(text)")
        if diagnostics.count > 600 { diagnostics.removeFirst(diagnostics.count - 600) }
    }
    @ObservationIgnored private static let logFormat: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f
    }()
    private static func hex(_ data: Data) -> String { data.map { String(format: "%02X", $0) }.joined(separator: " ") }
    func markResistanceControlUnavailable() { resistanceControlUnavailable = true }

    // MARK: Private
    @ObservationIgnored private var central: CBCentralManager!
    @ObservationIgnored private var peripherals: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var bike: CBPeripheral?
    /// Where commands are written: the FTMS control point, or the FE-C write characteristic of a Tacx trainer.
    @ObservationIgnored private var controlPoint: CBCharacteristic?
    @ObservationIgnored private var fecDecoder = FEC.Decoder()
    @ObservationIgnored private var externalHR: Int?
    @ObservationIgnored private var externalPower: Int?
    @ObservationIgnored private var externalCadence: Double?
    @ObservationIgnored private var cadenceCalc = CadenceCalculator()
    @ObservationIgnored private var sensorPeripherals: [CBPeripheral] = []

    private static func uuid(_ s: String) -> CBUUID { CBUUID(string: s) }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: Default machines (one per sport)

    /// The machine the app connects to when a workout of a sport starts. Stored as the Bluetooth identifier (stable per device,
    /// so an iPhone and an iPad each keep their own) and the name seen when it was chosen, because a machine that is switched
    /// off cannot tell us its name.
    struct DefaultMachine: Equatable {
        let id: UUID
        let name: String
    }

    nonisolated private static func key(_ sport: Sport, _ part: String) -> String { "defaultMachine.\(sport.rawValue).\(part)" }

    nonisolated private static func loadDefaults() -> [Sport: DefaultMachine] {
        let d = UserDefaults.standard
        // The single "preferred bike" of earlier versions becomes the cycling machine (choose the treadmill again under Devices).
        if let raw = d.string(forKey: "preferredBikeID"), d.string(forKey: key(.cycling, "id")) == nil {
            d.set(raw, forKey: key(.cycling, "id"))
            d.set(d.string(forKey: "preferredBikeName") ?? "Bike", forKey: key(.cycling, "name"))
        }
        d.removeObject(forKey: "preferredBikeID")
        d.removeObject(forKey: "preferredBikeName")
        var result: [Sport: DefaultMachine] = [:]
        for sport in Sport.allCases {
            guard let raw = d.string(forKey: key(sport, "id")), let id = UUID(uuidString: raw) else { continue }
            result[sport] = DefaultMachine(id: id, name: d.string(forKey: key(sport, "name")) ?? sport.machineName.capitalized)
        }
        return result
    }

    private(set) var defaultMachines: [Sport: DefaultMachine] = MachineConnection.loadDefaults()

    func defaultMachine(for sport: Sport) -> DefaultMachine? { defaultMachines[sport] }

    /// True while a workout is running: the connections are wanted, and a dropped one is restored.
    private(set) var workoutActive = false
    @ObservationIgnored private var endToken = 0
    @ObservationIgnored private var idleToken = 0
    /// A connection made by hand (Devices tab) is released after this long without a workout.
    private static let idleRelease: Duration = .seconds(300)
    /// Grace period between the end of a workout and letting go, so the last commands (lowest speed, stop) are delivered.
    private static let releaseDelay: Duration = .seconds(2)

    /// True while a connection to the remembered machine is pending (the app connects as soon as the machine is on).
    var isWaitingForPreferred: Bool {
        if case .connecting = state, let bike, defaultMachines.values.contains(where: { $0.id == bike.identifier }) { return true }
        return false
    }

    /// Makes a machine the default for a sport. The same machine can serve both sports (it only makes sense for one in practice).
    func setDefault(_ sport: Sport, id: UUID, name: String) {
        defaultMachines[sport] = DefaultMachine(id: id, name: name)
        UserDefaults.standard.set(id.uuidString, forKey: Self.key(sport, "id"))
        UserDefaults.standard.set(name, forKey: Self.key(sport, "name"))
    }

    func forgetDefault(_ sport: Sport) {
        defaultMachines[sport] = nil
        UserDefaults.standard.removeObject(forKey: Self.key(sport, "id"))
        UserDefaults.standard.removeObject(forKey: Self.key(sport, "name"))
    }

    /// Asks the system to connect to the remembered machine. The request stays pending without scanning or
    /// timing out and completes when the machine appears, so it costs almost no power while the machine is off.
    func connectDefault(for sport: Sport) {
        guard central.state == .poweredOn, let preferred = defaultMachine(for: sport), bike == nil else { return }
        switch state {
        case .idle, .failed: break
        default: return
        }
        guard let p = central.retrievePeripherals(withIdentifiers: [preferred.id]).first else {
            // Unknown to this device (for example after resetting Bluetooth settings): scan once to find it again.
            state = .failed("\(preferred.name) not found, scan for it again under Devices")
            return
        }
        peripherals[p.identifier] = p
        bike = p
        p.delegate = self
        state = .connecting(preferred.name)
        note("CONNECT waiting for \(preferred.name)")
        central.connect(p)
    }

    // MARK: Workout lifecycle

    /// The sport of the workout that is running (decides which default machine and which sensors are connected).
    private(set) var workoutSport: Sport?

    /// A workout starts: connect to the sport's default machine and the sensors used for it (whatever is already connected stays).
    func beginWorkout(sport: Sport) {
        endToken += 1                                   // cancels a release that is still waiting
        idleToken += 1
        workoutActive = true
        workoutSport = sport
        connectForWorkout()
    }

    /// The workout is over (saved or discarded): let go of the machine and the sensors, shortly after the last commands
    /// went out, so that the machine and the straps are free for another device.
    func endWorkout() {
        guard workoutActive else { return }
        workoutActive = false
        workoutSport = nil
        endToken += 1
        let token = endToken
        Task { [weak self] in
            try? await Task.sleep(for: Self.releaseDelay)
            guard let self, token == self.endToken, !self.workoutActive else { return }
            self.note("WORKOUT OVER, disconnecting")
            self.disconnect()
        }
    }

    private func connectForWorkout() {
        guard central.state == .poweredOn else { return }
        guard let sport = workoutSport else { return }
        if bike == nil {
            if defaultMachine(for: sport) != nil { connectDefault(for: sport) }
            else { state = .failed("No \(sport.machineName) chosen. Choose one under Devices.") }
        }
        for sensor in rememberedSensors where sensor.sports.contains(sport)
            && !sensorPeripherals.contains(where: { $0.identifier == sensor.id }) {
            guard let p = central.retrievePeripherals(withIdentifiers: [sensor.id]).first else { continue }
            peripherals[p.identifier] = p
            p.delegate = self
            sensorPeripherals.append(p)
            central.connect(p)                          // stays pending until the sensor is on
        }
    }

    /// Outside a workout a connection made by hand is released after a few minutes, so it cannot block another device for long.
    private func scheduleIdleRelease() {
        guard !workoutActive else { return }
        idleToken += 1
        let token = idleToken
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: Self.idleRelease)
                guard let self, token == self.idleToken, !self.workoutActive else { return }
                if self.isCalibrating { continue }      // let the calibration finish first
                self.note("IDLE for a while, disconnecting")
                self.disconnect()
                return
            }
        }
    }

    // MARK: Remembered sensors

    /// Heart-rate straps, power meters and cadence sensors the app connects to when a workout starts.
    /// `sports` says for which kind of workout the sensor is connected (a pedal power meter is of no use for running).
    struct RememberedSensor: Codable, Equatable, Identifiable {
        let id: UUID
        var name: String
        var sports: Set<Sport> = [.cycling, .running]

        init(id: UUID, name: String, sports: Set<Sport> = [.cycling, .running]) {
            self.id = id; self.name = name; self.sports = sports
        }

        enum CodingKeys: String, CodingKey { case id, name, sports }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(UUID.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            sports = try c.decodeIfPresent(Set<Sport>.self, forKey: .sports) ?? [.cycling, .running]   // saved before this existed
        }
    }

    private(set) var rememberedSensors: [RememberedSensor] = {
        UserDefaults.standard.data(forKey: "rememberedSensors")
            .flatMap { try? JSONDecoder().decode([RememberedSensor].self, from: $0) } ?? []
    }()

    private func remember(sensor: RememberedSensor) {
        rememberedSensors.removeAll { $0.id == sensor.id }
        rememberedSensors.append(sensor)
        saveRememberedSensors()
    }

    /// Chooses for which sport a remembered sensor is connected.
    func setSensor(_ id: UUID, sport: Sport, enabled: Bool) {
        guard let i = rememberedSensors.firstIndex(where: { $0.id == id }) else { return }
        if enabled { rememberedSensors[i].sports.insert(sport) } else { rememberedSensors[i].sports.remove(sport) }
        saveRememberedSensors()
    }

    func forgetSensor(_ id: UUID) {
        rememberedSensors.removeAll { $0.id == id }
        saveRememberedSensors()
        if let p = sensorPeripherals.first(where: { $0.identifier == id }) {
            central.cancelPeripheralConnection(p)
            sensorPeripherals.removeAll { $0 == p }
        }
    }

    private func saveRememberedSensors() {
        UserDefaults.standard.set(try? JSONEncoder().encode(rememberedSensors), forKey: "rememberedSensors")
    }

    /// Whether this remembered sensor is connected right now.
    func isConnected(_ sensor: RememberedSensor) -> Bool { connectedSensors.contains(sensor.name) }

    // MARK: Public API

    func startScan() {
        guard central.state == .poweredOn else { return }
        discovered = []
        isSensorScan = false
        state = .scanning
        // No service filter: a Tacx trainer may be recognisable only by its name. `didDiscover` keeps the machines.
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    /// Scans for heart-rate, power and cadence sensors without touching the bike's connection state.
    func startSensorScan() {
        guard central.state == .poweredOn else { return }
        discovered = []
        isSensorScan = true
        central.scanForPeripherals(withServices: [Self.uuid(BLE.heartRateService),
                                                  Self.uuid(BLE.cyclingPowerService),
                                                  Self.uuid(BLE.cscService)],
                                   options: nil)
    }

    func stopScan() {
        central.stopScan()
        isSensorScan = false
        if state == .scanning { state = .idle }
    }

    func connect(_ id: UUID) {
        guard let p = peripherals[id] else { return }
        if let old = bike, old != p { central.cancelPeripheralConnection(old) }
        central.stopScan()
        state = .connecting(p.name ?? "Bike")
        bike = p
        p.delegate = self
        central.connect(p)
    }

    /// Connects an external HR strap / power meter / cadence sensor chosen by the user.
    func connectSensor(_ id: UUID) {
        guard let p = peripherals[id] else { return }
        let known = rememberedSensors.first { $0.id == id }
        remember(sensor: RememberedSensor(id: id, name: p.name ?? "Sensor", sports: known?.sports ?? [.cycling, .running]))
        guard !sensorPeripherals.contains(where: { $0 == p }) else { return }
        p.delegate = self
        sensorPeripherals.append(p)
        central.connect(p)
    }

    func disconnect() {
        idleToken += 1
        for p in [bike].compactMap({ $0 }) + sensorPeripherals { central.cancelPeripheralConnection(p) }
        bike = nil; controlPoint = nil; sensorPeripherals = []; connectedSensors = []
        externalHR = nil; externalPower = nil; externalCadence = nil
        latest = BikeSample()
        controlGranted = false
        ergUnreliable = false
        resistanceControlUnavailable = false
        resistanceCommandsTrusted = false
        features = nil
        powerRange = nil
        usesFEC = false
        machineSport = nil
        startStopUnsupported = false
        speedRangeKmh = nil
        inclineRangePercent = nil
        inclineStepPercent = 0.1
        deviceInfo = []
        state = .idle
    }

    func send(_ command: FTMS.ControlPoint) {
        let data = usesFEC ? FEC.message(for: command) : command.encoded
        if let data { write(data, "\(command)") }          // FE-C has no start or request control
    }

    private func write(_ data: Data, _ label: String) {
        guard let bike, let controlPoint else { return }
        note("WRITE \(Self.hex(data))  \(label)")
        bike.writeValue(data, for: controlPoint, type: controlPoint.properties.contains(.write) ? .withResponse : .withoutResponse)
    }

    /// How resistance values are written to this bike. The default is the 16-bit little-endian form in level units, as measured on the R-Q002; the
    /// calibration (Devices > Diagnostics) tries all forms against the real bike and stores the one
    /// whose reported level follows the command.
    private(set) var resistanceEncoding: ResistanceEncoding = {
        UserDefaults.standard.string(forKey: "resistanceEncoding").flatMap(ResistanceEncoding.init) ?? .le16Level
    }()
    private(set) var calibrationStatus: String?
    private(set) var isCalibrating = false

    /// Sets the bike's resistance on the scale it reports itself (`resistanceLevels`, R-Q002: 1...80).
    func setResistanceLevel(_ level: Int) {
        let levels = Self.resistanceLevels
        let l = level.clamped(to: levels)
        if usesFEC { write(FEC.basicResistance(l), "resistance \(l)"); return }
        send(.rawPayload(resistanceEncoding.payload(level: l)))
    }

    /// Tries every write format at levels 20 and 35 and keeps the first one for which the level the bike
    /// reports follows the command (within 2). Takes about a minute; safe for the bike (only standard
    /// control-point op code 0x04 with different value layouts). Needs a connected bike.
    func calibrateResistance() {
        guard !isCalibrating, case .connected = state, controlGranted else {
            calibrationStatus = "Connect to the bike first."
            return
        }
        guard !usesFEC else {
            calibrationStatus = "Not needed: this trainer has a fixed resistance format."
            return
        }
        isCalibrating = true
        Task { [weak self] in
            guard let self else { return }
            var winner: ResistanceEncoding?
            note("CALIBRATION start")
            outer: for encoding in ResistanceEncoding.allCases {
                var ok = true
                var readings: [Int] = []
                for target in [20, 35] {
                    calibrationStatus = "Trying \(encoding.label), level \(target)..."
                    send(.rawPayload(encoding.payload(level: target)))
                    try? await Task.sleep(for: .seconds(3))
                    let got = latest.resistanceLevel ?? -1
                    readings.append(got)
                    if abs(got - target) > 2 { ok = false }
                }
                note("CALIBRATION \(encoding.rawValue): reported \(readings) -> \(ok ? "FOLLOWS" : "no")")
                if ok { winner = encoding; break outer }
            }
            if let winner {
                resistanceEncoding = winner
                UserDefaults.standard.set(winner.rawValue, forKey: "resistanceEncoding")
                send(.rawPayload(winner.payload(level: 20)))
                calibrationStatus = "Done: using \(winner.label)."
            } else {
                send(.rawPayload(resistanceEncoding.payload(level: 20)))
                calibrationStatus = "No format made the bike follow. Share the diagnostics log."
            }
            isCalibrating = false
        }
    }

    /// Bikes known not to follow ERG target power although they accept the command.
    private func applyQuirks(model: String?, name: String?) {
        let id = ((model ?? "") + " " + (name ?? "")).uppercased()
        if id.contains("NORDICFTMS") {
            note("NordicFTMS: speed, incline and distance work; start/stop answer NOT SUPPORTED (bench-tested on an X16)")
        }
        if id.contains("R-Q002") || id.contains("RQ002") {
            markERGUnreliable()
            resistanceCommandsTrusted = true
            note("Quirk: \(model ?? name ?? "bike") ignores target power, using resistance control")
        }
    }


    /// Treadmill belt speed in km/h, clamped to the range the treadmill reports (when known).
    func setTargetSpeed(_ kmh: Double) {
        let r = effectiveSpeedRange
        send(.setTargetSpeed(kmh.clamped(to: r)))
    }

    /// Treadmill incline in percent, clamped to the range the treadmill reports (when known).
    func setTargetIncline(_ percent: Double) {
        let stepped = (percent / inclineStepPercent).rounded() * inclineStepPercent
        let r = effectiveInclineRange
        send(.setTargetInclination(stepped.clamped(to: r)))
    }

    /// Slope simulation: the machine makes the road's grade (percent) felt, with its own model of rider and bike.
    func setSimulationGrade(_ percent: Double) {
        send(.setSimulation(gradePercent: percent.clamped(to: BikeControlSettings.gradeRange)))
    }

    /// Tells a Tacx trainer the rider's weight, which its slope simulation needs. FTMS machines are told nothing.
    func configureRider(weightKg: Double) {
        guard usesFEC else { return }
        write(FEC.userConfiguration(weightKg: weightKg), "rider weight \(Int(weightKg)) kg")
    }

    /// ERG target. Clamped to the bike's reported range when known.
    func setTargetPower(_ watts: Int) {
        let w = powerRange.map { watts.clamped(to: $0) } ?? watts
        send(.setTargetPower(w))
    }

    /// Tells the ride that commands are accepted now. A moment is left for the feature and range reads that were requested
    /// together with the control request, so the ride sees the machine's real limits.
    private func announceReady() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, self.controlGranted else { return }
            self.onReady?()
        }
    }

    // MARK: Sensor priority: external power meter / HR strap / cadence sensor win over the bike.

    private func publish(bike s: BikeSample? = nil) {
        var m = s ?? latest
        if let p = externalPower { m.powerWatts = p }
        if let h = externalHR { m.heartRate = h }
        if let c = externalCadence { m.cadenceRpm = c }
        latest = m
    }
}

// MARK: - CBCentralManagerDelegate
// The central manager is created with `queue: .main`, so every callback already runs on the main actor;
// `@preconcurrency` tells the compiler so (and keeps this warning-free until the Swift 6 language mode).

extension MachineConnection: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            // Permission just granted / Bluetooth switched on: clear the earlier error.
            if case .failed = state, bike == nil { state = .idle }
            if workoutActive { connectForWorkout() }
        } else {
            state = .failed("Bluetooth is off or not authorised")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let knownName = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
        if !isSensorScan {                                  // the machine scan sees every device nearby
            let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(\.uuidString)
            guard FEC.isMachine(name: knownName, advertisedServices: services) else { return }
        }
        peripherals[peripheral.identifier] = peripheral
        let name = knownName ?? "Unknown"
        let item = Discovered(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
        if let i = discovered.firstIndex(where: { $0.id == item.id }) { discovered[i] = item } else { discovered.append(item) }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        if peripheral != bike {
            let name = peripheral.name ?? "Sensor"
            if !connectedSensors.contains(name) { connectedSensors.append(name) }
        }
        scheduleIdleRelease()
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if peripheral == bike {
            state = .failed(error?.localizedDescription ?? "Could not connect")
            // During a workout the machine is retried quietly.
            if workoutActive {
                bike = nil
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(3))
                    if self.workoutActive { self.connectForWorkout() }
                }
            }
        } else if workoutActive {
            central.connect(peripheral)                 // a sensor that did not answer: keep waiting for it
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if peripheral == bike {
            controlGranted = false
            controlPoint = nil
            latest = BikeSample()          // never keep showing/recording the last values of a dead link
            if workoutActive {
                // A ride in progress keeps recording zeros while the connection is restored by itself.
                state = .failed("Machine disconnected, reconnecting…")
                central.connect(peripheral)
            } else {
                disconnect()               // nobody needs the machine now: leave it free for other devices
            }
        } else if sensorPeripherals.contains(peripheral) {
            if let i = connectedSensors.firstIndex(of: peripheral.name ?? "Sensor") { connectedSensors.remove(at: i) }
            if workoutActive { central.connect(peripheral) }
            else { sensorPeripherals.removeAll { $0 == peripheral } }
        }
    }
}

// MARK: - CBPeripheralDelegate

extension MachineConnection: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if peripheral == bike {
            usesFEC = peripheral.services?.contains { $0.uuid == Self.uuid(FEC.service) } ?? false
            if usesFEC {
                fecDecoder = FEC.Decoder()
                features = FEC.features
                machineSport = .cycling
                note("Tacx trainer: using FE-C over Bluetooth")
            }
        }
        peripheral.services?.forEach { peripheral.discoverCharacteristics(nil, for: $0) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        // A trainer that offers both protocols is controlled with one only.
        if peripheral == bike, usesFEC, service.uuid == Self.uuid(BLE.ftmsService) { return }
        for c in service.characteristics ?? [] {
            switch c.uuid {
            case Self.uuid(BLE.indoorBikeData), Self.uuid(BLE.machineStatus), Self.uuid(BLE.treadmillData):
                if peripheral == bike {
                    if c.uuid == Self.uuid(BLE.indoorBikeData) { machineSport = .cycling }
                    if c.uuid == Self.uuid(BLE.treadmillData) { machineSport = .running }
                }
                peripheral.setNotifyValue(true, for: c)
            case Self.uuid(BLE.heartRateMeasurement),
                 Self.uuid(BLE.cyclingPowerMeasurement),
                 Self.uuid(BLE.cscMeasurement):
                // The bike also exposes power/cadence services; they duplicate FTMS, so skip them there.
                if peripheral != bike { peripheral.setNotifyValue(true, for: c) }
            case Self.uuid(FEC.notifyCharacteristic):
                if peripheral == bike { peripheral.setNotifyValue(true, for: c) }
            case Self.uuid(FEC.writeCharacteristic):
                guard peripheral == bike else { break }
                controlPoint = c
                controlGranted = true                       // FE-C has no control request
                announceReady()
            case Self.uuid(BLE.controlPoint):
                controlPoint = c
                peripheral.setNotifyValue(true, for: c)     // responses arrive as indications
                // Control must be requested before any other command.
                peripheral.writeValue(FTMS.ControlPoint.requestControl.encoded, for: c, type: .withResponse)
            case Self.uuid(BLE.machineFeature), Self.uuid(BLE.resistanceRange), Self.uuid(BLE.powerRange),
                 Self.uuid(BLE.speedRange), Self.uuid(BLE.inclinationRange):
                peripheral.readValue(for: c)
            default:
                if peripheral == bike, BLE.deviceInfoLabel(for: c.uuid.uuidString) != nil {
                    peripheral.readValue(for: c)
                }
            }
        }
        if peripheral == bike { state = .connected(peripheral.name ?? "Bike") }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        if let error { note("WRITE ERROR on \(c.uuid.uuidString): \(error.localizedDescription)") }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard let data = c.value else { return }
        switch c.uuid {
        case Self.uuid(BLE.indoorBikeData):
            if let s = FTMS.parseIndoorBikeData(data) { publish(bike: s) }

        case Self.uuid(FEC.notifyCharacteristic):
            guard peripheral == bike else { return }
            let before = fecDecoder.targetPowerStatus
            if let s = fecDecoder.update(data) { publish(bike: s) }
            if fecDecoder.targetPowerStatus != before { note("STATUS target power: \(fecDecoder.targetPowerStatus)") }

        case Self.uuid(BLE.treadmillData):
            if let s = FTMS.parseTreadmillData(data) { publish(bike: s) }

        case Self.uuid(BLE.controlPoint):
            if let r = FTMS.parseControlResponse(data) {
                note("RESPONSE \(Self.hex(data))  op 0x\(String(r.requestOpCode, radix: 16)) \(r.result)")
                if r.requestOpCode == 0x00 {
                    controlGranted = (r.result == .success)
                    if controlGranted { announceReady() }
                }
                if (r.requestOpCode == 0x07 || r.requestOpCode == 0x08), r.result == .notSupported {
                    if !startStopUnsupported { note("Start/stop are not supported by this machine: use its own buttons for the belt") }
                    startStopUnsupported = true
                }
            } else {
                note("RESPONSE \(Self.hex(data))  (unparsed)")
            }

        case Self.uuid(BLE.machineStatus):
            note("STATUS \(Self.hex(data))")

        case Self.uuid(BLE.machineFeature):
            features = FTMS.parseFeatures(data)

        // The R-Q002 also exposes 0x1818 / 0x1816 itself. Those duplicate the FTMS data, so only
        // peripherals that are NOT the bike count as "external" sensors.
        case Self.uuid(BLE.heartRateMeasurement):
            if peripheral != bike { externalHR = Sensors.parseHeartRate(data); publish() }

        case Self.uuid(BLE.cyclingPowerMeasurement):
            if peripheral != bike { externalPower = Sensors.parseCyclingPower(data); publish() }

        case Self.uuid(BLE.cscMeasurement):
            if peripheral != bike, let rpm = cadenceCalc.update(data) { externalCadence = rpm; publish() }

        case Self.uuid(BLE.resistanceRange):      // min, max, step (0.1 units)
            if let range = FTMS.parseRange(data) { resistanceRawRange = range.min...range.max }

        case Self.uuid(BLE.powerRange):           // min, max, step (watts)
            if let range = FTMS.parseRange(data) { powerRange = range.min...range.max }

        case Self.uuid(BLE.speedRange):           // min, max, step (0.01 km/h)
            if let range = FTMS.parseRange(data) {
                var lower = Double(range.min) / 100
                let upper = Double(range.max) / 100
                // NordicFTMS reports a minimum of 1.49 km/h, but the X16's slowest belt speed (short of pressing stop on the
                // treadmill) is 1.4 km/h (confirmed by the owner, 29 Nov 2026), so that is the lower bound used.
                if (bike?.name ?? "").uppercased().contains("NORDICFTMS"), lower > Self.nordicMinimumSpeedKmh {
                    note("NordicFTMS: reported minimum speed \(lower) km/h replaced by \(Self.nordicMinimumSpeedKmh)")
                    lower = Self.nordicMinimumSpeedKmh
                }
                speedRangeKmh = lower...upper
                var limits = TreadmillLimits.current
                limits.lastReportedSpeed = lower...upper
                TreadmillLimits.save(limits)
                note("Treadmill speed range \(lower)...\(upper) km/h")
            }

        case Self.uuid(BLE.inclinationRange):     // min, max, step (0.1 %)
            if let range = FTMS.parseRange(data) {
                inclineRangePercent = Double(range.min) / 10...Double(range.max) / 10
                var limits = TreadmillLimits.current
                limits.lastReportedIncline = Double(range.min) / 10...Double(range.max) / 10
                TreadmillLimits.save(limits)
                if range.step > 0 { inclineStepPercent = Double(range.step) / 10 }
                note("Treadmill incline range \(Double(range.min) / 10)...\(Double(range.max) / 10) %")
            }

        default:
            if peripheral == bike, let label = BLE.deviceInfoLabel(for: c.uuid.uuidString),
               let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters.union(.whitespaces)),
               !text.isEmpty {
                if label == "Model" { applyQuirks(model: text, name: peripheral.name) }
                deviceInfo.removeAll { $0.label == label }
                deviceInfo.append((label, text))
                let order = BLE.deviceInfoNames.map(\.label)
                deviceInfo.sort { (order.firstIndex(of: $0.label) ?? 0) < (order.firstIndex(of: $1.label) ?? 0) }
            }
        }
    }
}
