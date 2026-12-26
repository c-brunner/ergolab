// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import ErgoLabKit

/// Greeting plus this week's progress against the rider's goal.
struct HomeHeader: View {
    let name: String
    let progress: WeeklyProgress
    var streak = 0
    var onEditGoal: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Greeting.text(hour: Calendar.current.component(.hour, from: Date()), name: name))
                    .font(.title2.bold())
                Text(progress.summary).font(.subheadline).foregroundStyle(.secondary)
                if streak > 0 {
                    Label("\(streak)-week streak", systemImage: "flame.fill")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                        .padding(.top, 2)
                }
            }

            HStack(spacing: 24) {
                GoalRing(fraction: progress.minutesFraction, title: "Minutes",
                         value: "\(Int(progress.minutes.rounded()))", target: "\(progress.goal.minutes)")
                GoalRing(fraction: progress.ridesFraction, title: "Rides",
                         value: "\(progress.rides)", target: "\(progress.goal.rides)")
                Spacer(minLength: 0)
            }

            WeekDots(days: progress.daysRidden, today: progress.todayIndex)

            Button("Edit weekly goal", action: onEditGoal).font(.footnote)
        }
        .padding(.vertical, 6)
    }
}

struct GoalRing: View {
    let fraction: Double
    let title: String, value: String, target: String

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().stroke(Color.accent.opacity(0.18), lineWidth: 9)
                Circle().trim(from: 0, to: fraction)
                    .stroke(fraction >= 1 ? Color.green : Color.accent,
                            style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.6), value: fraction)
                Text("\(Int((fraction * 100).rounded()))%").font(.caption.bold()).monospacedDigit()
            }
            .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.title3.bold()).monospacedDigit()
                Text("of \(target)").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Seven dots, one per weekday of the current week: filled = ridden, ring = today.
struct WeekDots: View {
    let days: [Bool]
    let today: Int

    private var symbols: [String] {
        let cal = Calendar.current
        let s = cal.veryShortWeekdaySymbols
        return (0..<7).map { s[(cal.firstWeekday - 1 + $0) % 7] }
    }

    var body: some View {
        HStack {
            ForEach(0..<7, id: \.self) { i in
                VStack(spacing: 4) {
                    Text(symbols[i]).font(.caption2).foregroundStyle(.secondary)
                    Circle()
                        .fill(days.indices.contains(i) && days[i] ? Color.accent : Color.accent.opacity(0.15))
                        .frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(i == today ? 0.6 : 0), lineWidth: 1.5))
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Days ridden this week: \(days.filter { $0 }.count) of 7")
    }
}

struct GoalEditor: View {
    @Binding var goal: WeeklyGoal
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper(value: $goal.minutes, in: 0...1_200, step: 15) {
                        LabeledContent("Minutes per week", value: "\(goal.minutes)")
                    }
                    Stepper(value: $goal.rides, in: 0...14) {
                        LabeledContent("Rides per week", value: "\(goal.rides)")
                    }
                } footer: {
                    Text("Health guidelines suggest about 150 minutes of moderate activity per week. Set 0 to ignore a goal.")
                }
            }
            .navigationTitle("Weekly goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}
