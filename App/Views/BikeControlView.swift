// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import ErgoLabKit

/// How courses control a bike (target power or slope simulation) and a power adjustment for the default bike.
/// Applies to the next ride.
struct BikeControlView: View {
    @Environment(MachineConnection.self) private var bike
    @AppStorage(BikeControlSettings.storageKey) private var data = Data()

    var body: some View {
        let binding = Binding(get: { BikeControlSettings.load(from: data) },
                              set: { data = $0.normalized.encoded() })
        let settings = binding.wrappedValue
        let machine = bike.defaultMachine(for: .cycling)
        Form {
            Section {
                Picker("Courses", selection: binding.courseMode) {
                    ForEach(CourseControlMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            } footer: {
                Text("Target power: the bike holds the power the course asks for. Slope simulation: the bike makes the route's climbs and descents felt itself, as in a game, and the power is yours (the target still guides you). Automatic uses slope simulation on Tacx trainers and on machines that simulate but cannot hold a power, and target power on every other bike. A workout (not a course) always uses target power. Slope simulation on FTMS machines has not been tried on a real bike yet.")
            }
            if let machine {
                Section {
                    Stepper(value: Binding(get: { settings.percent(forMachine: machine.id.uuidString) },
                                           set: { var s = settings; s.setPercent($0, forMachine: machine.id.uuidString); binding.wrappedValue = s }),
                            in: BikeControlSettings.percentRange) {
                        LabeledContent("Target power", value: "\(settings.percent(forMachine: machine.id.uuidString)) %")
                    }
                } header: {
                    Text("Power adjustment for \(machine.name)")
                } footer: {
                    Text("Sent power = the workout's target × this percentage. Lower it if this machine shows more power than your own power meter, raise it if less. It does not apply to slope simulation or to bikes steered by resistance level.")
                }
            }
        }
        .navigationTitle("Course control")
        .navigationBarTitleDisplayMode(.inline)
    }
}
