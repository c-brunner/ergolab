// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import SwiftData
import ErgoLabKit
import UniformTypeIdentifiers

struct ImportedRide: Identifiable {
    let id = UUID()
    let activity: ActivityData
    let suggestedTitle: String
}

/// Preview of a ride turned into a workout: name, how detailed the steps should be, the resulting chart.
struct RideImportView: View {
    let ride: ImportedRide
    let ftp: Int
    let thresholdSpeedKmh: Double
    let onAdd: (String, [Segment], Sport) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var detail = RideToWorkout.Detail.normal

    init(ride: ImportedRide, ftp: Int, thresholdSpeedKmh: Double, onAdd: @escaping (String, [Segment], Sport) -> Void) {
        self.ride = ride; self.ftp = ftp; self.thresholdSpeedKmh = thresholdSpeedKmh; self.onAdd = onAdd
        let fallback = ride.activity.isRun ? "Imported run" : "Imported ride"
        _title = State(initialValue: ride.suggestedTitle.isEmpty ? fallback : ride.suggestedTitle)
    }

    private var sport: Sport { ride.activity.isRun ? .running : .cycling }

    var body: some View {
        let result = Result {
            sport == .running
                ? try RideToWorkout.runSegments(perSecond: ride.activity.runPerSecond(), thresholdSpeedKmh: thresholdSpeedKmh, detail: detail,
                                              inclineRange: TreadmillLimits.current.inclineRange())
                : try RideToWorkout.segments(power: ride.activity.powerPerSecond(), ftp: ftp, detail: detail)
        }
        let segments = (try? result.get()) ?? []
        NavigationStack {
            Form {
                Section("Name") { TextField("Name", text: $title) }
                Section {
                    Picker("Steps", selection: $detail) {
                        ForEach(RideToWorkout.Detail.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                } footer: {
                    if sport == .running {
                        let pace = RunMath.pace(speedKmh: thresholdSpeedKmh) ?? "–"
                        Text("The run's speed becomes steps in % of your threshold speed (now \(pace) /km), and the climbs and descents in the recording become the treadmill incline.\(ride.activity.hasAltitude ? "" : " This file has no altitude, so every step is level.")")
                    } else {
                        Text("The ride's power becomes steps in % of FTP, so the workout follows your FTP (now \(ftp) W).")
                    }
                }
                Section("Preview") {
                    if case .failure(let e) = result {
                        Text(e.localizedDescription).foregroundStyle(.secondary)
                    } else {
                        let w = Workout(id: "preview", title: title, summary: "", goal: .endurance,
                                        difficulty: WorkoutValidation.suggestedDifficulty(segments), segments: segments, sport: sport)
                        WorkoutProfileView(workout: w, showsIncline: w.showsIncline).frame(height: 120)
                        LabeledContent("Duration", value: formatDuration(w.totalDuration))
                        LabeledContent("Steps", value: "\(segments.count)")
                        if sport == .running {
                            let up = RunMath.ascent(segments: segments, thresholdSpeedKmh: thresholdSpeedKmh)
                            LabeledContent("Elevation gain", value: String(format: "%.0f m", up))
                        }
                    }
                }
            }
            .navigationTitle("Import ride")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        onAdd(title.trimmingCharacters(in: .whitespaces), segments, sport)
                        dismiss()
                    }
                    .disabled(segments.isEmpty || title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
