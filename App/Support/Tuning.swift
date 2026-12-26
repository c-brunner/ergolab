// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import CoreGraphics

/// Numbers that shape how the ride screen and session behave, in one place. (Scoring thresholds live with the
/// score: `ExecutionScore.tolerance`, `zeroCreditError`, `settleSeconds(for:)`.)
enum Tuning {
    /// The count-in before a workout starts (5, 4, 3, 2, 1, GO). The machine and the sensors connect meanwhile.
    static let countdownSeconds = 5
    /// How long "GO" stays on the screen after the workout has begun.
    static let countdownGoSeconds = 0.7
    /// The ride draft is saved every this many seconds, so a crash loses at most that much of a ride.
    static let draftIntervalSeconds = 15
    /// Seconds of the plan the ride screen's chart shows at a time (10 minutes).
    static let chartWindowSeconds: Double = 600
    /// Height reserved under the tiles for the manual controls, so the Follow workout button never moves anything.
    static let controlSlotHeight: CGFloat = 68
    /// A pressed button in a speed / incline / power column stays highlighted until the machine reports the value, at most this long.
    static let pendingPressSeconds = 3
    /// Seconds averaged for the achieved line in the plan chart.
    static let achievedSmoothingSeconds = 3
    /// Width of the speed / incline / power button columns.
    static let railWidthLandscape: CGFloat = 60
    static let powerRailWidthPortrait: CGFloat = 52
    static let speedInclineRailWidthPortrait: CGFloat = 48
}
