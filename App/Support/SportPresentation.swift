// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import ErgoLabKit

/// How the app words and draws things that differ between the sports, in one place.
extension Sport {
    /// SF Symbol for the activity.
    var symbolName: String { self == .running ? "figure.run" : "bicycle" }
    /// Words after a number in the "next segment" badge: "% of threshold speed" or "% FTP".
    func intensityLabel(_ percent: Int) -> String { self == .running ? "\(percent)% of threshold speed" : "\(percent)% FTP" }
}
