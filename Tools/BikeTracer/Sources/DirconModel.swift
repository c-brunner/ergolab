// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Network

/// A treadmill (or trainer) found on the network through Bonjour.
struct DirconService: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let endpoint: NWEndpoint
    let txt: [String: String]

    var txtSummary: String {
        txt.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "  ")
    }
    var advertisesFTMS: Bool {
        (txt["ble-service-uuids"] ?? "").lowercased().contains("1826")
    }
}

struct DirconCharItem: Identifiable {
    var id: String { service + "/" + uuid }
    let service: String
    let uuid: String
    let properties: UInt8
}

/// Talks DIRCON to a treadmill over TCP: finds it with Bonjour, discovers its GATT table, subscribes to Treadmill Data
/// and writes to the FTMS control point, to see whether start and stop work this way (they do not over Bluetooth with
/// NordicFTMS). Everything is logged to the shared Log tab (source "DIRCON") and to its own transcript.
@MainActor
final class DirconModel: ObservableObject {

    // MARK: UI state
    @Published var browsing = false
    @Published var browserState = ""
    @Published var services: [DirconService] = []
    @Published var connecting = false
    @Published var connectedName: String?
    @Published var table: [DirconCharItem] = []
    @Published var latest: BikeDataDecoded?
    @Published var controlGranted = false
    @Published var speedRangeKmh: ClosedRange<Double>?
    @Published var inclineRangePercent: ClosedRange<Double>?
    @Published var testRunning = false
    @Published var testStatus = ""
    @Published var testResults: [String] = []
    @Published private(set) var framesSent = 0
    @Published private(set) var framesReceived = 0

    var isConnected: Bool { connectedName != nil }

    /// The shared log of the Bluetooth side, so one Log tab and one CSV show everything in order.
    weak var tracer: TracerModel?

    // MARK: Private
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var parser = DirconStreamParser()
    private var sequence: UInt8 = 0
    private var pending: [UInt8: CheckedContinuation<DirconFrame?, Never>] = [:]
    private var controlResponses: [UInt8: [UInt8]] = [:]
    private var machineEvents: [String] = []
    private var samples: [(time: Date, speed: Double?, incline: Double?, heartRate: Double?)] = []
    private var cancelRequested = false
    private(set) var transcript: [String] = []
    private(set) var connectedEndpoint = ""
    private(set) var connectedTXT = ""

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private enum UUIDs {
        static let feature: UInt16 = 0x2ACC
        static let treadmillData: UInt16 = 0x2ACD
        static let speedRange: UInt16 = 0x2AD4
        static let inclineRange: UInt16 = 0x2AD5
        static let trainingStatus: UInt16 = 0x2AD3
        static let controlPoint: UInt16 = 0x2AD9
        static let machineStatus: UInt16 = 0x2ADA
    }

    // MARK: - Logging

    private func log(_ kind: LogEntry.Kind, _ text: String, hex: String = "") {
        tracer?.addLog(kind, "DIRCON", text, hex: hex)
    }

    private func note(_ line: String) {
        transcript.append("\(Self.timeFormatter.string(from: Date())) \(line)")
    }

    // MARK: - Finding the treadmill

