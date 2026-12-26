// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import SwiftData
import ErgoLabKit

/// A workout the user built themselves. Segments are stored as one JSON blob (they are always read and
/// written together, and a workout has at most a few hundred of them).
@Model
final class CustomWorkout {
    var uid: String
    var title: String
    var createdAt: Date
    var segmentsData: Data
    /// The editable structure (segments and loops). Optional: workouts saved before loops existed have none
    /// and are edited as plain segments. `segmentsData` always holds the flattened list that rides use.
    var itemsData: Data?
    /// `Sport` raw value; the default lets workouts saved before treadmills existed migrate as cycling.
    var sportRaw: String = Sport.cycling.rawValue

    var sport: Sport {
        get { Sport(rawValue: sportRaw) ?? .cycling }
        set { sportRaw = newValue.rawValue }
    }

    init(title: String, segments: [Segment], items: [WorkoutItem]? = nil, sport: Sport = .cycling) {
        self.sportRaw = sport.rawValue
        self.uid = UUID().uuidString
        self.title = title
        self.createdAt = Date()
        self.segmentsData = (try? JSONEncoder().encode(segments)) ?? Data()
        self.itemsData = items.flatMap { try? JSONEncoder().encode($0) }
    }

    var items: [WorkoutItem] {
        get { itemsData.flatMap { try? JSONDecoder().decode([WorkoutItem].self, from: $0) } ?? WorkoutItem.plain(segments) }
        set {
            itemsData = try? JSONEncoder().encode(newValue)
            segments = WorkoutItem.flatten(newValue)
        }
    }

    var segments: [Segment] {
        get { (try? JSONDecoder().decode([Segment].self, from: segmentsData)) ?? [] }
        set { segmentsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    var workout: Workout {
        let segs = segments
        return Workout(id: "custom.\(uid)", title: title, summary: "Your own workout.",
                       goal: .endurance, difficulty: WorkoutValidation.suggestedDifficulty(segs), segments: segs, sport: sport)
    }
}
