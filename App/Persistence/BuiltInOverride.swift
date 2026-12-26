// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import SwiftData
import ErgoLabKit

/// The rider's changes to one of the built-in workouts. The built-in definition itself never changes: the
/// override replaces its name and segments wherever the workout is shown or ridden, and deleting it
/// brings the original back.
@Model
final class BuiltInOverride {
    /// Identity of this particular set of changes (new each time the rider edits an unchanged workout), so that
    /// restoring the original and editing again is a new item for the sync and never mistaken for the old one.
    var uid: String = UUID().uuidString
    /// `Workout.id` of the built-in workout, e.g. `cad.wake30`.
    @Attribute(.unique) var workoutID: String
    var title: String
    var updatedAt: Date
    /// Flattened segments that rides use.
    var segmentsData: Data
    /// The editable structure (segments and loops), so loops survive editing.
    var itemsData: Data?

    init(workoutID: String, title: String, items: [WorkoutItem]) {
        self.workoutID = workoutID
        self.title = title
        self.updatedAt = Date()
        self.segmentsData = (try? JSONEncoder().encode(WorkoutItem.flatten(items))) ?? Data()
        self.itemsData = try? JSONEncoder().encode(items)
    }

    var segments: [Segment] { (try? JSONDecoder().decode([Segment].self, from: segmentsData)) ?? [] }

    var items: [WorkoutItem] {
        get { itemsData.flatMap { try? JSONDecoder().decode([WorkoutItem].self, from: $0) } ?? WorkoutItem.plain(segments) }
        set {
            itemsData = try? JSONEncoder().encode(newValue)
            segmentsData = (try? JSONEncoder().encode(WorkoutItem.flatten(newValue))) ?? Data()
            updatedAt = Date()
        }
    }

    /// The built-in workout with these changes applied. Difficulty follows the new segments.
    func applied(to base: Workout) -> Workout {
        let segs = segments
        guard !segs.isEmpty else { return base }
        return Workout(id: base.id, title: title, summary: base.summary, goal: base.goal,
                       difficulty: WorkoutValidation.suggestedDifficulty(segs), segments: segs, sport: base.sport)
    }
}

/// The built-in catalogue as the rider sees it: originals, with their own changes applied.
///
/// The result is remembered until an override is added, removed or changed (judged by workout, title and change time),
/// so a screen that asks on every render does not decode the overrides' segments again each time.
@MainActor
enum BuiltInCatalog {
    private static let originals: [String: Workout] =
        Dictionary(BuiltInWorkouts.everything.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    private static var cached: (key: [String], workouts: [Workout])?

    static func original(id: String) -> Workout? { originals[id] }

    static func effective(_ base: Workout, overrides: [BuiltInOverride]) -> Workout {
        overrides.first { $0.workoutID == base.id }?.applied(to: base) ?? base
    }

    static func effective(id: String, overrides: [BuiltInOverride]) -> Workout? {
        original(id: id).map { effective($0, overrides: overrides) }
    }

    static func all(overrides: [BuiltInOverride]) -> [Workout] {
        let key = overrides.map { "\($0.workoutID)|\($0.title)|\($0.updatedAt.timeIntervalSinceReferenceDate)" }.sorted()
        if let cached, cached.key == key { return cached.workouts }
        var byID: [String: BuiltInOverride] = [:]
        for o in overrides where byID[o.workoutID] == nil { byID[o.workoutID] = o }
        let workouts = BuiltInWorkouts.everything.map { base in byID[base.id]?.applied(to: base) ?? base }
        cached = (key, workouts)
        return workouts
    }

    static func workouts(for goal: WorkoutGoal, sport: Sport = .cycling, overrides: [BuiltInOverride]) -> [Workout] {
        all(overrides: overrides).filter { $0.goal == goal && $0.sport == sport }
    }
}
