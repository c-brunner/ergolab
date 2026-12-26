// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import CoreBluetooth

// MARK: - Value types

struct LogEntry: Identifiable {
    enum Kind: String, CaseIterable {
        case info, read, notify, write, response, note, error
    }

    let id = UUID()
    let time: Date
    let kind: Kind
    let source: String
    let hex: String
    let text: String
}

struct AdvInfo {
    var localName: String?
    var serviceUUIDs: [String] = []
    var overflowServiceUUIDs: [String] = []
    var manufacturerData: String?
    var txPower: Int?
    var connectable: Bool?
}

struct FoundDevice: Identifiable {
    let id: UUID
    var name: String
    var hasName: Bool
    var rssi: Int
    var adv: AdvInfo

    var advertisesFTMS: Bool { adv.serviceUUIDs.contains("1826") }

    var looksLikeTreadmill: Bool {
        let n = name.lowercased()
        return ["nordic", "treadmill", "tread", "x16", "ifit", "ftms"].contains { n.contains($0) }
    }

    var looksLikeTheBike: Bool {
        let n = name.lowercased()
        return n.contains("renpho") || n.contains("q002") || n.contains("r-q")
    }
}

struct CharItem: Identifiable {
    var id: String { key }
    let key: String          // "1826/2AD2"
    let uuid: String
    let props: String
}

struct ServiceItem: Identifiable {
    var id: String { uuid }
    let uuid: String
    var chars: [CharItem]
}

enum MachineKind: String {
    case unknown = "unknown"
    case bike = "bike"
    case treadmill = "treadmill"
}

private final class OneShot {
    var done = false
}

// MARK: - Model

@MainActor
final class TracerModel: NSObject, ObservableObject {

    // MARK: UI state
    @Published var bluetoothState = "Starting…"
    @Published var scanning = false
    @Published var devices: [FoundDevice] = []
    @Published var connecting = false
    @Published var connectedName: String?
    @Published var services: [ServiceItem] = []
    @Published var staticValues: [String: Data] = [:]
    @Published var log: [LogEntry] = []
    @Published var latest: BikeDataDecoded?
    @Published var packetRate = 0.0
    @Published var controlGranted = false
    @Published var testRunning = false
    @Published var testStatus = ""
    @Published var testResults: [String] = []
    /// Detected from the data characteristic the machine offers: 2AD2 = bike, 2ACD = treadmill.
    @Published var machineKind: MachineKind = .unknown
    @Published var speedRangeKmh: ClosedRange<Double>?
    @Published var inclineRangePercent: ClosedRange<Double>?
    /// Target-setting bits of the Fitness Machine Feature characteristic (bit 0 speed, bit 1 inclination).
    @Published var targetSettings: Int?

    var isConnected: Bool { connectedName != nil }

    // MARK: Capture statistics (read by Report.swift)
    private(set) var connectedAdv: AdvInfo?
    private(set) var connectedID: UUID?
    private(set) var counts: [String: Int] = [:]
    private(set) var distinctPackets: [String: [Data]] = [:]
    private(set) var flagsSeen: [UInt16: Int] = [:]
    private(set) var fieldRanges: [String: ClosedRange<Double>] = [:]
    private(set) var firstPacketTime: [String: Date] = [:]
    private(set) var lastPacketTime: [String: Date] = [:]
    private(set) var transcript: [String] = []
    private(set) var captureStart = Date()

    // MARK: Private
    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var peripheral: CBPeripheral?
    private var characteristics: [String: CBCharacteristic] = [:]
    private var pendingServices = 0
    private var waiters: [UInt8: (Data?) -> Void] = [:]
    private var lastControlOp: UInt8?
    private var recent: [(time: Date, values: [String: Double])] = []
    private var rateWindow: [Date] = []
    private var machineEvents: [String] = []
    private var cancelRequested = false

    /// Opcodes we refuse to send even from the raw box: spin down would start a calibration procedure.
    private let blockedOpcodes: Set<UInt8> = [0x13]

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - Logging

    func addLog(_ kind: LogEntry.Kind, _ source: String, _ text: String, hex: String = "") {
        log.append(LogEntry(time: Date(), kind: kind, source: source, hex: hex, text: text))
        if log.count > 6000 { log.removeFirst(1000) }
    }

    func addNote(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        addLog(.note, "note", t)
        transcript.append("\(Self.timeFormatter.string(from: Date())) NOTE: \(t)")
    }

    func clearLog() { log.removeAll() }