    func startBrowsing() {
        stopBrowsing()
        services = []
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Dircon.serviceType, domain: nil), using: .tcp)
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                self?.browserState = "\(state)"
                if case .failed(let error) = state {
                    self?.log(.error, "Bonjour search failed: \(error). Allow Local Network access for Bike Tracer in System Settings > Privacy & Security.")
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in self?.update(results) }
        }
        self.browser = browser
        browsing = true
        browser.start(queue: .main)
        log(.info, "Searching for \(Dircon.serviceType) on the local network…")
    }

    func stopBrowsing() {
        browser?.cancel()
        browser = nil
        browsing = false
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        services = results.compactMap { result -> DirconService? in
            guard case .service(let name, _, _, _) = result.endpoint else { return nil }
            var txt: [String: String] = [:]
            if case .bonjour(let record) = result.metadata { txt = record.dictionary }
            return DirconService(name: name, endpoint: result.endpoint, txt: txt)
        }
        .sorted { $0.name < $1.name }
        log(.info, "Found \(services.count) DIRCON device(s): " + services.map(\.name).joined(separator: ", "))
    }

    // MARK: - Connecting

    func connect(_ service: DirconService) {
        connectedTXT = service.txtSummary
        open(service.endpoint, name: service.name, address: "\(service.endpoint)")
    }

    func connect(host: String, port: UInt16) {
        let h = host.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty, let p = NWEndpoint.Port(rawValue: port) else {
            log(.error, "Enter the treadmill's IP address (or host name) and a port.")
            return
        }
        connectedTXT = ""
        open(.hostPort(host: NWEndpoint.Host(h), port: p), name: "\(h):\(port)", address: "\(h):\(port)")
    }

    private func open(_ endpoint: NWEndpoint, name: String, address: String) {
        disconnect()
        stopBrowsing()
        resetSession()
        connectedEndpoint = address
        connecting = true
        let c = NWConnection(to: endpoint, using: .tcp)
        connection = c
        c.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.stateChanged(state, connection: c, name: name) }
        }
        log(.info, "Connecting to \(name) (\(address)) over TCP…")
        c.start(queue: .main)
    }

    private func stateChanged(_ state: NWConnection.State, connection c: NWConnection, name: String) {
        guard connection === c else { return }
        switch state {
        case .ready:
            connecting = false
            connectedName = name
            log(.info, "TCP connection to \(name) is up.")
            note("CONNECTED \(name) \(connectedEndpoint)")
            receive(on: c)
            Task { await discover() }
        case .failed(let error):
            log(.error, "Connection failed: \(error)")
            cleanup()
        case .waiting(let error):
            log(.info, "Connection waiting: \(error)")
        case .cancelled:
            cleanup()
        default:
            break
        }
    }

    func disconnect() {
        guard let c = connection else { return }
        cancelRequested = true
        if isConnected, controlGranted {
            // Do not leave a moving belt behind: stop first, then drop the connection.
            Task {
                _ = await control([0x08, 0x01], label: "Stop before disconnect", timeout: 2)
                c.cancel()
            }
        } else {
            c.cancel()
        }
    }

    private func cleanup() {
        connection = nil
        connecting = false
        connectedName = nil
        controlGranted = false
        for (_, cont) in pending { cont.resume(returning: nil) }
        pending = [:]
        log(.info, "DIRCON connection closed.")
        note("DISCONNECTED")
    }

    private func resetSession() {
        parser = DirconStreamParser()
        sequence = 0
        pending = [:]
        controlResponses = [:]
        machineEvents = []
        samples = []
        table = []
        latest = nil
        controlGranted = false
        speedRangeKmh = nil
        inclineRangePercent = nil
        testResults = []
        testStatus = ""
        transcript = []
        cancelRequested = false
        framesSent = 0
        framesReceived = 0
    }

    // MARK: - Receiving

    private func receive(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, self.connection === c else { return }
                if let data, !data.isEmpty {
                    for frame in self.parser.feed(data) { self.handle(frame) }
                }
                if let error {
                    self.log(.error, "Receive failed: \(error)")
                    c.cancel()
                    return
                }
                if isComplete {
                    self.log(.info, "The treadmill closed the connection.")
                    c.cancel()
                    return
                }
                self.receive(on: c)
            }
        }
    }

    private func handle(_ frame: DirconFrame) {
        framesReceived += 1
        let bytes = frame.encoded()
        if frame.identifier == Dircon.MessageID.notification.rawValue {
            guard let n = DirconAnswer.value(frame.payload) else {
                log(.error, "Notification with a payload that is too short", hex: Hex.string(bytes))
                return
            }
            handleNotification(uuid: n.uuid, value: n.value, frame: frame)
            return
        }
        log(.response, frame.summary, hex: Hex.string(bytes))
        note("RESPONSE \(frame.summary): \(Hex.string(bytes))")
        if pending[frame.sequence] != nil {
            resolve(frame.sequence, frame)
        } else if pending.count == 1, let only = pending.keys.first {
            log(.info, "Answer #\(frame.sequence) matches no request; taking it as the answer to #\(only) (the only open one).")
            resolve(only, frame)
        } else {
            log(.info, "Answer #\(frame.sequence) matches no open request.")
        }
    }

    private func handleNotification(uuid: Data, value: Data, frame: DirconFrame) {
        let short = DirconUUID.short(of: uuid)
        let name = DirconUUID.display(uuid)
        switch short {
        case UUIDs.treadmillData:
            if let d = Decode.treadmillData(value) {
                latest = d
                samples.append((Date(), d.values["speed"], d.values["incline"], d.values["heartRate"]))
                if samples.count > 1200 { samples.removeFirst(samples.count - 1200) }
                log(.notify, "Treadmill Data (2ACD)", hex: Hex.string(value))
            }
        case UUIDs.controlPoint:
            let b = [UInt8](value)
            let text = Decode.controlResponse(value)
            log(.response, "Control Point: \(text)", hex: Hex.string(value))
            note("CONTROL POINT RESPONSE: \(Hex.string(b)) → \(text)")
            if b.count >= 3, b[0] == 0x80 {
                controlResponses[b[1]] = b
                if b[1] == 0x00, b[2] == 0x01 { controlGranted = true }
            }
        case UUIDs.machineStatus:
            let text = Decode.machineStatus(value)
            machineEvents.append(text)
            log(.notify, "Machine status: \(text)", hex: Hex.string(value))
            note("MACHINE STATUS: \(Hex.string(value)) → \(text)")
        case UUIDs.trainingStatus:
            let text = Decode.trainingStatus(value)
            machineEvents.append(text)
            log(.notify, "Training status: \(text)", hex: Hex.string(value))
            note("TRAINING STATUS: \(Hex.string(value)) → \(text)")
        default:
            log(.notify, "Notification \(name)", hex: Hex.string(value))
        }
    }

    // MARK: - Requests

    private func resolve(_ seq: UInt8, _ frame: DirconFrame?) {
        pending.removeValue(forKey: seq)?.resume(returning: frame)
    }

    /// Sends one request and waits for the answer with the same sequence number (nil after the timeout).
    func request(_ build: (UInt8) -> DirconFrame, label: String, timeout: Double = 3) async -> DirconFrame? {
        guard let c = connection, isConnected else {
            log(.error, "Not connected.")
            return nil
        }
        sequence = sequence &+ 1
        let frame = build(sequence)
        let seq = frame.sequence
        let bytes = frame.encoded()
        framesSent += 1
        log(.write, label, hex: Hex.string(bytes))
        note("SEND \(label): \(Hex.string(bytes))")
        let answer: DirconFrame? = await withCheckedContinuation { cont in
            pending[seq] = cont
            c.send(content: bytes, completion: .contentProcessed { [weak self] error in
                guard let error else { return }
                Task { @MainActor in
                    self?.log(.error, "Send failed: \(error)")
                    self?.resolve(seq, nil)
                }
            })
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.resolve(seq, nil)
            }
        }
        if answer == nil { log(.error, "No answer to \(label) within \(g(timeout)) s.") }
        return answer
    }

    /// Writes a frame the rider typed as hex, header included, without waiting for an answer.
    func sendRaw(hex: String) {
        guard let c = connection, isConnected else { log(.error, "Not connected."); return }
        guard let data = Hex.parse(hex), !data.isEmpty else { log(.error, "Could not parse hex: \(hex)"); return }
        framesSent += 1
        log(.write, "Raw frame", hex: Hex.string(data))
        note("SEND raw: \(Hex.string(data))")
        c.send(content: data, completion: .contentProcessed { _ in })
    }

    // MARK: - Discovery

    private func discover() async {
        log(.info, "Discovering the GATT table over DIRCON…")
        let answer = await request({ DirconRequest.discoverServices(sequence: $0) }, label: "Discover services")
        var serviceUUIDs: [Data] = []
        if let answer, answer.isSuccess { serviceUUIDs = DirconAnswer.services(answer.payload) }
        log(.info, "Services: " + (serviceUUIDs.isEmpty ? "none parsed" : serviceUUIDs.map(DirconUUID.display).joined(separator: ", ")))

        for service in serviceUUIDs {
            guard let short = DirconUUID.short(of: service) else { continue }
            let reply = await request({ DirconRequest.discoverCharacteristics(service: short, sequence: $0) },
                                      label: "Discover characteristics of \(DirconUUID.display(service))")
            guard let reply, reply.isSuccess, let parsed = DirconAnswer.characteristics(reply.payload) else { continue }
            for item in parsed.items {
                table.append(DirconCharItem(service: DirconUUID.display(parsed.service),
                                            uuid: DirconUUID.display(item.uuid), properties: item.properties))
            }
        }

        // The FTMS characteristics are fixed, so the reads and subscriptions are tried even if the table could not be parsed.
        for (uuid, label) in [(UUIDs.speedRange, "Supported speed range"), (UUIDs.inclineRange, "Supported inclination range")] {
            let r = await request({ DirconRequest.read(characteristic: uuid, sequence: $0) }, label: "Read \(label) (\(String(format: "%04X", uuid)))")
            guard let r, r.isSuccess, let v = DirconAnswer.value(r.payload)?.value else { continue }
            var reader = Reader(v)
            if uuid == UUIDs.speedRange, let lo = reader.u16(), let hi = reader.u16(), lo <= hi {
                speedRangeKmh = (Double(lo) * 0.01)...(Double(hi) * 0.01)
            }
            if uuid == UUIDs.inclineRange, let lo = reader.s16(), let hi = reader.s16(), lo <= hi {
                inclineRangePercent = (Double(lo) * 0.1)...(Double(hi) * 0.1)
            }
        }
        for uuid in [UUIDs.treadmillData, UUIDs.controlPoint, UUIDs.machineStatus, UUIDs.trainingStatus] {
            _ = await request({ DirconRequest.enableNotifications(characteristic: uuid, on: true, sequence: $0) },
                              label: "Enable notifications \(String(format: "%04X", uuid))")
        }
        log(.info, "Discovery done. Request control, then Start.")
    }

    // MARK: - Control point

    /// Writes to the FTMS control point and waits for the machine's answer to the write and for the control point response.
    @discardableResult
    func control(_ bytes: [UInt8], label: String, timeout: Double = 3) async -> [UInt8]? {
        guard let op = bytes.first else { return nil }
        controlResponses[op] = nil
        let ack = await request({ DirconRequest.write(characteristic: UUIDs.controlPoint, value: bytes, sequence: $0) },
                                label: label, timeout: timeout)
        if let ack, !ack.isSuccess { log(.error, "\(label): the write was answered with \(Dircon.name(ofResponseCode: ack.responseCode)).") }
        let end = Date().addingTimeInterval(timeout)
        while controlResponses[op] == nil, Date() < end {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return controlResponses[op]
    }

    func requestControl() { Task { await control([0x00], label: "Request control") } }
    func start() { Task { await control([0x07], label: "Start / resume") } }
    func pause() { Task { await control([0x08, 0x02], label: "Pause") } }
    func stop() { Task { await control([0x08, 0x01], label: "Stop") } }

    func setTargetSpeed(_ kmh: Double) {
        let raw = UInt16(clamping: max(Int((kmh * 100).rounded()), 0))
        Task { await control([0x02, UInt8(raw & 0xFF), UInt8(raw >> 8)], label: "Set target speed \(g(kmh)) km/h (raw \(raw))") }
    }

    func setTargetInclination(_ percent: Double) {
        let raw = Int16(clamping: Int((percent * 10).rounded()))
        Task { await control([0x03, UInt8(truncatingIfNeeded: raw), UInt8(truncatingIfNeeded: raw >> 8)],
                             label: "Set target incline \(g(percent)) % (raw \(raw))") }
    }

    func emergencyStop() {
        cancelRequested = true
        Task { await control([0x08, 0x01], label: "EMERGENCY STOP", timeout: 2) }
    }

    func cancelTest() { cancelRequested = true }

    // MARK: - Start and stop test

    func runStartStopTest() {
        guard !testRunning, isConnected else { return }
        testRunning = true
        cancelRequested = false
        testResults = []
        Task { await startStopTest() }
    }

    private func status(_ text: String) {
        testStatus = text
        note("TEST: \(text)")
        log(.info, text)
    }

    private func fmt(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "n/a" }

    private func wait(_ seconds: Double) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !cancelRequested { try? await Task.sleep(nanoseconds: 200_000_000) }
    }

    /// Waits and describes the speed, incline and heart rate every `every` seconds.
    private func watch(seconds: Double, every: Double = 2) async -> String {
        var parts: [String] = []
        var t = 0.0
        while t < seconds, !cancelRequested {
            await wait(every)
            t += every
            parts.append("t+\(g(t))s \(fmt(samples.last?.speed)) km/h, \(fmt(samples.last?.incline)) %")
        }
        return parts.joined(separator: "  |  ")
    }

    private func result(_ response: [UInt8]?) -> String {
        guard let response else { return "NO RESPONSE (timeout)" }
        return Hex.string(response) + " → " + Decode.controlResponse(Data(response))
    }

    private func ok(_ response: [UInt8]?) -> Bool {
        guard let r = response, r.count >= 3 else { return false }
        return r[0] == 0x80 && r[2] == 0x01
    }

    private func maxSpeed(since: Date) -> Double {
        samples.filter { $0.time >= since }.compactMap(\.speed).max() ?? 0
    }

    /// Request control, Start (watch whether the belt moves), a target of 3 km/h (watch), Stop (watch whether it stops).
    private func startStopTest() async {
        var lines: [String] = []
        machineEvents = []

        status("1/5 Requesting control…")
        let r1 = await control([0x00], label: "[Start/stop test] Request control")
        lines.append("Request control (00): " + result(r1))

        status("2/5 Start (07). Stand on the side rails; the treadmill may count down 3-2-1…")
        let startedAt = Date()
        let r2 = await control([0x07], label: "[Start/stop test] Start / resume")
        lines.append("Start (07): " + result(r2))
        let afterStart = await watch(seconds: 12)
        let movedByStart = maxSpeed(since: startedAt) >= 0.5
        lines.append("12 s after Start: " + afterStart)
        lines.append("status events: " + (machineEvents.isEmpty ? "none" : machineEvents.joined(separator: " ; ")))

        status("3/5 Target speed 3 km/h (02 2C 01)…")
        let targetAt = Date()
        machineEvents = []
        let r3 = await control([0x02, 0x2C, 0x01], label: "[Start/stop test] Set target speed 3 km/h")
        lines.append("Target speed 3 km/h (02): " + result(r3))
        let afterTarget = await watch(seconds: 15, every: 3)
        let movedByTarget = maxSpeed(since: targetAt) >= 0.5
        lines.append("15 s after the target: " + afterTarget)
        lines.append("status events: " + (machineEvents.isEmpty ? "none" : machineEvents.joined(separator: " ; ")))

        status("4/5 Stop (08 01)…")
        let stoppedAt = Date()
        machineEvents = []
        let r4 = await control([0x08, 0x01], label: "[Start/stop test] Stop")
        lines.append("Stop (08 01): " + result(r4))
        let afterStop = await watch(seconds: 12)
        lines.append("12 s after Stop: " + afterStop)
        lines.append("status events: " + (machineEvents.isEmpty ? "none" : machineEvents.joined(separator: " ; ")))
        let stopSamples = samples.filter { $0.time >= stoppedAt }.compactMap(\.speed)
        let stopped = (stopSamples.last ?? 99) <= 0.2
        let belowWhenMoving = (movedByStart || movedByTarget)

        status("5/5 Result")
        let startVerdict: String
        if movedByStart {
            startVerdict = "START WORKS: the belt moved after Start alone (max \(fmt(maxSpeed(since: startedAt))) km/h)."
        } else if movedByTarget {
            startVerdict = "Start (07) alone did not move the belt (\(ok(r2) ? "it was answered with success" : "it was not answered with success")), but the target speed did: the treadmill starts on a speed target."
        } else {
            startVerdict = "THE BELT NEVER MOVED: neither Start nor the target speed worked over DIRCON. See the responses above (a NOT SUPPORTED or CONTROL NOT PERMITTED answer, or none, tells why)."
        }
        let stopVerdict: String
        if !belowWhenMoving {
            stopVerdict = "Stop could not be judged because the belt never moved."
        } else if stopped {
            stopVerdict = "STOP WORKS: the speed fell to \(fmt(stopSamples.last)) km/h after Stop (08 01)."
        } else {
            stopVerdict = "STOP DID NOT STOP THE BELT: the speed was still \(fmt(stopSamples.last)) km/h 12 s after Stop (\(ok(r4) ? "success was answered" : "no success answer")). Press stop on the treadmill. Try Pause (08 02) and a target of 0 next."
        }
        lines.append("VERDICT start: " + startVerdict)
        lines.append("VERDICT stop: " + stopVerdict)
        if cancelRequested { lines.append("(The test was cancelled early; a stop was sent.)") }

        if cancelRequested { _ = await control([0x08, 0x01], label: "[Start/stop test] Stop (cancelled)", timeout: 2) }
        testResults = lines
        note("TEST RESULT:\n" + lines.joined(separator: "\n"))
        testStatus = "Done."
        testRunning = false
    }

    // MARK: - Report

    func makeReport() -> String {
        var out = "# DIRCON trace\n\n"
        out += "- Captured: \(ISO8601DateFormatter().string(from: Date()))\n"
        out += "- Mac: macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        out += "- Treadmill: \(connectedName ?? "(not connected right now)"), \(connectedEndpoint)\n"
        out += "- Bonjour TXT record: \(connectedTXT.isEmpty ? "n/a" : connectedTXT)\n"
        out += "- Frames sent / received: \(framesSent) / \(framesReceived)\n"
        out += "- Control granted: \(controlGranted ? "yes" : "no")\n"
        out += "- Speed range: \(speedRangeKmh.map { "\(g($0.lowerBound))…\(g($0.upperBound)) km/h" } ?? "not read")\n"
        out += "- Incline range: \(inclineRangePercent.map { "\(g($0.lowerBound))…\(g($0.upperBound)) %" } ?? "not read")\n"
        out += "\n## GATT table over DIRCON\n\n"
        if table.isEmpty { out += "(not discovered or not parsed)\n" }
        for item in table {
            out += "- service `\(item.service)` characteristic `\(item.uuid)` [\(Dircon.propertiesText(item.properties))]\n"
        }
        out += "\n## Frames, control point responses, status events, tests\n\n```\n"
        out += transcript.isEmpty ? "(nothing yet)\n" : transcript.joined(separator: "\n") + "\n"
        out += "```\n"
        if !testResults.isEmpty { out += "\n## Last test result\n\n```\n" + testResults.joined(separator: "\n") + "\n```\n" }
        return out
    }
}
