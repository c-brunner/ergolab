// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import ErgoLabKit

/// The buttons of the power column on the ride screen (bikes): lowest and highest power and the step between them.
/// Applies to the next ride.
struct PowerStepsView: View {
    @AppStorage(PowerSteps.storageKey) private var data = Data()

    var body: some View {
        let binding = Binding(get: { PowerSteps.load(from: data) },
                              set: { data = $0.clamped.encoded() })
        let steps = binding.wrappedValue
        Form {
            Section {
                Stepper(value: binding.minWatts, in: PowerSteps.minRange, step: 10) {
                    LabeledContent("Lowest", value: "\(steps.minWatts) W")
                }
                Stepper(value: binding.maxWatts, in: PowerSteps.maxRange, step: 10) {
                    LabeledContent("Highest", value: "\(steps.maxWatts) W")
                }
                Stepper(value: binding.stepWatts, in: PowerSteps.stepRange, step: 5) {
                    LabeledContent("Step", value: "\(steps.stepWatts) W")
                }
            } footer: {
                Text("The power column on the ride screen has one button per step: \(steps.stops.count) buttons from \(steps.minWatts) to \(steps.stops.last ?? steps.maxWatts) W. Pressing one holds that power, also during a workout until you press Follow workout.")
            }
            Section {
                Button("Use the defaults", role: .destructive) { data = PowerSteps().encoded() }
                    .disabled(steps == PowerSteps())
            }
        }
        .navigationTitle("Power steps")
        .navigationBarTitleDisplayMode(.inline)
    }
}