    func exportCSV() -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var out = "time,kind,source,hex,text\n"
        for e in log {
            out += [Self.timeFormatter.string(from: e.time), e.kind.rawValue, q(e.source), q(e.hex), q(e.text)]
                .joined(separator: ",") + "\n"
        }
        return out
    }

    // MARK: - Scanning & connecting

    func startScan() {
        guard central.state == .poweredOn else {
            addLog(.error, "scan", "Bluetooth is not powered on / not authorised.")
            return
        }
        devices = []
        scanning = true
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        addLog(.info, "scan", "Scanning for all devices…")
    }

    func stopScan() {
        guard scanning else { return }
        central.stopScan()
        scanning = false
        addLog(.info, "scan", "Scan stopped.")
    }

    func connect(_ id: UUID) {
        guard let p = peripherals[id] else { return }
        stopScan()
        resetCapture()
        peripheral = p
        connectedID = id
        connectedAdv = devices.first { $0.id == id }?.adv
        p.delegate = self
        connecting = true
        addLog(.info, "connect", "Connecting to \(p.name ?? id.uuidString)…")
        central.connect(p)
    }

    func disconnect() {
        cancelRequested = true
        guard let p = peripheral else { return }
        if machineKind == .treadmill && controlGranted {
            // Do not leave a moving belt behind: stop first, then drop the connection.
            Task {
                await sendControl([0x08, 0x01], label: "Stop before disconnect", timeout: 2)
                central.cancelPeripheralConnection(p)
            }
        } else {
            central.cancelPeripheralConnection(p)
        }
    }

    private func resetCapture() {
        services = []
        staticValues = [:]
        characteristics = [:]
        counts = [:]
        distinctPackets = [:]
        flagsSeen = [:]
        fieldRanges = [:]
        firstPacketTime = [:]
        lastPacketTime = [:]
        transcript = []
        recent = []
        rateWindow = []
        latest = nil
        packetRate = 0
        controlGranted = false
        testResults = []
        testStatus = ""
        machineKind = .unknown
        speedRangeKmh = nil
        inclineRangePercent = nil
        targetSettings = nil
        captureStart = Date()
    }

    // MARK: - Control point

    private var controlPoint: CBCharacteristic? { characteristics["1826/2AD9"] }

    /// Writes to the FTMS control point and waits for the matching indication (or a timeout).
    @discardableResult
    func sendControl(_ bytes: [UInt8], label: String, timeout: Double = 3) async -> [UInt8]? {
        guard let p = peripheral, let cp = controlPoint, let op = bytes.first else {
            addLog(.error, "Control Point", "Not connected or control point not found.")
            return nil
        }
        lastControlOp = op
        let stamp = Self.timeFormatter.string(from: Date())
        transcript.append("\(stamp) WRITE \(label): \(Hex.string(bytes))")
        addLog(.write, "Control Point", label, hex: Hex.string(bytes))

        let response: Data? = await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            let shot = OneShot()
            let finish: (Data?) -> Void = { [weak self] value in
                guard !shot.done else { return }
                shot.done = true
                self?.waiters[op] = nil
                cont.resume(returning: value)
            }
            waiters[op] = finish
            p.writeValue(Data(bytes), for: cp, type: .withResponse)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                finish(nil)
            }
        }

        if response == nil {
            transcript.append("\(stamp) (no response within \(g(timeout)) s)")
            addLog(.error, "Control Point", "No response to \(label) within \(g(timeout)) s.")
        }
        return response.map { [UInt8]($0) }
    }

    func requestControl() { Task { await sendControl([0x00], label: "Request control") } }
    func startMachine() { Task { await sendControl([0x07], label: "Start / resume") } }
    func pauseMachine() { Task { await sendControl([0x08, 0x02], label: "Pause") } }
    func stopMachine() { Task { await sendControl([0x08, 0x01], label: "Stop") } }
    func resetMachine() { Task { await sendControl([0x01], label: "Reset") } }

    func setTargetPower(_ watts: Int) {
        let v = UInt16(clamping: max(watts, 0))
        Task { await sendControl([0x05, UInt8(v & 0xFF), UInt8(v >> 8)], label: "Set target power \(v) W") }
    }

    func setTargetResistanceRaw(_ raw: Int) {
        let v = UInt8(clamping: max(raw, 0))
        Task { await sendControl([0x04, v], label: "Set target resistance raw \(v) (= \(g(Double(v) * 0.1)) in 0.1 units)") }
    }

    /// Treadmill: set target speed (op 0x02, u16, 0.01 km/h). The belt moves: only send values you are ready for.
    func setTargetSpeed(_ kmh: Double) {
        if let r = speedRangeKmh, !r.contains(kmh) {
            addLog(.info, "speed", "Note: \(g(kmh)) km/h is outside the reported range \(g(r.lowerBound))…\(g(r.upperBound)) km/h. Sending anyway so the treadmill's answer is logged.")
        }
        let raw = UInt16(clamping: max(Int((kmh * 100).rounded()), 0))
        Task { await sendControl([0x02, UInt8(raw & 0xFF), UInt8(raw >> 8)], label: "Set target speed \(g(kmh)) km/h (raw \(raw))") }
    }

    /// Treadmill: set target inclination (op 0x03, s16, 0.1 %).
    func setTargetInclination(_ percent: Double) {
        if let r = inclineRangePercent, !r.contains(percent) {
            addLog(.info, "incline", "Note: \(g(percent)) % is outside the reported range \(g(r.lowerBound))…\(g(r.upperBound)) %. Sending anyway so the treadmill's answer is logged.")
        }
        let raw = Int16(clamping: Int((percent * 10).rounded()))
        Task { await sendControl([0x03, UInt8(truncatingIfNeeded: raw), UInt8(truncatingIfNeeded: raw >> 8)],
                                 label: "Set target incline \(g(percent)) % (raw \(raw))") }
    }

    /// Treadmill emergency stop: stop command first, no waiting for anything else.
    func emergencyStop() {
        cancelRequested = true
        Task { await sendControl([0x08, 0x01], label: "EMERGENCY STOP", timeout: 2) }
    }

    func sendRaw(hex: String) {
        guard let data = Hex.parse(hex), let op = data.first else {
            addLog(.error, "raw", "Could not parse hex: \(hex)")
            return
        }
        guard !blockedOpcodes.contains(op) else {
            addLog(.error, "raw", String(format: "Opcode 0x%02X is blocked (spin down would start a calibration).", op))
            return
        }
        Task { await sendControl([UInt8](data), label: "Raw write") }
    }

    // MARK: - Tests

    func cancelTest() { cancelRequested = true }

    func runERGTest() {
        guard !testRunning else { return }
        guard isConnected, controlPoint != nil else { testStatus = "Connect to the bike first."; return }
        cancelRequested = false
        testRunning = true
        testResults = []
        Task {
            await ergTest()
            testRunning = false
        }
    }

    func runSimulationTest() {
        guard !testRunning else { return }
        guard isConnected, controlPoint != nil else { testStatus = "Connect to the bike first."; return }
        cancelRequested = false
        testRunning = true
        testResults = []
        Task {
            await simulationTest()
            testRunning = false
        }
    }

    func runTreadmillSpeedTest() {
        guard !testRunning else { return }
        guard isConnected, controlPoint != nil else { testStatus = "Connect to the treadmill first."; return }
        cancelRequested = false
        testRunning = true
        testResults = []
        Task {
            await treadmillSpeedTest()
            testRunning = false
        }
    }

    func runTreadmillInclineTest() {
        guard !testRunning else { return }
        guard isConnected, controlPoint != nil else { testStatus = "Connect to the treadmill first."; return }
        cancelRequested = false
        testRunning = true
        testResults = []
        Task {
            await treadmillInclineTest()
            testRunning = false
        }
    }

    func runResistanceSweep() {
        guard !testRunning else { return }
        guard isConnected, controlPoint != nil else { testStatus = "Connect to the bike first."; return }
        cancelRequested = false
        testRunning = true
        testResults = []
        Task {
            await resistanceSweep()
            testRunning = false
        }
    }

    private func status(_ text: String) {
        testStatus = text
        addLog(.info, "test", text)
    }

    private func wait(_ seconds: Double) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end && !cancelRequested {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    private func resultText(_ response: [UInt8]?) -> String {
        guard let response else { return "NO RESPONSE (timeout)" }
        return Hex.string(response) + " → " + Decode.controlResponse(Data(response))
    }

    private func isSuccess(_ response: [UInt8]?) -> Bool {
        guard let r = response, r.count >= 3 else { return false }
        return r[0] == 0x80 && r[2] == 0x01
    }

    private func averages(since: Date) -> (n: Int, power: Double?, cadence: Double?, resistance: Double?, speed: Double?) {
        let slice = recent.filter { $0.time >= since }
        func avg(_ key: String) -> Double? {
            let v = slice.compactMap { $0.values[key] }
            return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        }
        return (slice.count, avg("power"), avg("cadence"), avg("resistance"), avg("speed"))
    }

    /// Waits `seconds` and records a (power, cadence, resistance) snapshot every `every` seconds (2 s averages),
    /// so the report shows how the bike reacts over time and not just the final value.
    private func trajectory(seconds: Double, every: Double = 5) async -> String {
        await trajectory(seconds: seconds, every: every,
                         fields: [("P", "power"), ("C", "cadence"), ("R", "resistance")])
    }

    /// Same for any set of (label, key) values from the data stream.
    private func trajectory(seconds: Double, every: Double, fields: [(String, String)]) async -> String {
        var parts: [String] = []
        var t = 0.0
        while t < seconds && !cancelRequested {
            await wait(every)
            t += every
            let since = Date().addingTimeInterval(-2)
            let values = fields.map { "\($0.0)=\(fmt(average($0.1, since: since)))" }
            parts.append("t+\(Int(t))s " + values.joined(separator: " "))
        }
        return parts.joined(separator: " | ")
    }

    private func average(_ key: String, since: Date) -> Double? {
        let v = recent.filter { $0.time >= since }.compactMap { $0.values[key] }
        return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }

    private func fmt(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "n/a" }

    private func finishTest(_ name: String, _ lines: [String]) {
        testResults = lines
        transcript.append("--- \(name) ---")
        transcript.append(contentsOf: lines)
        status(cancelRequested ? "\(name) cancelled." : "\(name) finished. See the Report tab.")
    }

    private func ergTest() async {
        var lines: [String] = []

        status("1/6 Requesting control…")
        let r1 = await sendControl([0x00], label: "[ERG test] Request control")
        lines.append("Request control (00): " + resultText(r1))

        status("2/6 Start / resume…")
        let r2 = await sendControl([0x07], label: "[ERG test] Start / resume")
        lines.append("Start (07): " + resultText(r2))

        var steps: [(target: Int, accepted: Bool, power: Double?, cadence: Double?)] = []
        // 30 s per step (the first test used 10 s, which may be too short for the bike to react).
        // Keep pedalling steadily at 70 rpm the whole time.
        for (i, watts) in [80, 120, 160, 80].enumerated() where !cancelRequested {
            status("\(3 + i)/6 Target \(watts) W (30 s): keep pedalling steadily at about 70 rpm…")
            let r = await sendControl([0x05, UInt8(watts & 0xFF), UInt8(watts >> 8)],
                                      label: "[ERG test] Set target power \(watts) W")
            let path = await trajectory(seconds: 30)
            let a = averages(since: Date().addingTimeInterval(-10))
            lines.append("Target \(watts) W (05 \(String(format: "%02X %02X", watts & 0xFF, watts >> 8))): "
                         + resultText(r) + "\n    " + path
                         + "\n    last 10 s: power \(fmt(a.power)) W, cadence \(fmt(a.cadence)) rpm, resistance \(fmt(a.resistance)), n=\(a.n)")
            steps.append((watts, isSuccess(r), a.power, a.cadence))
        }

        status("Stopping…")
        let rs = await sendControl([0x08, 0x01], label: "[ERG test] Stop")
        lines.append("Stop (08 01): " + resultText(rs))

        let verdict: String
        if steps.isEmpty {
            verdict = "No steps ran."
        } else if steps.allSatisfy({ !$0.accepted }) {
            verdict = "Target power was NOT accepted by the bike (no success response)."
        } else {
            let usable = steps.filter { ($0.cadence ?? 0) >= 20 }
            if usable.isEmpty {
                verdict = "Commands accepted, but no pedalling was detected, so power tracking could not be judged. Repeat while pedalling at 60–80 rpm."
            } else {
                let tracked = usable.filter { abs(($0.power ?? 0) - Double($0.target)) <= max(8, 0.1 * Double($0.target)) }
                verdict = tracked.count == usable.count
                    ? "ERG WORKS: measured power followed the targets."
                    : "Commands accepted, but measured power did NOT follow every target (\(tracked.count) of \(usable.count) steps within 10 % over the last 10 s). Compare the t+5s … t+30s paths above: a slow drift towards the target means lag, a flat line means ERG is ignored."
            }
        }
        lines.append("VERDICT: " + verdict)
        finishTest("ERG test", lines)
    }

    /// Indoor Bike Simulation (op 0x11): the bike computes resistance from a road grade. Some bikes apply
    /// resistance only in this mode. Parameters: wind speed s16 (0.001 m/s), grade s16 (0.01 %),
    /// rolling resistance u8 (0.0001), wind resistance coefficient u8 (0.01 kg/m).
    private func simulationTest() async {
        var lines: [String] = []

        status("Requesting control and starting…")
        let r1 = await sendControl([0x00], label: "[Simulation] Request control")
        lines.append("Request control (00): " + resultText(r1))
        let r2 = await sendControl([0x07], label: "[Simulation] Start / resume")
        lines.append("Start (07): " + resultText(r2))

        for grade in [0.0, 3, 6, 10, 15, 0] where !cancelRequested {
            status("Simulated grade \(g(grade)) %. Keep pedalling at about 60 rpm and note how hard it feels…")
            machineEvents = []
            let g16 = Int16(clamping: Int((grade * 100).rounded()))
            let bytes: [UInt8] = [0x11, 0x00, 0x00, UInt8(truncatingIfNeeded: g16), UInt8(truncatingIfNeeded: g16 >> 8), 40, 51]
            let r = await sendControl(bytes, label: "[Simulation] Grade \(g(grade)) %")
            let path = await trajectory(seconds: 10, every: 2)
            lines.append("grade \(g(grade)) % (\(Hex.string(Data(bytes)))): " + resultText(r) + "\n    " + path
                         + "\n    status events: " + (machineEvents.isEmpty ? "none" : machineEvents.joined(separator: " ; ")))
        }

        status("Stopping…")
        let rs = await sendControl([0x08, 0x01], label: "[Simulation] Stop")
        lines.append("Stop (08 01): " + resultText(rs))
        finishTest("Simulation test", lines)
    }

    /// Treadmill speed test: the belt MOVES. The user walks on it. Low speeds only (3, 4, 5, 3 km/h), always ends with stop.
    private func treadmillSpeedTest() async {
        var lines: [String] = []
        let fields: [(String, String)] = [("speed", "speed"), ("incline", "incline"), ("HR", "heartRate")]

        status("1/5 Requesting control…")
        let r1 = await sendControl([0x00], label: "[Speed test] Request control")
        lines.append("Request control (00): " + resultText(r1))

        status("2/5 Start / resume. Stand on the side rails; many treadmills count down first…")
        machineEvents = []
        let r2 = await sendControl([0x07], label: "[Speed test] Start / resume")
        lines.append("Start (07): " + resultText(r2))
        // Many treadmills run a 3-2-1 countdown before the belt moves and refuse targets until then.
        let warmup = await trajectory(seconds: 8, every: 2, fields: fields)
        lines.append("after start (8 s): " + warmup + "\n    status events: "
                     + (machineEvents.isEmpty ? "none" : machineEvents.joined(separator: " ; ")))

        var steps: [(target: Double, accepted: Bool, speed: Double?)] = []
        for (i, kmh) in [3.0, 4.0, 5.0, 3.0].enumerated() where !cancelRequested {
            status("Step \(i + 1)/4: target \(g(kmh)) km/h (25 s). Walk on the belt…")
            machineEvents = []
            let raw = Int((kmh * 100).rounded())
            let r = await sendControl([0x02, UInt8(raw & 0xFF), UInt8(raw >> 8)],
                                      label: "[Speed test] Set target speed \(g(kmh)) km/h")
            let path = await trajectory(seconds: 25, every: 5, fields: fields)
            let measured = average("speed", since: Date().addingTimeInterval(-5))
            lines.append("Target \(g(kmh)) km/h (02 \(String(format: "%02X %02X", raw & 0xFF, raw >> 8))): "
                         + resultText(r) + "\n    " + path
                         + "\n    last 5 s: speed \(fmt(measured)) km/h"
                         + "\n    status events: " + (machineEvents.isEmpty ? "none" : machineEvents.joined(separator: " ; ")))
            steps.append((kmh, isSuccess(r), measured))
        }

        status("Slowing down and stopping…")
        _ = await sendControl([0x02, 0x2C, 0x01], label: "[Speed test] Set target speed 3 km/h (before stop)", timeout: 2)
        let rs = await sendControl([0x08, 0x01], label: "[Speed test] Stop")
        lines.append("Stop (08 01): " + resultText(rs))
        let after = await trajectory(seconds: 10, every: 5, fields: fields)
        lines.append("after stop (10 s): " + after)

        let verdict: String
        if steps.isEmpty {
            verdict = "No steps ran."
        } else if steps.allSatisfy({ !$0.accepted }) {
            verdict = "Target speed was NOT accepted (no success response). See the response codes above."
        } else {
            let tracked = steps.filter { abs(($0.speed ?? -99) - $0.target) <= 0.3 }
            verdict = tracked.count == steps.count
                ? "SPEED CONTROL WORKS: measured speed matched every target within 0.3 km/h."
                : "Commands accepted, but measured speed matched only \(tracked.count) of \(steps.count) targets (0.3 km/h). Compare the t+5s … t+25s paths: a slow climb means the treadmill accelerates gently (try longer steps), a flat line means the target is ignored."
        }
        lines.append("VERDICT: " + verdict)
        finishTest("Treadmill speed test", lines)
    }

    /// Treadmill incline test at a constant 3 km/h: 0, 2, 4, 6, 0 %.
    private func treadmillInclineTest() async {
        var lines: [String] = []
        let fields: [(String, String)] = [("speed", "speed"), ("incline", "incline")]

        status("1/4 Requesting control…")
        let r1 = await sendControl([0x00], label: "[Incline test] Request control")
        lines.append("Request control (00): " + resultText(r1))

        status("2/4 Start / resume. Stand on the side rails; many treadmills count down first…")
        machineEvents = []
        let r2 = await sendControl([0x07], label: "[Incline test] Start / resume")
        lines.append("Start (07): " + resultText(r2))
        let warmup = await trajectory(seconds: 8, every: 2, fields: fields)
        lines.append("after start (8 s): " + warmup)

        status("3/4 Target speed 3 km/h, then inclines…")
        let rv = await sendControl([0x02, 0x2C, 0x01], label: "[Incline test] Set target speed 3 km/h")
        lines.append("Target speed 3 km/h (02 2C 01): " + resultText(rv))
        _ = await trajectory(seconds: 10, every: 5, fields: fields)

        var steps: [(target: Double, accepted: Bool, incline: Double?)] = []
        for percent in [0.0, 2.0, 4.0, 6.0, 0.0] where !cancelRequested {
            status("Target incline \(g(percent)) % (25 s): the incline motor is slow…")
            machineEvents = []
            let raw = Int16(percent * 10)
            let r = await sendControl([0x03, UInt8(truncatingIfNeeded: raw), UInt8(truncatingIfNeeded: raw >> 8)],
                                      label: "[Incline test] Set target incline \(g(percent)) %")
            let path = await trajectory(seconds: 25, every: 5, fields: fields)
            let measured = average("incline", since: Date().addingTimeInterval(-5))
            lines.append("Target \(g(percent)) % (03 \(String(format: "%02X %02X", UInt8(truncatingIfNeeded: raw), UInt8(truncatingIfNeeded: raw >> 8)))): "
                         + resultText(r) + "\n    " + path
                         + "\n    last 5 s: incline \(fmt(measured)) %"
                         + "\n    status events: " + (machineEvents.isEmpty ? "none" : machineEvents.joined(separator: " ; ")))
            steps.append((percent, isSuccess(r), measured))
        }

        status("4/4 Back to level and stopping…")
        _ = await sendControl([0x03, 0x00, 0x00], label: "[Incline test] Set target incline 0 %", timeout: 2)
        let rs = await sendControl([0x08, 0x01], label: "[Incline test] Stop")
        lines.append("Stop (08 01): " + resultText(rs))

        let verdict: String
        if steps.isEmpty {
            verdict = "No steps ran."
        } else if steps.allSatisfy({ !$0.accepted }) {
            verdict = "Target incline was NOT accepted (no success response). See the response codes above."
        } else if steps.allSatisfy({ $0.incline == nil }) {
            verdict = "Commands accepted, but the treadmill reports no incline in its data, so tracking could not be judged."
        } else {
            let tracked = steps.filter { abs(($0.incline ?? -99) - $0.target) <= 0.5 }
            verdict = tracked.count == steps.count
                ? "INCLINE CONTROL WORKS: reported incline matched every target within 0.5 %."
                : "Commands accepted, but reported incline matched only \(tracked.count) of \(steps.count) targets (0.5 %). Compare the paths: slow motor means longer steps are needed, a flat line means ignored."
        }
        lines.append("VERDICT: " + verdict)
        finishTest("Treadmill incline test", lines)
    }

    private func resistanceSweep() async {
        var lines: [String] = []

        status("Requesting control and starting…")
        let r1 = await sendControl([0x00], label: "[Resistance sweep] Request control")
        lines.append("Request control (00): " + resultText(r1))
        let r2 = await sendControl([0x07], label: "[Resistance sweep] Start / resume")
        lines.append("Start (07): " + resultText(r2))

        // Keep pedalling the whole time (about 60 rpm): the first sweep suggests the bike ignores
        // resistance commands while the pedals are not turning. 10 s per step, one snapshot every 2 s.
        // Part 1: the standard one-byte parameter (0...255 = 0.0...25.5).
        for raw in [100, 150, 200, 250, 50] where !cancelRequested {
            status("1-byte resistance raw \(raw) (= \(g(Double(raw) / 10))). Keep pedalling at about 60 rpm and note how hard it feels…")
            machineEvents = []
            let r = await sendControl([0x04, UInt8(raw)], label: "[Resistance sweep] Set target resistance raw \(raw) (1 byte)")
            let path = await trajectory(seconds: 10, every: 2)
            lines.append("1-byte raw \(raw) (04 \(String(format: "%02X", raw))): " + resultText(r) + "\n    " + path
                         + "\n    status events: " + (machineEvents.isEmpty ? "none" : machineEvents.joined(separator: " ; ")))
        }
        // Part 2: a 2-byte little-endian parameter. Not in the FTMS spec, but the bike reports a range of
        // 0...800 raw, which one byte cannot reach. A rejection here is a harmless, useful answer.
        for raw in [300, 400, 600, 800, 100] where !cancelRequested {
            status("2-byte resistance raw \(raw) (= \(g(Double(raw) / 10))). Keep pedalling at about 60 rpm…")
            machineEvents = []
            let r = await sendControl([0x04, UInt8(raw & 0xFF), UInt8(raw >> 8)],
                                      label: "[Resistance sweep] Set target resistance raw \(raw) (2 bytes)")
            let path = await trajectory(seconds: 10, every: 2)
            lines.append("2-byte raw \(raw) (04 \(String(format: "%02X %02X", raw & 0xFF, raw >> 8))): " + resultText(r) + "\n    " + path
                         + "\n    status events: " + (machineEvents.isEmpty ? "none" : machineEvents.joined(separator: " ; ")))
        }

        status("Resetting resistance and stopping…")
        _ = await sendControl([0x04, 0x00], label: "[Resistance sweep] Set target resistance raw 0")
        let rs = await sendControl([0x08, 0x01], label: "[Resistance sweep] Stop")
        lines.append("Stop (08 01): " + resultText(rs))
        finishTest("Resistance sweep", lines)
    }

    // MARK: - Incoming data

    private func key(for c: CBCharacteristic) -> String {
        "\(c.service?.uuid.uuidString ?? "?")/\(c.uuid.uuidString)"
    }

    private func handle(key: String, data: Data, isNotification: Bool) {
        let now = Date()
        counts[key, default: 0] += 1
        if firstPacketTime[key] == nil { firstPacketTime[key] = now }
        lastPacketTime[key] = now

        var distinct = distinctPackets[key, default: []]
        if distinct.count < 12 && !distinct.contains(data) {
            distinct.append(data)
            distinctPackets[key] = distinct
        }

        let short = Decode.shortUUID(ofKey: key)
        let text = Decode.describe(key: key, data: data)
        var kind: LogEntry.Kind = isNotification ? .notify : .read

        switch (key, short) {
        case ("1826/2AD2", _), ("1826/2ACD", _):
            if machineKind == .unknown { machineKind = key.hasSuffix("2ACD") ? .treadmill : .bike }
            let decoded = key.hasSuffix("2ACD") ? Decode.treadmillData(data) : Decode.indoorBikeData(data)
            if let d = decoded {
                latest = d
                flagsSeen[d.flags, default: 0] += 1
                for (k, v) in d.values {
                    if let r = fieldRanges[k] {
                        fieldRanges[k] = min(r.lowerBound, v)...max(r.upperBound, v)
                    } else {
                        fieldRanges[k] = v...v
                    }
                }
                recent.append((now, d.values))
                if recent.count > 1200 { recent.removeFirst(recent.count - 1200) }
                rateWindow.append(now)
                rateWindow.removeAll { now.timeIntervalSince($0) > 5 }
                packetRate = Double(rateWindow.count) / 5
            }
        case ("1826/2AD9", _):
            kind = .response
            let b = [UInt8](data)
            transcript.append("\(Self.timeFormatter.string(from: now)) RESPONSE: \(Hex.string(b)) → \(text)")
            if b.count >= 3, b[0] == 0x80 {
                if b[1] == 0x00 && b[2] == 0x01 { controlGranted = true }
                waiters[b[1]]?(data)
            }
        case ("1826/2ADA", _):
            machineEvents.append(text)
            transcript.append("\(Self.timeFormatter.string(from: now)) MACHINE STATUS: \(Hex.string(data)) → \(text)")
        default:
            break
        }

        if !isNotification {
            switch short {
            case "2AD4":
                var r = Reader(data)
                if let lo = r.u16(), let hi = r.u16(), lo <= hi { speedRangeKmh = (Double(lo) * 0.01)...(Double(hi) * 0.01) }
            case "2AD5":
                var r = Reader(data)
                if let lo = r.s16(), let hi = r.s16(), lo <= hi { inclineRangePercent = (Double(lo) * 0.1)...(Double(hi) * 0.1) }
            case "2ACC":
                var r = Reader(data)
                if r.u32() != nil, let t = r.u32() { targetSettings = t }
            default: break
            }
        }
        if !isNotification, staticValues[key] == nil { staticValues[key] = data }
        addLog(kind, Decode.title(forKey: key), text, hex: Hex.string(data))
    }

    private func discoveryComplete() {
        let total = characteristics.count
        let hasBike = characteristics["1826/2AD2"] != nil
        let hasTreadmill = characteristics["1826/2ACD"] != nil
        if hasTreadmill && !hasBike { machineKind = .treadmill }
        else if hasBike && !hasTreadmill { machineKind = .bike }
        addLog(.info, "gatt", "Machine type: \(machineKind.rawValue)" + (hasBike && hasTreadmill ? " (offers BOTH bike and treadmill data)" : ""))
        addLog(.info, "gatt", "Discovery complete: \(services.count) services, \(total) characteristics. Reading and subscribing…")
        for (key, c) in characteristics.sorted(by: { $0.key < $1.key }) {
            let svc = key.split(separator: "/").first.map(String.init) ?? ""
            // FE59 is a firmware-update service and 1801 is the GATT service: do not touch either.
            if svc == "FE59" || svc == "1801" { continue }
            if c.properties.contains(.read) { peripheral?.readValue(for: c) }
            if c.properties.contains(.notify) || c.properties.contains(.indicate) {
                peripheral?.setNotifyValue(true, for: c)
            }
        }
    }

    private func propsString(_ p: CBCharacteristicProperties) -> String {
        var out: [String] = []
        if p.contains(.read) { out.append("read") }
        if p.contains(.write) { out.append("write") }
        if p.contains(.writeWithoutResponse) { out.append("writeNoResp") }
        if p.contains(.notify) { out.append("notify") }
        if p.contains(.indicate) { out.append("indicate") }
        return out.joined(separator: ", ")
    }
}

