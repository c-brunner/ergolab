// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import SwiftData
import ErgoLabKit

/// Devices > Running > Speed and incline limits: what the app may send to the treadmill and what the
/// workout editor and the run import allow.
struct TreadmillLimitsView: View {
    @AppStorage(TreadmillLimits.storageKey) private var data = Data()

    private var limits: TreadmillLimits { TreadmillLimits.load(from: data) }

    private func change(_ edit: (inout TreadmillLimits) -> Void) {
        var l = TreadmillLimits.load(from: data)
        edit(&l)
        data = l.encoded()
    }

    private func line(_ range: ClosedRange<Double>?, unit: String) -> String {
        range.map { String(format: "%.1f to %.1f %@", $0.lowerBound, $0.upperBound, unit) } ?? "not read yet"
    }

    var body: some View {
        let speed = limits.speedRange()
        let incline = limits.inclineRange()
        Form {
            Section {
                Stepper(value: Binding(get: { speed.lowerBound },
                                       set: { v in change { l in
                                           l.speedMin = v
                                           if v > l.speedRange().upperBound { l.speedMax = v }
                                       } }),
                        in: TreadmillLimits.speedBounds, step: 0.5) {
                    Text("Slowest  \(String(format: "%.1f", speed.lowerBound)) km/h").monospacedDigit()
                }
                Stepper(value: Binding(get: { speed.upperBound },
                                       set: { v in change { l in
                                           l.speedMax = v
                                           if v < l.speedRange().lowerBound { l.speedMin = v }
                                       } }),
                        in: TreadmillLimits.speedBounds, step: 0.5) {
                    Text("Fastest  \(String(format: "%.1f", speed.upperBound)) km/h").monospacedDigit()
                }
                Stepper(value: Binding(get: { limits.speedStepWidth }, set: { v in change { $0.speedStep = v } }),
                        in: TreadmillLimits.speedStepBounds, step: 0.5) {
                    Text("Button step  \(String(format: "%.1f", limits.speedStepWidth)) km/h").monospacedDigit()
                }
            } header: { Text("Speed") } footer: {
                Text("Treadmill reports: \(line(limits.lastReportedSpeed, unit: "km/h")). The app never asks for a speed outside these limits. The button step is the distance between the buttons of the speed column on the ride screen (next ride).")
            }
            Section {
                Stepper(value: Binding(get: { incline.lowerBound },
                                       set: { v in change { l in
                                           l.inclineMin = v
                                           if v > l.inclineRange().upperBound { l.inclineMax = v }
                                       } }),
                        in: TreadmillLimits.inclineBounds, step: 0.5) {
                    Text("Lowest (decline)  \(String(format: "%.1f", incline.lowerBound)) %").monospacedDigit()
                }
                Stepper(value: Binding(get: { incline.upperBound },
                                       set: { v in change { l in
                                           l.inclineMax = v
                                           if v < l.inclineRange().lowerBound { l.inclineMin = v }
                                       } }),
                        in: TreadmillLimits.inclineBounds, step: 0.5) {
                    Text("Highest  \(String(format: "%.1f", incline.upperBound)) %").monospacedDigit()
                }
                Stepper(value: Binding(get: { limits.inclineStepWidth }, set: { v in change { $0.inclineStep = v } }),
                        in: TreadmillLimits.inclineStepBounds, step: 0.5) {
                    Text("Button step  \(String(format: "%.1f", limits.inclineStepWidth)) %").monospacedDigit()
                }
            } header: { Text("Incline") } footer: {
                Text("Treadmill reports: \(line(limits.lastReportedIncline, unit: "%")). The workout editor's incline stepper and the run import use these limits too. The button step is the distance between the buttons of the incline column on the ride screen (next ride).")
            }
            Section {
                Button("Use the treadmill's values", role: .destructive) { change { $0.resetOverrides() } }
                    .disabled(!limits.hasOverrides)
            } footer: {
                Text("Without your own limits the app follows what the treadmill reports, and 0 to 20 km/h and -6 to 40 % before it has been connected. NordicFTMS reports a slowest speed of 1.5 km/h although the NordicTrack X16 runs from 0, so the app treats it as 0.")
            }
        }
        .navigationTitle("Speed and incline limits")
        .navigationBarTitleDisplayMode(.inline)
    }
}
