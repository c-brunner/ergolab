// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import SwiftData
import Charts
import ErgoLabKit

struct ReportsView: View {
    @Environment(\.modelContext) private var context
    @Environment(CloudSync.self) private var cloud
    @Query(sort: \RideRecord.start, order: .reverse) private var rides: [RideRecord]
    @State private var period: ReportPeriod = .week
    @State private var metric: Metric = .duration

    enum Metric: String, CaseIterable, Identifiable {
        case duration = "Time", distance = "Distance", calories = "Calories", tss = "Training load"
        var id: String { rawValue }

        var unit: String {
            switch self {
            case .duration: "min"
            case .distance: "km"
            case .calories: "kcal"
            case .tss: "load"
            }
        }

        func value(_ b: ReportBucket) -> Double {
            switch self {
            case .duration: b.duration / 60
            case .distance: b.distanceMeters / 1000
            case .calories: Double(b.calories)
            case .tss: b.tss
            }
        }
    }

    var body: some View {
        let buckets = Reports.recentBuckets(rides.map(\.stats), period: period)

        NavigationStack {
            List {
                Section {
                    Picker("Period", selection: $period) {
                        ForEach(ReportPeriod.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    Picker("Metric", selection: $metric) {
                        ForEach(Metric.allCases) { Text($0.rawValue).tag($0) }
                    }

                    Chart(buckets) { b in
                        BarMark(x: .value("Period", b.start, unit: period.component),
                                y: .value(metric.unit, metric.value(b)))
                        .foregroundStyle(Color.accent)
                    }
                    .chartYAxisLabel(metric.unit)
                    .frame(height: 220)
                }

                Section("Totals in range") {
                    LabeledContent("Rides", value: "\(buckets.reduce(0) { $0 + $1.rides })")
                    LabeledContent("Time", value: formatDuration(buckets.reduce(0) { $0 + $1.duration }))
                    LabeledContent("Distance", value: String(format: "%.1f km", buckets.reduce(0) { $0 + $1.distanceMeters } / 1000))
                    LabeledContent("Calories", value: "\(buckets.reduce(0) { $0 + $1.calories }) kcal")
                    LabeledContent("Training load", value: String(format: "%.0f", buckets.reduce(0) { $0 + $1.tss }))
                }

                Section("Rides") {
                    if rides.isEmpty {
                        ContentUnavailableView("No rides yet", systemImage: "bicycle",
                                               description: Text("Finish a workout and it shows up here."))
                    }
                    ForEach(rides, id: \.persistentModelID) { r in
                        NavigationLink {
                            RideDetailView(ride: r)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.workoutTitle).font(.headline)
                                Text("\(r.start.formatted(date: .abbreviated, time: .shortened)) · \(formatDuration(r.duration))"
                                     + (r.avgPower.map { " · \($0) W" } ?? ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in                       // swipe to delete a ride
                        for i in offsets { context.delete(rides[i]) }
                        context.saveLogged()
                        cloud.requestSync(force: true)
                        context.saveLogged()
                    }
                }
            }
            .navigationTitle("Reports")
            .toolbar { if !rides.isEmpty { EditButton() } }
        }
    }
}
