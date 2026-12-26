// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import SwiftData
import ErgoLabKit

/// A route the rider drew on the map or imported from a GPX file, to be run or ridden as a workout whose
/// effort follows the terrain. Points are stored as one JSON blob (read and written together).
/// Courses live on the device only for now: they are not part of the file export and the iCloud sync.
@Model
final class CustomCourse {
    var uid: String
    var title: String
    var createdAt: Date
    /// `Sport` raw value.
    var sportRaw: String
    var pointsData: Data
    /// Indices into the points where each drawn leg starts, so the editor can show the legs again; `nil` for imports.
    var legStartsData: Data?
    var settingsData: Data?
    // Kept next to the blob so lists do not decode thousands of points to show a distance.
    var distanceMeters: Double = 0
    var ascentMeters: Double = 0
    var hasElevation: Bool = false

    var sport: Sport {
        get { Sport(rawValue: sportRaw) ?? .cycling }
        set { sportRaw = newValue.rawValue }
    }

    init(title: String, sport: Sport, points: [GeoPoint], legStarts: [Int]? = nil) {
        self.uid = UUID().uuidString
        self.title = title
        self.createdAt = Date()
        self.sportRaw = sport.rawValue
        self.pointsData = Data()
        self.legStartsData = legStarts.flatMap { try? JSONEncoder().encode($0) }
        self.points = points
    }

    var points: [GeoPoint] {
        get { (try? JSONDecoder().decode([GeoPoint].self, from: pointsData)) ?? [] }
        set {
            pointsData = (try? JSONEncoder().encode(newValue)) ?? Data()
            let stats = CourseMath.stats(newValue)
            distanceMeters = stats.distanceMeters
            ascentMeters = stats.ascentMeters
            hasElevation = stats.hasElevation
        }
    }

    var legStarts: [Int] {
        get { legStartsData.flatMap { try? JSONDecoder().decode([Int].self, from: $0) } ?? [] }
        set { legStartsData = try? JSONEncoder().encode(newValue) }
    }

    var settings: CourseSettings {
        get { settingsData.flatMap { try? JSONDecoder().decode(CourseSettings.self, from: $0) } ?? CourseSettings() }
        set { settingsData = try? JSONEncoder().encode(newValue) }
    }

    func workout(profile: UserProfile) -> Workout {
        CourseWorkout.workout(id: "course.\(uid)", title: title, points: points, sport: sport, settings: settings,
                              ftp: profile.ftp, thresholdSpeedKmh: profile.thresholdSpeedKmh, weightKg: profile.weightKg)
    }
}
