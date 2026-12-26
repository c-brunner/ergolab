// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI

/// What the app sent to the bike and what came back. Share it to get a bike's behaviour analysed.
struct DiagnosticsView: View {
    @Environment(MachineConnection.self) private var bike

    var body: some View {
        let text = bike.diagnostics.joined(separator: "\n")
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Button(bike.isCalibrating ? "Calibrating..." : "Calibrate resistance control") { bike.calibrateResistance() }
                    .buttonStyle(.borderedProminent)
                    .disabled(bike.isCalibrating)
                Text(bike.calibrationStatus ?? "If the resistance jumps to the maximum, connect to the bike and run this once (about a minute). The app tries every way of writing the value and keeps the one the bike follows.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("Writing: \(bike.resistanceEncoding.label)").font(.footnote)
            }
            .padding([.horizontal, .top])
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(text.isEmpty ? "Nothing recorded yet. Connect to the bike and start a ride." : text)
                .font(.system(.caption, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .textSelection(.enabled)
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: text.isEmpty ? "No data" : text, subject: Text("ErgoLab bike diagnostics"))
            }
        }
    }
}
