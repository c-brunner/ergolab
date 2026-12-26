// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

public enum Smoothing {
    /// The trailing average of the last `window` values, the same as the last element of `movingAverage`, without
    /// walking the whole series (the ride screen adds one value per second).
    public static func lastAverage(_ values: [Double?], window: Int) -> Double? {
        guard let last = values.indices.last else { return nil }
        let present = values[max(0, last - max(window, 1) + 1)...last].compactMap { $0 }
        return present.isEmpty ? nil : present.reduce(0, +) / Double(present.count)
    }

    /// Trailing moving average over the last `window` values; gaps (`nil`) are skipped, and a position whose window
    /// holds no value stays `nil`. Used to draw the achieved power on the ride screen without the 1 Hz noise.
    public static func movingAverage(_ values: [Double?], window: Int) -> [Double?] {
        guard window > 1 else { return values }
        var out: [Double?] = []
        out.reserveCapacity(values.count)
        for i in values.indices {
            let from = max(0, i - window + 1)
            let present = values[from...i].compactMap { $0 }
            out.append(present.isEmpty ? nil : present.reduce(0, +) / Double(present.count))
        }
        return out
    }
}
