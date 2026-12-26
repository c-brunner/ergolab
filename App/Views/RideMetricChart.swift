// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import Charts
import ErgoLabKit

extension ChartMetric {
    /// The line colour; the plan is drawn as bars in the colour of their zone (grey where the zone is unknown).
    var color: Color {
        switch self {
        case .power:     return Color.accent
        case .speed:     return .green
        case .incline:   return .orange
        case .cadence:   return .purple
        case .heartRate: return .red
        case .planned:   return .gray
        }
    }
}

/// The chart of a saved ride. Every metric the ride has data for gets a button; the ones switched on are drawn
/// together, each on its own scale (a plan shares the scale of what was achieved, so the two can be compared). Touch
/// and drag on the chart to read the values at that moment; without a touch the readout shows the averages.
/// The choice is remembered per sport. The expand button opens the same chart full screen (turn the phone for more width).
struct RideMetricChart: View {
    let samples: [RideSample]
    let sport: Sport
    let zoneReference: Double
    /// True in the full-screen copy: the chart takes all the height and the readout is one scrolling row.
    var isFullScreen = false
    private let available: [ChartMetric]
    private let series: [ChartMetric: MetricSeries]
    private let defaults: Set<ChartMetric>
    private let plannedBars: [PlannedBar]
    @AppStorage private var stored: String
    @State private var selectedMinute: Double?
    @State private var showsFullScreen = false

    /// `zoneReference`: the FTP (W) of a bike ride or the threshold speed (km/h) of a run at the time of the ride; it gives the
    /// planned bars their zone colours.
    init(samples: [RideSample], sport: Sport, zoneReference: Double = 0, isFullScreen: Bool = false) {
        self.samples = samples
        self.sport = sport
        self.zoneReference = zoneReference
        self.isFullScreen = isFullScreen
        let available = RideChartData.availableMetrics(samples: samples, sport: sport)
        self.available = available
        self.series = Dictionary(uniqueKeysWithValues: available.map {
            ($0, RideChartData.series(samples: samples, metric: $0, sport: sport))
        })
        self.defaults = RideChartData.defaultMetrics(available: available, sport: sport)
        self.plannedBars = available.contains(.planned)
            ? RideChartData.plannedBars(samples: samples, sport: sport, zoneReference: zoneReference) : []
        _stored = AppStorage(wrappedValue: "", SettingsKey.chartMetrics(sport))
    }

    /// The switched-on metrics: the saved choice (`stored`, empty until the rider chooses) or the defaults.
    private var enabled: Set<ChartMetric> {
        guard !stored.isEmpty else { return defaults }
        let names = stored.dropFirst(4).split(separator: ",")                 // "set:power,planned"
        return Set(names.compactMap { ChartMetric(rawValue: String($0)) }).intersection(available)
    }

    private func toggle(_ metric: ChartMetric) {
        var now = enabled
        if now.contains(metric) { now.remove(metric) } else { now.insert(metric) }
        stored = "set:" + available.filter(now.contains).map(\.rawValue).joined(separator: ",")
    }

    private var visible: [MetricSeries] { available.filter(enabled.contains).compactMap { series[$0] } }

