// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Picks the workout to suggest on the home screen from recent training. Pure and deterministic.
public enum WorkoutRecommender {
    public struct RecentRide: Sendable {
        public var start: Date
        public var duration: TimeInterval
        public var tss: Double?
        public var workoutTitle: String

        public init(start: Date, duration: TimeInterval, tss: Double? = nil, workoutTitle: String) {
            self.start = start; self.duration = duration; self.tss = tss; self.workoutTitle = workoutTitle
        }
    }

    public struct Suggestion: Equatable, Sendable {
        public var workout: Workout
        public var reason: String
    }

    /// - A hard or long ride in the last 24 h → an easy recovery spin.
    /// - Nothing in the last 3 days (or no rides at all) → a short, easy way back in.
    /// - Otherwise → a moderate-to-hard workout that was not ridden most recently, rotating goals
    ///   so the week mixes endurance, strength and fat burning.
    public static func suggest(rides: [RecentRide], now: Date = Date(),
                               catalog: [Workout] = BuiltInWorkouts.all) -> Suggestion? {
        guard !catalog.isEmpty else { return nil }
        let sorted = rides.sorted { $0.start > $1.start }
        let last = sorted.first
        let hoursSince = last.map { now.timeIntervalSince($0.start) / 3600 }

        func easiest(_ pool: [Workout], maxMinutes: Double? = nil) -> Workout? {
            pool.filter { maxMinutes == nil || $0.totalDuration <= maxMinutes! * 60 }
                .sorted { ($0.difficulty, $0.totalDuration, $0.id) < ($1.difficulty, $1.totalDuration, $1.id) }
                .first
        }

        if let last, let hours = hoursSince, hours < 24,
           (last.tss ?? 0) >= 60 || last.duration >= 3600 {
            if let w = easiest(catalog.filter { $0.difficulty <= 2 }, maxMinutes: 35) {
                return Suggestion(workout: w, reason: "Recovery after your hard ride yesterday.")
            }
        }

        if hoursSince == nil || hoursSince! >= 72 {
            if let w = easiest(catalog.filter { $0.difficulty <= 2 }, maxMinutes: 20) ?? easiest(catalog) {
                return Suggestion(workout: w, reason: last == nil ? "A short, easy first ride."
                                                                  : "A gentle way back in.")
            }
        }

        // Rotate the category: pick the one least recently ridden among those that have a moderate-to-hard
        // workout of up to 45 minutes.
        func suitable(_ goal: WorkoutGoal) -> [Workout] {
            catalog.filter { $0.goal == goal && (3...4).contains($0.difficulty) && $0.totalDuration <= 45 * 60 }
        }
        let order: [WorkoutGoal] = [.endurance, .threshold, .climbing, .hiit, .strength, .fatBurning, .cadence]
        func lastRide(of goal: WorkoutGoal) -> Date {
            let titles = Set(catalog.filter { $0.goal == goal }.map(\.title))
            return sorted.first { titles.contains($0.workoutTitle) }?.start ?? .distantPast
        }
        let candidates = order.filter { !suitable($0).isEmpty }
        guard let goal = candidates.min(by: { (lastRide(of: $0), order.firstIndex(of: $0)!) < (lastRide(of: $1), order.firstIndex(of: $1)!) })
        else { return catalog.first.map { Suggestion(workout: $0, reason: "A good place to start.") } }
        let pool = suitable(goal)
        let pick = pool.first { $0.title != last?.workoutTitle } ?? pool[0]
        return Suggestion(workout: pick, reason: "Keeps your \(goal.title.lowercased()) training balanced.")
    }
}
