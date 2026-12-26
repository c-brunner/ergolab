// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import ErgoLabKit

/// The segment list of the workout detail screen. Each segment is a numbered row: the first line names its
/// intensity zone, the second one shows duration, power (pace on the treadmill), incline and cadence, each with
/// its own icon and drawn in the zone's colour. Incline and cadence only appear for segments that have them.
struct SegmentTableView: View {
    let entries: [SegmentTableEntry]
    /// Runs show a pace instead of watts.
    let running: Bool

    var body: some View {
        EntryList(entries: entries, running: running)
            .padding(.horizontal, 14).padding(.vertical, 4)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Segments and loops one below the other; a loop draws its own entries the same way, indented.
private struct EntryList: View {
    let entries: [SegmentTableEntry]
    let running: Bool

    var body: some View {
        LazyVStack(spacing: 0) {                 // a course has hundreds of rows
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { Divider() }
                switch entry {
                case .segment(let row):
                    SegmentRow(row: row, running: running)
                case .loop(_, let count, let totalDuration, let inner):
                    LoopBlock(count: count, totalDuration: totalDuration, entries: inner, running: running)
                }
            }
        }
    }
}

/// "Repeat 5 ×" with the time of all repeats, and the loop's entries behind an accent bar.
private struct LoopBlock: View {
    let count: Int
    let totalDuration: String
    let entries: [SegmentTableEntry]
    let running: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "repeat").imageScale(.small)
                Text("Repeat \(count) ×").font(.subheadline.weight(.semibold))
                Text("· \(totalDuration) in total").font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.accentColor)
            .padding(.top, 10).padding(.bottom, 2)
            .accessibilityElement(children: .combine)
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(Color.accentColor.opacity(0.6)).frame(width: 3)
                EntryList(entries: entries, running: running)
            }
            .padding(.bottom, 4)
        }
    }
}

private struct SegmentRow: View {
    let row: SegmentTableRow
    let running: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Text("\(row.number)")
                .font(.footnote.weight(.semibold)).monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(row.zone.label).font(.body)
                HStack(spacing: 6) {
                    metric("clock", row.duration)
                    if let incline = row.incline { dot; metric("arrow.up.right", incline) }
                    dot
                    metric(running ? "speedometer" : "bolt.fill", row.power)
                    if let cadence = row.cadence { dot; metric("arrow.triangle.2.circlepath", cadence) }
                }
                .font(.subheadline.weight(.medium)).monospacedDigit()
                .foregroundStyle(row.zone.color)
                .lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var dot: some View { Text("·").foregroundStyle(.secondary) }

    private func metric(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 4) { Image(systemName: symbol).imageScale(.small); Text(text) }
    }

    private var accessibilityText: String {
        var parts = ["Segment \(row.number)", row.zone.label, row.duration, row.power]
        if let incline = row.incline { parts.append("incline \(incline)") }
        if let cadence = row.cadence { parts.append("cadence \(cadence)") }
        return parts.joined(separator: ", ")
    }
}
