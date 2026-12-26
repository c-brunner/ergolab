// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import ErgoLabKit

/// How the app steers the resistance to reach a workout's target power (bikes without a usable ERG mode,
/// such as the R-Q002). Applies to the next ride.
struct ResistanceSettingsView: View {
    @AppStorage(ResistanceControlSettings.storageKey) private var data = Data()

    var body: some View {
        let binding = Binding(get: { ResistanceControlSettings.decode(data) },
                              set: { data = $0.clamped.encoded() })
        Form {
            Section {
                Stepper(value: binding.maxStep, in: ResistanceControlSettings.maxStepRange) {
                    LabeledContent("Speed", value: "\(binding.wrappedValue.maxStep) levels/s")
                }
                Stepper(value: binding.hysteresis, in: ResistanceControlSettings.hysteresisRange, step: 0.1) {
                    LabeledContent("Dead zone", value: String(format: "%.1f levels", binding.wrappedValue.hysteresis))
                }
                Stepper(value: binding.minCadence, in: ResistanceControlSettings.cadenceRange, step: 5) {
                    LabeledContent("Minimum cadence", value: "\(Int(binding.wrappedValue.minCadence)) rpm")
                }
            } header: { Text("Response") } footer: {
                Text("Speed is the most levels the resistance may move per second. The dead zone ignores smaller differences so the level does not flutter. Below the minimum cadence the resistance is left alone.")
            }

            Section {
                Toggle("Learn from my ride", isOn: binding.learnsGain)
                Stepper(value: binding.initialGain, in: ResistanceControlSettings.gainRange, step: 0.005) {
                    LabeledContent("Power per level and rpm", value: String(format: "%.3f W", binding.wrappedValue.initialGain))
                }
                if binding.wrappedValue.learnsGain {
                    Stepper(value: binding.calibrateAfter, in: ResistanceControlSettings.calibrateRange) {
                        LabeledContent("Learn after", value: "\(binding.wrappedValue.calibrateAfter) s")
                    }
                }
            } header: { Text("Bike model") } footer: {
                Text("Power is about this factor × resistance level × cadence (R-Q002: 0.050). With learning on, the app corrects the factor during the ride, using power measured this many seconds after the last change.")
            }

            Section {
                Button("Reset to defaults", role: .destructive) { data = ResistanceControlSettings().encoded() }
            }
        }
        .navigationTitle("Automatic resistance")
        .navigationBarTitleDisplayMode(.inline)
    }
}
