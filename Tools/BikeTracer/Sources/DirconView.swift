// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import AppKit

/// The DIRCON tab: the treadmill over Wi-Fi instead of Bluetooth, to test whether Start and Stop work that way.
struct DirconView: View {
    @EnvironmentObject var dircon: DirconModel
    @State private var host = ""
    @State private var port = String(Dircon.defaultPort)
    @State private var speedText = "3"
    @State private var inclineText = "0"
    @State private var rawHex = ""

    private func number(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
    }

    private func nudge(_ text: inout String, by delta: Double) {
        text = g((((number(text) ?? 0) + delta) * 10).rounded() / 10)
    }

    /// The belt starts moving: ask first.
    private func confirmStart() {
        let alert = NSAlert()
        alert.messageText = "The treadmill belt will move"
        alert.informativeText = "The test requests control, sends Start, sets 3 km/h and then sends Stop. Stand on the side rails, clip on the safety key and be ready to step on. You can stop it with Escape, Cancel or the treadmill's own stop button."
        alert.addButton(withTitle: "Start test")
        alert.addButton(withTitle: "Not now")
        alert.alertStyle = .warning
        if alert.runModal() == .alertFirstButtonReturn { dircon.runStartStopTest() }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("What this is") {
                    Text("DIRCON (Wahoo Direct Connect) serves the treadmill's Bluetooth fitness service over Wi-Fi. NordicFTMS offers a NordicTrack treadmill this way as \"KICKR RUN <id>\". This tab talks to it over the network and sends FTMS Start and Stop through the control point, to see whether they work there (over Bluetooth with NordicFTMS they do not). The Mac and the treadmill must be on the same network, and macOS asks once for Local Network access. Every frame appears as hex in the Log tab.")
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox("1. Find and connect") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Button(dircon.browsing ? "Stop searching" : "Search the network") {
                                dircon.browsing ? dircon.stopBrowsing() : dircon.startBrowsing()
                            }
                            if dircon.browsing { ProgressView().controlSize(.small) }
                            Text(dircon.browserState).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if dircon.isConnected || dircon.connecting {
                                Button("Disconnect") { dircon.disconnect() }
                            }
                        }
                        ForEach(dircon.services) { s in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.name).font(.headline)
                                    if !s.txtSummary.isEmpty {
                                        Text(s.txtSummary).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                    }
                                }
                                Spacer()
                                Button("Connect") { dircon.connect(s) }
                                    .disabled(dircon.connecting || dircon.isConnected)
                            }
                            Divider()
                        }
                        HStack {
                            Text("or by address").foregroundStyle(.secondary)
                            TextField("IP address or host name", text: $host).frame(width: 190)
                            TextField("port", text: $port).frame(width: 60)
                            Button("Connect") { dircon.connect(host: host, port: UInt16(port) ?? Dircon.defaultPort) }
                                .disabled(dircon.connecting || dircon.isConnected)
                        }
                        Text(dircon.connectedName.map { "Connected: \($0)" } ?? (dircon.connecting ? "Connecting…" : "Not connected"))
                            .font(.title3.bold())
                        Text("Frames sent \(dircon.framesSent), received \(dircon.framesReceived). Control \(dircon.controlGranted ? "granted" : "not granted").")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if dircon.isConnected {
                    GroupBox("Treadmill Data (2ACD)") {
                        Text(dircon.latest?.text ?? "No packet yet.")
                            .font(.system(.callout, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }

                    GroupBox("2. Control (the belt MOVES)") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Order: request control, Start, then a speed. Stand on the side rails and keep the safety key within reach.")
                                .font(.callout).foregroundStyle(.orange)
                            HStack {
                                Button("Request control") { dircon.requestControl() }
                                Button("Start") { dircon.start() }
                                Button("Pause") { dircon.pause() }
                                Button("Stop") { dircon.stop() }
                                Button("Speed 0") { dircon.setTargetSpeed(0) }
                                Button("STOP") { dircon.emergencyStop() }
                                    .tint(.red)
                                    .keyboardShortcut(.escape, modifiers: [])
                            }
                            HStack(spacing: 8) {
                                Text("Target speed (km/h)").frame(width: 150, alignment: .leading)
                                Button("−") { nudge(&speedText, by: -0.5) }
                                TextField("km/h", text: $speedText).frame(width: 60)
                                Button("+") { nudge(&speedText, by: 0.5) }
                                Button("Set speed") { if let v = number(speedText) { dircon.setTargetSpeed(v) } }
                                Text(dircon.speedRangeKmh.map { "range \(g($0.lowerBound))…\(g($0.upperBound)) km/h" } ?? "range not read")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            HStack(spacing: 8) {
                                Text("Target incline (%)").frame(width: 150, alignment: .leading)
                                Button("−") { nudge(&inclineText, by: -0.5) }
                                TextField("%", text: $inclineText).frame(width: 60)
                                Button("+") { nudge(&inclineText, by: 0.5) }
                                Button("Set incline") { if let v = number(inclineText) { dircon.setTargetInclination(v) } }
                                Text(dircon.inclineRangePercent.map { "range \(g($0.lowerBound))…\(g($0.upperBound)) %" } ?? "range not read")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Text("Escape = STOP. Each command, the answer to the write and the control point response appear in the Log tab.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    GroupBox("3. Start and stop test (does Start and Stop work over DIRCON?)") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("The belt MOVES. Requests control, sends Start and watches the speed for 12 s, sets 3 km/h and watches for 15 s, sends Stop and watches for 12 s. The verdict says whether Start alone moved the belt, whether only a target speed did, and whether Stop brought it to a halt. Takes about 1 minute. Escape or Cancel stops it.")
                                .font(.callout)
                            HStack {
                                Button("Run start and stop test") { confirmStart() }
                                    .disabled(dircon.testRunning)
                                if dircon.testRunning { ProgressView().controlSize(.small) }
                                Text(dircon.testStatus.isEmpty ? "No test running." : dircon.testStatus)
                                Spacer()
                                if dircon.testRunning {
                                    Button("Cancel") { dircon.cancelTest() }
                                    Button("STOP BELT") { dircon.emergencyStop() }.tint(.red)
                                }
                            }
                            if !dircon.testResults.isEmpty {
                                Text(dircon.testResults.joined(separator: "\n"))
                                    .font(.system(.callout, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    GroupBox("GATT table over DIRCON") {
                        VStack(alignment: .leading, spacing: 4) {
                            if dircon.table.isEmpty {
                                Text("Not discovered, or the answer could not be parsed (see the Log tab; the FTMS control still works).")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(dircon.table) { item in
                                Text("\(item.service)  \(item.uuid)  [\(Dircon.propertiesText(item.properties))]")
                                    .font(.system(.callout, design: .monospaced))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    GroupBox("Raw frame (hex, header included)") {
                        HStack {
                            TextField("01 04 05 00 00 11 …", text: $rawHex).font(.system(.body, design: .monospaced))
                            Button("Send") { dircon.sendRaw(hex: rawHex) }
                        }
                    }
                }

                GroupBox("Report") {
                    HStack {
                        Button("Copy DIRCON report") { Exporter.copy(dircon.makeReport()) }
                        Button("Save DIRCON report…") { Exporter.save(dircon.makeReport(), suggestedName: "dircon-report.md") }
                        Text("Paste it into the chat to continue the work.").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
    }
}
