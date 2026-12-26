// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import Charts
import ErgoLabKit

// MARK: - Shared pieces

func formatDuration(_ seconds: TimeInterval) -> String {
    let s = Int(seconds.rounded())
    return s >= 3600
        ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        : String(format: "%d:%02d", s / 60, s % 60)
}

/// The ride's numbers. `analysis` is the samples worked out once by the screen (nil while it is still loading); the
/// numbers that come from the samples appear when it is there.
struct RideStatsList: View {
    let ride: RideRecord
    let analysis: RideAnalysis?

    var body: some View {
        if let execution = analysis?.execution {
            Section {
                LabeledContent("Execution score") {
                    Text("\(execution.score) / 100 · \(execution.label)").bold().monospacedDigit()
                }
                LabeledContent("Time within ±5 %", value: String(format: "%.0f %%", execution.withinToleranceShare * 100))
                LabeledContent("Average deviation", value: String(format: "%+.1f %%", execution.averageDeviationPercent))
            } header: { Text("Execution") } footer: {
                Text(ride.sport == .running
                     ? "How closely the belt speed followed the workout's targets over \(formatDuration(Double(execution.scoredSeconds))). Positive deviation means faster than the target. The first seconds of each segment are not counted, and a speed you picked yourself counts as a deviation."
                     : "How closely your power matched the workout's targets over \(formatDuration(Double(execution.scoredSeconds))). Positive deviation means above the target. The first seconds of each segment are not counted, and a power you picked yourself counts as a deviation.")
            }
        }
        Section("Summary") {
            LabeledContent("Duration", value: formatDuration(ride.duration))
            LabeledContent("Distance", value: String(format: "%.2f km", ride.distanceMeters / 1000))
            LabeledContent("Calories", value: "\(ride.calories) kcal")
            if ride.duration > 0 {
                let kmh = ride.distanceMeters / 1000 / (ride.duration / 3600)
                LabeledContent("Average speed", value: String(format: "%.1f km/h", kmh))
                if let top = analysis?.maxSpeedKmh { LabeledContent("Max speed", value: String(format: "%.1f km/h", top)) }
            }
            if ride.sport == .running, ride.duration > 0 {
                let kmh = ride.distanceMeters / 1000 / (ride.duration / 3600)
                if let pace = RunMath.pace(speedKmh: kmh) { LabeledContent("Average pace", value: "\(pace) min/km") }
                if let analysis {
                    if analysis.ascent >= 1 { LabeledContent("Elevation gain", value: String(format: "%.0f m", analysis.ascent)) }
                    if analysis.descent >= 1 { LabeledContent("Elevation loss", value: String(format: "%.0f m", analysis.descent)) }
                    if let incline = analysis.averageIncline { LabeledContent("Average incline", value: String(format: "%.1f %%", incline)) }
                }
            }
            if let p = ride.avgPower { LabeledContent("Average power", value: "\(p) W") }
            if let p = ride.normalizedPower { LabeledContent("Weighted average power", value: "\(p) W") }
            if let p = ride.maxPower { LabeledContent("Max power", value: "\(p) W") }
            if let c = ride.avgCadence { LabeledContent("Average cadence", value: "\(c) rpm") }
            if let h = ride.avgHeartRate { LabeledContent("Average heart rate", value: "\(h) bpm") }
            if let t = ride.tss { LabeledContent("Training load", value: String(format: "%.0f", t)) }
        }
    }
}

/// Export FIT (to other training apps and Files) and Apple Health.
struct RideActionsSection: View {
    let ride: RideRecord
    @State private var fitURL: URL?
    @State private var healthMessage: String?
    @State private var savingToHealth = false

    var body: some View {
        Section("Share & sync") {
            if let fitURL {
                ShareLink(item: fitURL) { Label("Export FIT file", systemImage: "square.and.arrow.up") }
            } else {
                ProgressView()
            }
            Button {
                savingToHealth = true
                let recording = ride.recording      // a plain value: the model itself must not leave the main actor
                Task {
                    do {
                        try await HealthExporter.save(recording)
                        healthMessage = "Saved to Apple Health."
                    } catch {
                        healthMessage = error.localizedDescription
                    }
                    savingToHealth = false
                }
            } label: {
                Label("Save to Apple Health", systemImage: "heart.text.square")
            }
            .disabled(savingToHealth || !HealthExporter.isAvailable)
            if let healthMessage { Text(healthMessage).font(.footnote).foregroundStyle(.secondary) }
        }
        .task { fitURL = ride.makeFitFile() }
    }
}

