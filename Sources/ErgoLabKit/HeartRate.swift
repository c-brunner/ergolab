// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// The five heart rate zones, as a share of the maximum heart rate.
public enum HeartRateZone: Int, CaseIterable, Codable, Sendable {
    case zone1 = 1, zone2, zone3, zone4, zone5

    /// Lower limits in % of the maximum heart rate (zone 1 starts at 50 %, below it is "resting").
    public static let lowerLimits: [Int] = [50, 60, 70, 80, 90]

    /// Whole-number arithmetic on purpose: 114 bpm of 190 is exactly 60 %, and floating point would not always say so.
    public init(bpm: Int, maxHeartRate: Int) {
        let scaled = bpm * 100
        if maxHeartRate <= 0 || scaled < 60 * maxHeartRate { self = .zone1 }
        else if scaled < 70 * maxHeartRate { self = .zone2 }
        else if scaled < 80 * maxHeartRate { self = .zone3 }
        else if scaled < 90 * maxHeartRate { self = .zone4 }
        else { self = .zone5 }
    }

    public var label: String {
        switch self {
        case .zone1: "Zone 1 · Very light"
        case .zone2: "Zone 2 · Light"
        case .zone3: "Zone 3 · Moderate"
        case .zone4: "Zone 4 · Hard"
        case .zone5: "Zone 5 · Maximum"
        }
    }

    /// Heart rates of this zone in bpm for a given maximum, e.g. 114...133 for zone 2 at 190 bpm. Zone 5 ends at the maximum.
    public func bpmRange(maxHeartRate: Int) -> ClosedRange<Int> {
        func lowest(_ percent: Int) -> Int { (percent * maxHeartRate + 99) / 100 }      // rounded up
        let lower = lowest(Self.lowerLimits[rawValue - 1])
        guard rawValue < 5 else { return lower...max(maxHeartRate, lower) }
        return lower...max(lowest(Self.lowerLimits[rawValue]) - 1, lower)
    }
}

public enum HeartRate {
    /// What the profile accepts as a maximum heart rate.
    public static let allowedMax: ClosedRange<Int> = 120...230
    /// Used until a birthday or a maximum is entered (the Tanaka estimate for a 40 year old).
    public static let defaultMax = 180

    /// Tanaka et al. (2001): 208 - 0.7 x age. More accurate than 220 - age, especially for older riders.
    public static func estimatedMax(age: Int) -> Int {
        (Int((208 - 0.7 * Double(age)).rounded())).clamped(to: allowedMax)
    }
}

/// A birthday is a calendar day, not a moment: it is stored as noon UTC of that day, so every device and time
/// zone shows the same day.
public enum Birthday {
    private static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// The stored value for the day a date picker shows (`localDate` in `calendar`).
    public static func stored(from localDate: Date, calendar: Calendar = .current) -> Date {
        let c = calendar.dateComponents([.year, .month, .day], from: localDate)
        return utc.date(from: DateComponents(year: c.year, month: c.month, day: c.day, hour: 12)) ?? localDate
    }

    /// The date a date picker should show for a stored birthday.
    public static func local(from stored: Date, calendar: Calendar = .current) -> Date {
        let c = utc.dateComponents([.year, .month, .day], from: stored)
        return calendar.date(from: DateComponents(year: c.year, month: c.month, day: c.day)) ?? stored
    }
}
