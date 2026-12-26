// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI

/// The count-in before a workout: 5, 4, 3, 2, 1, GO over the ride screen, with the state of the machine and the sensors,
/// which connect while it counts.
struct CountdownOverlay: View {
    let number: Int                 // 5 to 1, 0 = GO
    let title: String
    let lines: [RideSession.ConnectionLine]
    let skip: () -> Void
    let cancel: () -> Void

    var body: some View {
        GeometryReader { geo in
            let numberSize = min(170, max(60, geo.size.height * 0.32))
            ZStack {
                Rectangle().fill(.ultraThickMaterial).ignoresSafeArea()
                VStack(spacing: 14) {
                    Text(title).font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(number == 0 ? "GO" : "\(number)")
                        .font(.system(size: numberSize, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(number == 0 ? Color.green : Color.primary)
                        .contentTransition(.numericText(countsDown: true))
                        .accessibilityLabel(number == 0 ? "Go" : "Starting in \(number)")
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(lines) { line in
                            Label(line.text, systemImage: line.ok ? "checkmark.circle.fill" : "antenna.radiowaves.left.and.right")
                                .font(.callout)
                                .foregroundStyle(line.ok ? Color.green : Color.secondary)
                        }
                    }
                    if number > 0 {
                        HStack(spacing: 14) {
                            Button("Cancel", role: .cancel, action: cancel).buttonStyle(.bordered)
                            Button("Start now", action: skip).buttonStyle(.borderedProminent)
                        }
                        .controlSize(.large)
                    }
                }
                .padding()
                .animation(.snappy, value: number)
            }
        }
    }
}
