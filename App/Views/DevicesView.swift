// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import SwiftData
import ErgoLabKit

/// The Devices tab: the default machine for cycling and for running, the machine settings that belong to each sport, the
/// connection check, and the sensors. Nothing here keeps a connection open: the app connects when a workout starts.
struct DevicesView: View {
    @Environment(MachineConnection.self) private var bike
    /// A scanned machine the rider tapped, waiting for the choice of sport.
    @State private var picking: MachineConnection.Discovered?

    var body: some View {
        NavigationStack {
            Form {
                machineSection(.cycling)
                machineSection(.running)
                findSection
                connectionSection
                Section {
                    SensorPickerView()
                } header: {
                    Text("Sensors (heart rate, power, cadence)")
                }
            }
            .navigationTitle("Devices")
            .confirmationDialog("Use \(picking?.name ?? "this machine") as the default for", isPresented: Binding(
                get: { picking != nil }, set: { if !$0 { picking = nil } }), titleVisibility: .visible, presenting: picking) { d in
                ForEach(Sport.allCases, id: \.self) { sport in
                    Button(sport.title) {
                        bike.setDefault(sport, id: d.id, name: d.name)
                        bike.stopScan()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The app connects to it when you start a workout of that sport.")
            }
        }
    }

    // MARK: Default machines

    private func machineSection(_ sport: Sport) -> some View {
        Section {
            if let machine = bike.defaultMachine(for: sport) {
                LabeledContent("Default", value: machine.name)
                Button("Connect now to check the connection") { bike.connectDefault(for: sport) }
                    .disabled(bike.state != .idle && !isFailed)
                Button("Forget this machine", role: .destructive) { bike.forgetDefault(sport) }
            } else {
                Text("No \(sport.machineName) chosen yet. Scan below and tap your \(sport.machineName).")
                    .foregroundStyle(.secondary)
            }
            if sport == .cycling {
                NavigationLink("Automatic resistance") { ResistanceSettingsView() }
                NavigationLink("Power steps") { PowerStepsView() }
                NavigationLink("Course control") { BikeControlView() }
            } else {
                NavigationLink("Speed and incline limits") { TreadmillLimitsView() }
            }
        } header: {
            Label("\(sport.title): \(sport.machineName)", systemImage: sport.symbol)
        } footer: {
            Text("Used for every \(sport.title.lowercased()) workout. Each device (iPhone, iPad) keeps its own choice.")
        }
    }

    private var isFailed: Bool {
        if case .failed = bike.state { return true }
        return false
    }

    // MARK: Finding a machine

    private var findSection: some View {
        Section {
            Button(bike.state == .scanning ? "Stop scanning" : "Scan for bikes and treadmills") {
                bike.state == .scanning ? bike.stopScan() : bike.startScan()
            }
            if !bike.isSensorScan {
                ForEach(bike.discovered) { d in
                    Button { picking = d } label: { LabeledContent(d.name, value: "\(d.rssi) dBm") }
                }
            }
        } header: {
            Text("Find a machine")
        } footer: {
            Text("Tap a machine to choose it as the default for cycling or for running. The app connects when a workout starts and lets go when it ends, so another phone or tablet can use the machine in between.")
        }
    }

    // MARK: The current connection

    @ViewBuilder private var connectionSection: some View {
        switch bike.state {
        case .connected(let name):
            Section("Connected") {
                LabeledContent("Machine", value: name)
                if bike.machineSport == .running {
                    LabeledContent("Type", value: "Treadmill")
                    if let f = bike.features {
                        LabeledContent("Target speed", value: f.targetSpeed ? "Supported" : "Not supported")
                        LabeledContent("Target incline", value: f.targetInclination ? "Supported" : "Not supported")
                    }
                    if let r = bike.speedRangeKmh {
                        LabeledContent("Speed range (reported)", value: String(format: "%.1f to %.1f km/h", r.lowerBound, r.upperBound))
                    }
                    if let r = bike.inclineRangePercent {
                        LabeledContent("Incline range (reported)", value: String(format: "%.1f to %.1f %%", r.lowerBound, r.upperBound))
                    }
                    let speed = bike.effectiveSpeedRange, incline = bike.effectiveInclineRange
                    LabeledContent("Speed limits in use", value: String(format: "%.1f to %.1f km/h", speed.lowerBound, speed.upperBound))
                    LabeledContent("Incline limits in use", value: String(format: "%.1f to %.1f %%", incline.lowerBound, incline.upperBound))
                } else {
                    LabeledContent("Type", value: bike.usesFEC ? "Tacx trainer (FE-C)" : "Bike")
                    if let f = bike.features {
                        LabeledContent("Target power (ERG)", value: f.targetPower ? "Supported" : "Not supported")
                    }
                }
                ForEach(bike.deviceInfo, id: \.label) { LabeledContent($0.label, value: $0.value) }
                NavigationLink("Diagnostics") { DiagnosticsView() }
                Button("Disconnect", role: .destructive) { bike.disconnect() }
                if !bike.workoutActive {
                    Text("A connection made here ends by itself after a few minutes.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        case .connecting(let name):
            Section("Connecting") {
                HStack {
                    ProgressView()
                    Text(bike.isWaitingForPreferred ? "Waiting for \(name)…" : "Connecting to \(name)…")
                }
                if bike.isWaitingForPreferred {
                    Text("The app connects as soon as the machine is switched on or wakes up.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("Cancel", role: .cancel) { bike.disconnect() }
            }
        case .failed(let message):
            Section { Text(message).foregroundStyle(.red).font(.footnote) }
        default:
            EmptyView()
        }
    }
}

/// Heart-rate straps, power meters and cadence sensors: remembered, connected when a workout of a chosen sport starts.
struct SensorPickerView: View {
    @Environment(MachineConnection.self) private var bike

    private func usage(_ sensor: MachineConnection.RememberedSensor) -> String {
        switch (sensor.sports.contains(.cycling), sensor.sports.contains(.running)) {
        case (true, true): "Cycling and running"
        case (true, false): "Cycling only"
        case (false, true): "Running only"
        default: "Not used"
        }
    }

    var body: some View {
        ForEach(bike.rememberedSensors) { sensor in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    if bike.isConnected(sensor) {
                        Label(sensor.name, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Label(sensor.name, systemImage: "circle.dashed")
                    }
                    Text(usage(sensor)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    ForEach(Sport.allCases, id: \.self) { sport in
                        Toggle("Use for \(sport.title.lowercased())", isOn: Binding(
                            get: { sensor.sports.contains(sport) },
                            set: { bike.setSensor(sensor.id, sport: sport, enabled: $0) }))
                    }
                    Button("Forget", role: .destructive) { bike.forgetSensor(sensor.id) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        Button(bike.isSensorScan ? "Stop scanning" : "Scan for sensors") {
            bike.isSensorScan ? bike.stopScan() : bike.startSensorScan()
        }
        if bike.isSensorScan {
            ForEach(bike.discovered) { d in
                Button {
                    bike.connectSensor(d.id)
                    bike.stopScan()
                } label: {
                    LabeledContent(d.name, value: "\(d.rssi) dBm")
                }
            }
        }
        Text("Sensors are connected when a workout starts and released when it ends. A heart-rate strap works for both sports; choose with the menu for which sport each sensor is used. A power meter or cadence sensor overrides the bike's own values.")
            .font(.footnote).foregroundStyle(.secondary)
    }
}
