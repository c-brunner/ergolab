// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// What one part of the picture costs: the time of a frame with it and without it, measured in turns (`PlaygroundScene.measureLoad`).
public struct LoadComparison: Sendable {
    public let name: String
    public private(set) var costs: [Double] = []

    public init(_ name: String) { self.name = name }

    /// A turn, both in milliseconds a frame.
    public mutating func add(with: Double, without: Double) { costs.append(with - without) }

    public var cost: Double { costs.isEmpty ? 0 : costs.reduce(0, +) / Double(costs.count) }
    /// How far the turns lie apart, half of it to each side.
    public var scatter: Double { ((costs.max() ?? 0) - (costs.min() ?? 0)) / 2 }
    /// The largest difference where nothing was changed (the comparison of nothing with nothing).
    public var noise: Double { costs.map(abs).max() ?? 0 }

    /// A line for the report. What lies within the noise is not given as a cost.
    public func line(noise: Double) -> String {
        guard !costs.isEmpty else { return "\(name): not measured" }
        let value = String(format: "%.2f ms (+-%.2f)", cost, scatter)
        return "\(name): " + (abs(cost) <= noise ? "within the noise, \(value)" : value)
    }

    /// How much extra work the next try gives the chip so that a frame gets to `goal` ms: more in steps, because the clock of the chip rises with it.
    public static func moreWork(_ work: Int, frame: Double, goal: Double) -> Int? {
        guard frame < goal else { return nil }
        return Int((Double(max(work, 1)) * min(max(goal / max(frame, 1), 1.3), 2)).rounded(.up))
    }
}
