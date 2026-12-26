// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Time-of-day greeting for the home screen.
public enum Greeting {
    public static func text(hour: Int, name: String) -> String {
        let salutation: String
        switch hour {
        case 5..<12: salutation = "Good morning"
        case 12..<18: salutation = "Good afternoon"
        default: salutation = "Good evening"
        }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? salutation : "\(salutation), \(trimmed)"
    }
}

/// What the rider wants to reach each week. Stored locally (Codable, goes into AppStorage).
public struct WeeklyGoal: Codable, Equatable, Sendable {
    public var minutes: Int
    public var rides: Int

    public init(minutes: Int = 150, rides: Int = 3) {
        self.minutes = max(minutes, 0)
        self.rides = max(rides, 0)
    }
}

/// Progress of the current calendar week against a goal.
public struct WeeklyProgress: Equatable, Sendable {
    public var minutes: Double
    public var rides: Int
    public var kilocalories: Int
    /// One flag per weekday, starting at the calendar's first weekday (Monday in Austria, Sunday in the US).
    public var daysRidden: [Bool]
    /// Index into `daysRidden` of today.
    public var todayIndex: Int
    public var goal: WeeklyGoal

    /// 0...1, capped. A goal of 0 counts as reached.
    public var minutesFraction: Double { Self.fraction(minutes, of: Double(goal.minutes)) }
    public var ridesFraction: Double { Self.fraction(Double(rides), of: Double(goal.rides)) }
    public var isReached: Bool { minutesFraction >= 1 && ridesFraction >= 1 }

    static func fraction(_ value: Double, of target: Double) -> Double {
        target <= 0 ? 1 : min(max(value / target, 0), 1)
    }

    /// What is left to do, e.g. "42 min and 1 ride to go", or a congratulation.
    public var summary: String {
        if isReached { return "Weekly goal reached. Great work!" }
        var parts: [String] = []
        let minLeft = Int((Double(goal.minutes) - minutes).rounded(.up))
        if minLeft > 0 { parts.append("\(minLeft) min") }
        let ridesLeft = goal.rides - rides
        if ridesLeft > 0 { parts.append("\(ridesLeft) \(ridesLeft == 1 ? "ride" : "rides")") }
        return parts.joined(separator: " and ") + " to go"
    }

    public static func make(rides stats: [RideStats], goal: WeeklyGoal, now: Date = Date(),
                            calendar: Calendar = .current) -> WeeklyProgress {
        let week = calendar.dateInterval(of: .weekOfYear, for: now)
            ?? DateInterval(start: calendar.startOfDay(for: now), duration: 7 * 86_400)
        let thisWeek = stats.filter { week.contains($0.start) }

        var days = [Bool](repeating: false, count: 7)
        func index(_ date: Date) -> Int {
            let d = calendar.dateComponents([.day], from: calendar.startOfDay(for: week.start),
                                            to: calendar.startOfDay(for: date)).day ?? 0
            return min(max(d, 0), 6)
        }
        for r in thisWeek { days[index(r.start)] = true }

        return WeeklyProgress(minutes: thisWeek.reduce(0) { $0 + $1.duration } / 60,
                              rides: thisWeek.count,
                              kilocalories: thisWeek.reduce(0) { $0 + $1.calories },
                              daysRidden: days, todayIndex: index(now), goal: goal)
    }
}

/// Consecutive calendar weeks in which the weekly goal was reached.
public enum WeeklyStreak {
    /// The current week counts once its goal is reached; while it is still in progress it neither adds
    /// to the streak nor breaks it. A week without any ride never counts, even if the goal is 0.
    public static func count(rides stats: [RideStats], goal: WeeklyGoal, now: Date = Date(),
                             calendar: Calendar = .current) -> Int {
        func reached(weeksAgo: Int) -> Bool {
            guard let date = calendar.date(byAdding: .weekOfYear, value: -weeksAgo, to: now) else { return false }
            let p = WeeklyProgress.make(rides: stats, goal: goal, now: date, calendar: calendar)
            return p.rides > 0 && p.isReached
        }
        var streak = 0
        var week = 0
        if reached(weeksAgo: 0) { streak = 1 }
        week = 1
        while week < 520, reached(weeksAgo: week) { streak += 1; week += 1 }
        return streak
    }
}
