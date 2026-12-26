// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

public extension Comparable {
    /// The value limited to `range`: `range.lowerBound` below it, `range.upperBound` above it.
    func clamped(to range: ClosedRange<Self>) -> Self {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
