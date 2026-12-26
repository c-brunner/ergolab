// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import SwiftData
import ErgoLabKit

/// A saved ride: summary columns for fast reports plus the 1 Hz samples as one blob
/// (3600 rows per hour of riding would make SwiftData slow for no benefit).
@Model
final class RideRecord {
    var start: Date
    var workoutTitle: String
    var duration: TimeInterval
    var distanceMeters: Double
    var calories: Int
    var avgPower: Int?
    var maxPower: Int?
    var avgCadence: Int?
    var avgHeartRate: Int?
    var maxHeartRate: Int?
    var normalizedPower: Int?
    var tss: Double?
    var ftpAtRide: Int
    /// `Sport` raw value; rides saved before treadmills existed are cycling.
    var sportRaw: String = Sport.cycling.rawValue
    /// Running: the threshold speed (km/h) the ride was run against; 0 for bikes.
    var thresholdSpeedAtRide: Double = 0
    @Attribute(.externalStorage) var samplesData: Data

    var sport: Sport { Sport(rawValue: sportRaw) ?? .cycling }

    init(stats: RideStats, workoutTitle: String, ftp: Int, samples: [RideSample],
         sport: Sport = .cycling, thresholdSpeedKmh: Double = 0) {
        self.sportRaw = sport.rawValue
        self.thresholdSpeedAtRide = thresholdSpeedKmh
        self.start = stats.start
        self.workoutTitle = workoutTitle
        self.duration = stats.duration
        self.distanceMeters = stats.distanceMeters
        self.calories = stats.calories
        self.avgPower = stats.avgPower
        self.maxPower = stats.maxPower
        self.avgCadence = stats.avgCadence
        self.avgHeartRate = stats.avgHeartRate
        self.maxHeartRate = stats.maxHeartRate
        self.normalizedPower = stats.normalizedPower
        self.tss = stats.tss
        self.ftpAtRide = ftp
        self.samplesData = SampleCodec.encode(samples)
    }

    var stats: RideStats {
        RideStats(start: start, duration: duration, distanceMeters: distanceMeters, calories: calories,
                  avgPower: avgPower, maxPower: maxPower, avgCadence: avgCadence,
                  avgHeartRate: avgHeartRate, maxHeartRate: maxHeartRate,
                  normalizedPower: normalizedPower, tss: tss)
    }

    var samples: [RideSample] {
        SampleCodec.decode(samplesData)
    }

    /// Metres climbed on a treadmill, calculated from speed and incline (the treadmill reports no elevation).
    var ascentMeters: Double { sport == .running ? recording.elevation.ascent : 0 }

    /// Metres descended on a treadmill (calculated like the ascent).
    var descentMeters: Double { sport == .running ? recording.elevation.descent : 0 }

    /// Average incline in percent over the run, `nil` for bikes and runs without incline.
    var averageInclinePercent: Double? { sport == .running ? recording.inclineSummary?.average : nil }

    var recording: RideRecording {
        RideRecording(start: start, samples: samples, calories: calories, sport: sport)
    }

    /// Writes a .fit file to the temp directory for the share sheet (Strava, Garmin Connect, Files).
    func makeFitFile() -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ErgoLab-\(Int(start.timeIntervalSince1970)).fit")
        do {
            try FitEncoder.encode(recording).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}

/// Wrapper so a freshly saved ride can drive `fullScreenCover(item:)`.
struct FinishedRide: Identifiable {
    let id = UUID()
    let ride: RideRecord
    let workoutID: String
    /// A treadmill that the app cannot stop (NordicFTMS): the belt is still moving and the rider must stop it.
    var beltNeedsStopping = false
}
