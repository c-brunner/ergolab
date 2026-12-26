// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
@testable import ErgoLabKit

/// Values and builders the suites share, so a literal such as a start date is written once.
enum TestData {
    /// A fixed ride start (seconds since 1970), used wherever the actual date does not matter.
    static let startSeconds: Double = 1_790_000_000
    static let start = Date(timeIntervalSince1970: startSeconds)

    /// A saved-ride recording that starts at `start`.
    static func recording(_ samples: [RideSample], calories: Int = 100, sport: Sport = .cycling) -> RideRecording {
        RideRecording(start: start, samples: samples, calories: calories, sport: sport)
    }
}