/// The charts of a saved ride, from the analysis the screen loads once (a spinner until it is there).
struct RideChartSections: View {
    let ride: RideRecord
    let analysis: RideAnalysis?

    /// Decodes and analyses the stored samples off the main thread.
    static func analyse(_ ride: RideRecord) async -> RideAnalysis {
        let data = ride.samplesData
        let sport = ride.sport
        return await Task.detached(priority: .userInitiated) { RideAnalysis.decode(data, sport: sport) }.value
    }

    var body: some View {
        if let analysis {
            Section {
                RideMetricChart(samples: analysis.samples, sport: analysis.sport,
                                zoneReference: analysis.sport == .running ? ride.thresholdSpeedAtRide : Double(ride.ftpAtRide))
            }
        } else {
            Section { ProgressView().frame(maxWidth: .infinity, minHeight: 180) }
        }
    }
}

// MARK: - After a ride

struct RideSummaryView: View {
    let finished: FinishedRide
    var onDone: () -> Void
    @Environment(ProfileStore.self) private var store
    /// The samples decoded and analysed once, off the main thread.
    @State private var analysis: RideAnalysis?

    var body: some View {
        let ride = finished.ride
        let testFTP = analysis.flatMap { FTPTest.result(workoutID: finished.workoutID, power: $0.samples.map { $0.power ?? 0 }) }
        let testThreshold = analysis.flatMap { ThresholdSpeedTest.result(workoutID: finished.workoutID, speedKmh: $0.samples.map { $0.speedKmh ?? 0 }) }
        NavigationStack {
            List {
                if finished.beltNeedsStopping {
                    Section {
                        Label("The belt is still running, slowed to its lowest speed. Press stop on the treadmill now: the app cannot stop it.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.headline).foregroundStyle(.orange)
                    }
                }
                if finished.workoutID == ThresholdSpeedTest.workoutID {
                    Section("Threshold speed test") {
                        if let speed = testThreshold {
                            LabeledContent("Estimated threshold pace", value: (RunMath.pace(speedKmh: speed) ?? "-") + " /km")
                            LabeledContent("Threshold speed", value: String(format: "%.1f km/h", speed))
                            Button("Use \(RunMath.pace(speedKmh: speed) ?? "this") /km as my threshold pace") {
                                store.update { $0.thresholdSpeedKmh = speed }
                            }
                        } else if analysis == nil {
                            ProgressView()
                        } else {
                            Text("Not enough data for a result. Run the whole 30 minutes to get an estimate.")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if finished.workoutID.hasPrefix("test.") {
                    Section("FTP test") {
                        if let ftp = testFTP {
                            LabeledContent("Estimated FTP", value: "\(ftp) W")
                            Button("Use \(ftp) W as my FTP") {
                                store.update { $0.ftp = ftp }
                            }
                        } else if analysis == nil {
                            ProgressView()
                        } else {
                            Text("Not enough data for a result. Finish the test to get an estimate.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                RideChartSections(ride: ride, analysis: analysis)
                RideStatsList(ride: ride, analysis: analysis)
                RideActionsSection(ride: ride)
            }
            .task { analysis = await RideChartSections.analyse(ride) }
            .navigationTitle("Ride complete")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: onDone) } }
        }
    }
}

// MARK: - From history

struct RideDetailView: View {
    let ride: RideRecord
    @State private var analysis: RideAnalysis?

    var body: some View {
        List {
            RideChartSections(ride: ride, analysis: analysis)
            RideStatsList(ride: ride, analysis: analysis)
            RideActionsSection(ride: ride)
        }
        .task { analysis = await RideChartSections.analyse(ride) }
        .navigationTitle(ride.workoutTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}