// MARK: - CBCentralManagerDelegate

extension TracerModel: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: bluetoothState = "On"
        case .poweredOff: bluetoothState = "Off"
        case .unauthorized: bluetoothState = "Not authorised (System Settings → Privacy & Security → Bluetooth)"
        case .unsupported: bluetoothState = "Unsupported"
        case .resetting: bluetoothState = "Resetting"
        case .unknown: bluetoothState = "Unknown"
        @unknown default: bluetoothState = "Unknown"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        peripherals[peripheral.identifier] = peripheral

        var adv = AdvInfo()
        adv.localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        if let u = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            adv.serviceUUIDs = u.map { $0.uuidString }
        }
        if let u = advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] {
            adv.overflowServiceUUIDs = u.map { $0.uuidString }
        }
        if let m = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            adv.manufacturerData = Hex.string(m)
        }
        adv.txPower = (advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber)?.intValue
        adv.connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue

        let resolved = peripheral.name ?? adv.localName
        let device = FoundDevice(id: peripheral.identifier,
                                 name: resolved ?? "(unnamed)",
                                 hasName: resolved != nil,
                                 rssi: RSSI.intValue,
                                 adv: adv)
        if let i = devices.firstIndex(where: { $0.id == device.id }) {
            devices[i] = device
        } else {
            devices.append(device)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connecting = false
        connectedName = peripheral.name ?? "(unnamed)"
        addLog(.info, "connect", "Connected to \(connectedName ?? "?"). Discovering services…")
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        connecting = false
        addLog(.error, "connect", "Connection failed: \(error?.localizedDescription ?? "unknown error")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        addLog(.info, "connect", "Disconnected" + (error.map { ": \($0.localizedDescription)" } ?? "."))
        connectedName = nil
        controlGranted = false
        characteristics = [:]
        let pending = waiters
        waiters = [:]
        pending.values.forEach { $0(nil) }
    }
}