    var body: some View {
        if available.isEmpty {
            Text("No data was recorded for this ride.").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 8) {
                    buttons
                    if !isFullScreen {
                        Button { showsFullScreen = true } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .padding(8)
                                .background(Circle().fill(Color.secondary.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Full screen")
                    }
                }
                chart
                readout
            }
            .padding(.vertical, 4)
            .fullScreenCover(isPresented: $showsFullScreen) {
                NavigationStack {
                    RideMetricChart(samples: samples, sport: sport, zoneReference: zoneReference, isFullScreen: true)
                        .padding(.horizontal)
                        .padding(.bottom, 8)
                        .navigationTitle("Ride chart")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("Done") { showsFullScreen = false } }
                        }
                }
            }
        }
    }

    private var buttons: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(available) { metric in
                    let on = enabled.contains(metric)
                    Button { toggle(metric) } label: {
                        HStack(spacing: 6) {
                            Circle().fill(metric.color).frame(width: 8, height: 8).opacity(on ? 1 : 0.4)
                            Text(metric.title(sport: sport)).font(.subheadline.weight(on ? .semibold : .regular))
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Capsule().fill(on ? metric.color.opacity(0.18) : Color.secondary.opacity(0.10)))
                        .overlay(Capsule().stroke(on ? metric.color : .clear, lineWidth: 1.5))
                        .foregroundStyle(on ? Color.primary : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }

    /// The plan first, as bars in the colours of the zones like on the ride screen, so the lines lie on top of it.
    @ChartContentBuilder private var plannedMarks: some ChartContent {
        if let planned = visible.first(where: { $0.metric == .planned }) {
            ForEach(plannedBars) { bar in
                RectangleMark(xStart: .value("From", bar.startMinute), xEnd: .value("To", bar.endMinute),
                              yStart: .value("Base", 0.0), yEnd: .value("Planned", planned.normalised(bar.value)))
                    .foregroundStyle(barColor(bar))
            }
        }
    }

    private func barColor(_ bar: PlannedBar) -> Color {
        (bar.zone?.color ?? Color.gray).opacity(0.7)
    }

    @ChartContentBuilder private var lineMarks: some ChartContent {
        ForEach(visible.filter { $0.metric != .planned }) { s in
            ForEach(Array(s.segments.enumerated()), id: \.offset) { index, run in
                ForEach(run, id: \.self) { p in
                    LineMark(x: .value("Minutes", p.minute), y: .value("Value", s.normalised(p.value)),
                             series: .value("Metric", "\(s.metric.id)-\(index)"))
                        .foregroundStyle(s.metric.color)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
            }
        }
    }

    private var chart: some View {
        Chart {
            plannedMarks
            lineMarks
            if let selectedMinute {
                RuleMark(x: .value("Minutes", selectedMinute)).foregroundStyle(.secondary.opacity(0.6))
            }
        }
        .chartXSelection(value: $selectedMinute)
        .chartYScale(domain: 0...1)
        .chartYAxis { AxisMarks(values: [0, 0.5, 1]) { _ in AxisGridLine() } }       // every metric has its own scale: no numbers
        .chartXAxisLabel("minutes")
        .frame(minHeight: isFullScreen ? 0 : 220, maxHeight: isFullScreen ? .infinity : 220)
        .overlay {
            if visible.isEmpty { Text("Switch on a metric to see it.").font(.footnote).foregroundStyle(.secondary) }
        }
    }

    /// The value of each switched-on metric at the touched moment, or its average when nothing is touched.
    @ViewBuilder private var readout: some View {
        if isFullScreen {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    if !visible.isEmpty {
                        Text(selectedMinute.map { "At \(Self.clock($0))" } ?? "Average")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(visible) { s in
                        HStack(spacing: 6) {
                            Circle().fill(s.metric.color).frame(width: 8, height: 8)
                            Text(s.metric.title(sport: sport))
                            Text(valueText(s)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                    }
                }
            }
        } else {
            listReadout
        }
    }

    private var listReadout: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !visible.isEmpty {
                Text(selectedMinute.map { "At \(Self.clock($0))" } ?? "Average")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(visible) { s in
                HStack {
                    Circle().fill(s.metric.color).frame(width: 8, height: 8)
                    Text(s.metric.title(sport: sport))
                    Spacer()
                    Text(valueText(s)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }
        }
    }

    private func valueText(_ s: MetricSeries) -> String {
        let value = selectedMinute.map { s.value(atMinute: $0) } ?? s.average
        return value.map { RideChartData.formatted($0, metric: s.metric, sport: sport) } ?? "-"
    }

    private static func clock(_ minutes: Double) -> String {
        let seconds = Int((minutes * 60).rounded())
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
