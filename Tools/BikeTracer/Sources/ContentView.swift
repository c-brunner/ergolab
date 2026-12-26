// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import AppKit

struct ContentView: View {
    var body: some View {
        HSplitView {
            DeviceListView()
                .frame(minWidth: 270, idealWidth: 310, maxWidth: 420)
            DetailTabs()
                .frame(minWidth: 640)
        }
    }
}

// MARK: - Device list

private struct Badge: View {
    let text: String
    let color: Color
    init(_ text: String, _ color: Color) { self.text = text; self.color = color }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(0.2), in: Capsule())
    }
}

struct DeviceListView: View {
    @EnvironmentObject var model: TracerModel
    @State private var query = ""
    @State private var onlyNamed = true

    private var shown: [FoundDevice] {
        model.devices
            .filter { !onlyNamed || $0.hasName || $0.advertisesFTMS }
            .filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            .sorted { a, b in
                if a.advertisesFTMS != b.advertisesFTMS { return a.advertisesFTMS }
                if a.looksLikeTheBike != b.looksLikeTheBike { return a.looksLikeTheBike }
                if a.looksLikeTreadmill != b.looksLikeTreadmill { return a.looksLikeTreadmill }
                return a.rssi > b.rssi
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(model.bluetoothState == "On" ? Color.green : Color.red)
                    .frame(width: 10, height: 10)
                Text("Bluetooth: \(model.bluetoothState)").font(.caption)
            }

            HStack {
                Button(model.scanning ? "Stop scan" : "Scan") {
                    model.scanning ? model.stopScan() : model.startScan()
                }
                if model.isConnected {
                    Button("Disconnect") { model.disconnect() }
                }
            }

            TextField("Filter by name", text: $query)
            Toggle("Hide unnamed devices", isOn: $onlyNamed).font(.caption)

            List(shown) { d in
                Button {
                    model.connect(d.id)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(d.name).font(.headline)
                            Spacer()
                            Text("\(d.rssi) dBm").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 6) {
                            if d.advertisesFTMS { Badge("FTMS", .green) }
                            if d.looksLikeTheBike { Badge("likely bike", .blue) }
                            if d.looksLikeTreadmill { Badge("likely treadmill", .purple) }
                            if d.id == model.connectedID && model.isConnected { Badge("connected", .orange) }
                        }
                        Text(d.id.uuidString)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Text("Click a device to connect. Bike: pedal a few turns first so it is awake and advertising. Treadmill: switch it on and start the NordicFTMS bridge.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
    }
}

// MARK: - Tabs

struct DetailTabs: View {
    var body: some View {
        TabView {
            LiveView().tabItem { Label("Live", systemImage: "waveform.path.ecg") }
            LogView().tabItem { Label("Log", systemImage: "list.bullet.rectangle") }
            GattView().tabItem { Label("GATT", systemImage: "list.bullet.indent") }
            TestsView().tabItem { Label("Tests", systemImage: "checkmark.seal") }
            DirconView().tabItem { Label("DIRCON", systemImage: "wifi") }
            ReportView().tabItem { Label("Report", systemImage: "doc.text") }
        }
        .padding(8)
    }
}

// MARK: - Live

private struct FieldDef: Identifiable {
    let title: String
    let key: String
    let unit: String
    var id: String { key }
}

struct LiveView: View {
    @EnvironmentObject var model: TracerModel
    @State private var powerText = "100"
    @State private var resistanceText = "100"
    @State private var rawHex = "05 64 00"
    @State private var note = ""
    @State private var speedText = "3.0"
    @State private var inclineText = "0.0"

    private let treadmillFields = [
        FieldDef(title: "Speed", key: "speed", unit: "km/h"),
        FieldDef(title: "Incline", key: "incline", unit: "%"),
        FieldDef(title: "Pace", key: "pace", unit: "min/km"),
        FieldDef(title: "Distance", key: "distance", unit: "m"),
        FieldDef(title: "Heart rate", key: "heartRate", unit: "bpm"),
        FieldDef(title: "Energy", key: "energy", unit: "kcal"),
        FieldDef(title: "Elapsed", key: "elapsed", unit: "s"),
        FieldDef(title: "Power", key: "power", unit: "W"),
        FieldDef(title: "Avg speed", key: "avgSpeed", unit: "km/h"),
        FieldDef(title: "Ramp angle", key: "rampAngle", unit: "°"),
        FieldDef(title: "Elev gain +", key: "elevGainPos", unit: "m"),
        FieldDef(title: "Remaining", key: "remaining", unit: "s")
    ]

    private let fields = [
        FieldDef(title: "Speed", key: "speed", unit: "km/h"),
        FieldDef(title: "Cadence", key: "cadence", unit: "rpm"),
        FieldDef(title: "Power", key: "power", unit: "W"),
        FieldDef(title: "Resistance", key: "resistance", unit: ""),
        FieldDef(title: "Distance", key: "distance", unit: "m"),
        FieldDef(title: "Energy", key: "energy", unit: "kcal"),
        FieldDef(title: "Heart rate", key: "heartRate", unit: "bpm"),
        FieldDef(title: "Elapsed", key: "elapsed", unit: "s"),
        FieldDef(title: "Avg speed", key: "avgSpeed", unit: "km/h"),
        FieldDef(title: "Avg cadence", key: "avgCadence", unit: "rpm"),
        FieldDef(title: "Avg power", key: "avgPower", unit: "W")
    ]

    private func number(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
    }

    private func nudge(_ text: inout String, by delta: Double) {
        text = g((((number(text) ?? 0) + delta) * 10).rounded() / 10)
    }

    /// Speed and incline for a treadmill. The belt moves as soon as you start it: stand on the side rails first.
    private var treadmillControls: some View {
        GroupBox("Treadmill: speed and incline") {
            VStack(alignment: .leading, spacing: 10) {
                Text("The belt MOVES. Request control, then Start (many treadmills count down 3-2-1), then set a speed. Stand on the side rails until you are ready, and keep the safety key within reach.")
                    .font(.callout).foregroundStyle(.orange)

                HStack(spacing: 8) {
                    Text("Target speed (km/h)").frame(width: 150, alignment: .leading)
                    Button("−") { nudge(&speedText, by: -0.5) }
                    TextField("km/h", text: $speedText).frame(width: 60)
                    Button("+") { nudge(&speedText, by: 0.5) }
                    Button("Set speed") {
                        if let v = number(speedText) { model.setTargetSpeed(v) }
                    }
                    Text(model.speedRangeKmh.map { "range \(g($0.lowerBound))…\(g($0.upperBound)) km/h" } ?? "range not read")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Text("Target incline (%)").frame(width: 150, alignment: .leading)
                    Button("−") { nudge(&inclineText, by: -0.5) }
                    TextField("%", text: $inclineText).frame(width: 60)
                    Button("+") { nudge(&inclineText, by: 0.5) }
                    Button("Set incline") {
                        if let v = number(inclineText) { model.setTargetInclination(v) }
                    }
                    Text(model.inclineRangePercent.map { "range \(g($0.lowerBound))…\(g($0.upperBound)) %" } ?? "range not read")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Request control") { model.requestControl() }
                    Button("Start") { model.startMachine() }
                    Button("Pause") { model.pauseMachine() }
                    Button("Speed 0") { model.setTargetSpeed(0) }
                    Button("STOP") { model.emergencyStop() }
                        .tint(.red)
                        .keyboardShortcut(.escape, modifiers: [])
                }
                if let t = model.targetSettings {
                    Text("The treadmill says it accepts: target speed \(t & 1 != 0 ? "YES" : "NO"), target inclination \(t & 2 != 0 ? "YES" : "NO").")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Escape = STOP. Each command and the treadmill's answer appear in the Log tab. The values 0 and out-of-range numbers are sent as typed, so you can see how the treadmill reacts.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(!model.isConnected)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(model.connectedName.map { "Connected: \($0)" } ?? (model.connecting ? "Connecting…" : "Not connected"))
                        .font(.title3.bold())
                    Spacer()
                    if model.machineKind != .unknown { Badge(model.machineKind.rawValue, .blue) }
                    Text(String(format: "%.1f packets/s", model.packetRate)).monospacedDigit()
                    Text(model.controlGranted ? "control granted" : "no control")
                        .font(.caption)
                        .foregroundStyle(model.controlGranted ? Color.green : Color.secondary)
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    ForEach(model.machineKind == .treadmill ? treadmillFields : fields) { f in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.title).font(.caption).foregroundStyle(.secondary)
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(model.latest?.values[f.key].map { g($0) } ?? "–")
                                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                Text(f.unit).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    }
                }

                GroupBox(model.machineKind == .treadmill ? "Last Treadmill Data packet" : "Last Indoor Bike Data packet") {
                    Text(model.latest?.text ?? "No packet yet. Pedal a few turns (bike) or start the belt (treadmill).")
                        .font(.system(.callout, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }

                if model.machineKind == .treadmill { treadmillControls }

                GroupBox("Control point (order matters: request control, then start, then a target)") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Button("Request control") { model.requestControl() }
                            Button("Start / resume") { model.startMachine() }
                            Button("Pause") { model.pauseMachine() }
                            Button("Stop") { model.stopMachine() }
                            Button("Reset") { model.resetMachine() }
                        }
                        if model.machineKind != .treadmill {
                            HStack {
                                Text("Target power (W)")
                                TextField("W", text: $powerText).frame(width: 70)
                                Button("Set") { model.setTargetPower(Int(powerText) ?? 0) }
                            }
                            HStack {
                                Text("Target resistance (raw, 0.1 units, 0–255)")
                                TextField("raw", text: $resistanceText).frame(width: 70)
                                Button("Set") { model.setTargetResistanceRaw(Int(resistanceText) ?? 0) }
                            }
                        }
                        HStack {
                            Text("Raw hex")
                            TextField("05 64 00", text: $rawHex)
                                .font(.system(.body, design: .monospaced))
                            Button("Send") { model.sendRaw(hex: rawHex) }
                        }
                        Text("Spin-down (opcode 0x13) is blocked because it would start a calibration.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(!model.isConnected)

                GroupBox("Add a note to the log") {
                    HStack {
                        TextField("e.g. pedalling at about 80 rpm, easy", text: $note)
                            .onSubmit { model.addNote(note); note = "" }
                        Button("Add note") { model.addNote(note); note = "" }
                    }
                }
            }
            .padding()
        }
    }
}

// MARK: - Log

struct LogView: View {
    @EnvironmentObject var model: TracerModel
    @State private var hidden: Set<LogEntry.Kind> = []
    @State private var search = ""
    @State private var follow = true

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private var entries: [LogEntry] {
        model.log.filter { e in
            !hidden.contains(e.kind)
                && (search.isEmpty
                    || e.text.localizedCaseInsensitiveContains(search)
                    || e.source.localizedCaseInsensitiveContains(search)
                    || e.hex.localizedCaseInsensitiveContains(search))
        }
    }

    private func color(_ kind: LogEntry.Kind) -> Color {
        switch kind {
        case .info: return .secondary
        case .read: return .blue
        case .notify: return .green
        case .write: return .orange
        case .response: return .purple
        case .note: return .yellow
        case .error: return .red
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("Search", text: $search).frame(maxWidth: 220)
                Menu("Show") {
                    ForEach(LogEntry.Kind.allCases, id: \.self) { kind in
                        Toggle(kind.rawValue, isOn: Binding(
                            get: { !hidden.contains(kind) },
                            set: { on in
                                if on { hidden.remove(kind) } else { hidden.insert(kind) }
                            }))
                    }
                }
                .frame(width: 80)
                Toggle("Follow", isOn: $follow)
                Spacer()
                Text("\(entries.count) / \(model.log.count) entries").font(.caption).foregroundStyle(.secondary)
                Button("Copy CSV") { Exporter.copy(model.exportCSV()) }
                Button("Save CSV…") { Exporter.save(model.exportCSV(), suggestedName: "bike-trace-log.csv") }
                Button("Clear") { model.clearLog() }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(entries) { e in
                            HStack(alignment: .top, spacing: 8) {
                                Text(Self.timeFormatter.string(from: e.time))
                                    .foregroundStyle(.secondary)
                                Text(e.kind.rawValue.uppercased())
                                    .foregroundStyle(color(e.kind))
                                    .frame(width: 68, alignment: .leading)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(e.hex.isEmpty ? e.source : "\(e.source)   \(e.hex)").bold()
                                    Text(e.text)
                                }
                            }
                            .font(.system(size: 11, design: .monospaced))
                            .id(e.id)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                .onChange(of: model.log.count) { _, _ in
                    if follow, let last = entries.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
        .padding()
    }
}

// MARK: - GATT

struct GattView: View {
    @EnvironmentObject var model: TracerModel

    var body: some View {
        List {
            if model.services.isEmpty {
                Text("Connect to the bike to see its services.").foregroundStyle(.secondary)
            }
            ForEach(model.services) { svc in
                Section {
                    ForEach(svc.chars) { c in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(Decode.title(forKey: c.key)).font(.headline)
                                Spacer()
                                Text(c.props).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(c.uuid)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                            if let v = model.staticValues[c.key] {
                                Text(Hex.string(v)).font(.system(.body, design: .monospaced))
                                let decoded = Decode.describe(key: c.key, data: v)
                                if !decoded.isEmpty { Text(decoded).font(.callout) }
                            }
                        }
                        .textSelection(.enabled)
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("\(Decode.serviceNames[svc.uuid] ?? "Service")   [\(svc.uuid)]")
                }
            }
        }
    }
}

// MARK: - Tests

struct TestsView: View {
    @EnvironmentObject var model: TracerModel

    /// The belt starts moving: ask first.
    private func confirmTreadmill(_ run: () -> Void) {
        let alert = NSAlert()
        alert.messageText = "The treadmill belt will move"
        alert.informativeText = "The test starts the belt at 3 to 5 km/h. Stand on the side rails, clip on the safety key and be ready to step on. You can stop it with Escape, Cancel or the treadmill's own stop button."
        alert.addButton(withTitle: "Start test")
        alert.addButton(withTitle: "Not now")
        alert.alertStyle = .warning
        if alert.runModal() == .alertFirstButtonReturn { run() }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("Treadmill speed test (does the treadmill follow a target speed?)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("The belt MOVES. Requests control, starts, waits 8 s for the countdown, then sets 3, 4, 5 and 3 km/h for 25 seconds each and records the measured speed and incline every 5 seconds, then slows to 3 km/h and stops. Walk on the belt, stay near the safety key, and press Escape (or Cancel) at any time to stop. Takes about 2.5 minutes.")
                            .font(.callout)
                        Button("Run treadmill speed test") { confirmTreadmill { model.runTreadmillSpeedTest() } }
                            .disabled(!model.isConnected || model.testRunning || model.machineKind == .bike)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("Treadmill incline test (does the treadmill follow a target incline?)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("The belt MOVES at 3 km/h. After start and countdown it sets incline 0, 2, 4, 6 and 0 % for 25 seconds each and records the reported incline every 5 seconds, then stops. The incline motor is slow, so check the paths in the result. Takes about 2.5 minutes.")
                            .font(.callout)
                        Button("Run treadmill incline test") { confirmTreadmill { model.runTreadmillInclineTest() } }
                            .disabled(!model.isConnected || model.testRunning || model.machineKind == .bike)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("ERG test (does the bike hold a target power?)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Requests control, starts the machine, then sets 80 W, 120 W, 160 W and 80 W for 30 seconds each and records power, cadence and resistance every 5 seconds. Pedal steadily at about 70 rpm the whole time. Takes about 2.5 minutes.")
                            .font(.callout)
                        Button("Run ERG test") { model.runERGTest() }
                            .disabled(!model.isConnected || model.testRunning || model.machineKind == .treadmill)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("Resistance sweep (what does the resistance command do?)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sets target resistance with a one-byte value (raw 100, 150, 200, 250, 50) and then a two-byte value (raw 300, 400, 600, 800, 100), 10 seconds each, recording the resistance the bike reports every 2 seconds. Keep pedalling at about 60 rpm and note how hard it feels at each step (use the note box on the Live tab). Takes about 2 minutes.")
                            .font(.callout)
                        Button("Run resistance sweep") { model.runResistanceSweep() }
                            .disabled(!model.isConnected || model.testRunning || model.machineKind == .treadmill)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("Simulation test (does a simulated road grade change the resistance?)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sets a simulated grade of 0, 3, 6, 10, 15 and 0 % for 10 seconds each (FTMS op 0x11) and records the resistance and power the bike reports. Keep pedalling at about 60 rpm and note how hard it feels. Takes about 1.5 minutes.")
                            .font(.callout)
                        Button("Run simulation test") { model.runSimulationTest() }
                            .disabled(!model.isConnected || model.testRunning || model.machineKind == .treadmill)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack {
                    if model.testRunning { ProgressView().controlSize(.small) }
                    Text(model.testStatus.isEmpty ? "No test running." : model.testStatus)
                    Spacer()
                    if model.testRunning { Button("Cancel") { model.cancelTest() } }
                    if model.testRunning && model.machineKind == .treadmill {
                        Button("STOP BELT") { model.emergencyStop() }.tint(.red)
                    }
                }

                if !model.testResults.isEmpty {
                    GroupBox("Result") {
                        Text(model.testResults.joined(separator: "\n"))
                            .font(.system(.callout, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding()
        }
    }
}

// MARK: - Report

struct ReportView: View {
    @EnvironmentObject var model: TracerModel
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Refresh") { text = model.makeReport() }
                Button("Copy report") { Exporter.copy(text) }
                Button("Save report…") { Exporter.save(text, suggestedName: "bike-trace-report.md") }
                Spacer()
                Button("Copy Swift test fixtures") { Exporter.copy(model.makeFixtures()) }
            }
            ScrollView {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(8)
            }
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding()
        .onAppear { text = model.makeReport() }
    }
}