// MARK: - CBPeripheralDelegate

extension TracerModel: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            addLog(.error, "gatt", "Service discovery failed: \(error.localizedDescription)")
            return
        }
        let found = peripheral.services ?? []
        services = found.map { ServiceItem(uuid: $0.uuid.uuidString, chars: []) }
        pendingServices = found.count
        if found.isEmpty { discoveryComplete() }
        for s in found { peripheral.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let serviceID = service.uuid.uuidString
        var items: [CharItem] = []
        for c in service.characteristics ?? [] {
            let key = "\(serviceID)/\(c.uuid.uuidString)"
            characteristics[key] = c
            items.append(CharItem(key: key, uuid: c.uuid.uuidString, props: propsString(c.properties)))
        }
        if let i = services.firstIndex(where: { $0.uuid == serviceID }) { services[i].chars = items }
        pendingServices -= 1
        if pendingServices == 0 { discoveryComplete() }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let k = key(for: characteristic)
        if let error {
            addLog(.error, Decode.title(forKey: k), "Read/notify error: \(error.localizedDescription)")
            return
        }
        guard let data = characteristic.value else { return }
        handle(key: k, data: data, isNotification: characteristic.isNotifying)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let title = Decode.title(forKey: key(for: characteristic))
        if let error {
            addLog(.error, title, "Subscribe failed: \(error.localizedDescription)")
        } else {
            addLog(.info, title, characteristic.isNotifying ? "Subscribed" : "Unsubscribed")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let error else { return }
        addLog(.error, Decode.title(forKey: key(for: characteristic)), "Write failed: \(error.localizedDescription)")
        if let op = lastControlOp { waiters[op]?(nil) }
    }
}
