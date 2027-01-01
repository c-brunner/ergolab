// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The level of a wide river inside its mapped outline: the elevation data is uneven there (bumps of some decimetres, and banks that reach into
/// the outline), a river is not. At the nodes of a grid that is fixed in the world (so that two windows of the map get the same surface) it is
/// a little over the middle of the ground heights around; where the lower half of them is not level (slope water, weirs) there is none.
struct RiverLevel {
    static let cell = 200.0, reach = 300.0, sampling = 25.0
    /// The lower half of the heights around a node has to lie this close together (m; and less than `steepest` of the width of the places they
    /// come from, or the end of a river on a slope would count as level), and there have to be this many of them.
    static let widestSpread = 0.5, steepest = 0.001, fewest = 12
    /// So far (m) over the middle of the heights: most of the bumps are below it.
    static let above = 0.1
    /// The surface is lifted over hollows by at most this much, and up to this height over the level the bank is still the river's (m).
    static let deepest = 0.6, highestBank = 3.0

    private var nodes: [SIMD2<Int>: Double] = [:]
    var isEmpty: Bool { nodes.isEmpty }

    init(ring: [SIMD2<Double>], holes: [[SIMD2<Double>]], heightAt: (_ east: Double, _ north: Double) -> Double?) {
        // The places inside the outline, row by row.
        var rows: [Int: [Double]] = [:]
        for outline in [ring] + holes where outline.count >= 3 {
            var previous = outline[outline.count - 1]
            for current in outline {
                defer { previous = current }
                let (low, high) = previous.y <= current.y ? (previous, current) : (current, previous)
                guard high.y > low.y else { continue }
                let first = Int((low.y / Self.sampling).rounded(.up)), last = Int((high.y / Self.sampling).rounded(.up)) - 1
                guard first <= last else { continue }
                for row in first...last { rows[row, default: []].append(low.x + (Double(row) * Self.sampling - low.y) / (high.y - low.y) * (high.x - low.x)) }
            }
        }
        var heights: [SIMD2<Int>: [Double]] = [:], boxes: [SIMD2<Int>: (low: SIMD2<Double>, high: SIMD2<Double>)] = [:]
        for (row, crossings) in rows {
            let xs = crossings.sorted(), y = Double(row) * Self.sampling
            for k in stride(from: 0, to: xs.count - 1, by: 2) {
                let first = Int((xs[k] / Self.sampling).rounded(.up)), last = Int((xs[k + 1] / Self.sampling).rounded(.down))
                guard first <= last else { continue }
                for column in first...last {
                    let x = Double(column) * Self.sampling
                    guard let height = heightAt(x, y) else { continue }
                    for j in Int(((y - Self.reach) / Self.cell).rounded(.up))...Int(((y + Self.reach) / Self.cell).rounded(.down)) {
                        for i in Int(((x - Self.reach) / Self.cell).rounded(.up))...Int(((x + Self.reach) / Self.cell).rounded(.down))
                        where hypot(Double(i) * Self.cell - x, Double(j) * Self.cell - y) <= Self.reach {
                            let node = SIMD2(i, j), p = SIMD2(x, y), box = boxes[node] ?? (p, p)
                            heights[node, default: []].append(height)
                            boxes[node] = (simd_min(box.low, p), simd_max(box.high, p))
                        }
                    }
                }
            }
        }
        for (node, values) in heights where values.count >= Self.fewest {
            let sorted = values.sorted(), width = boxes[node].map { simd_distance($0.low, $0.high) } ?? 0
            if sorted[sorted.count / 2] - sorted[sorted.count / 10] <= min(Self.widestSpread, width * Self.steepest) { nodes[node] = sorted[sorted.count / 2] + Self.above }
        }
    }

    /// The level at a place and how much it counts there (0 where there is none, 1 between four nodes that have one).
    func level(at p: SIMD2<Double>) -> (height: Double, weight: Double)? {
        let u = p / Self.cell, low = u.rounded(.down), t = u - low
        var sum = 0.0, weight = 0.0
        for (i, j) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
            guard let height = nodes[SIMD2(Int(low.x) + i, Int(low.y) + j)] else { continue }
            let w = (i == 0 ? 1 - t.x : t.x) * (j == 0 ? 1 - t.y : t.y)
            sum += w * height
            weight += w
        }
        return weight > 1e-6 ? (sum / weight, weight) : nil
    }

    /// The height the water lies on: never below the ground, and level over its hollows.
    func surface(at p: SIMD2<Double>, ground: Double) -> Double {
        guard let (height, weight) = level(at: p) else { return ground }
        return ground + weight * min(max(height - ground, 0), Self.deepest)
    }

    /// Whether ground of this height belongs to the river although it is steep: its bank.
    func isBank(at p: SIMD2<Double>, ground: Double) -> Bool {
        guard let (height, weight) = level(at: p) else { return false }
        return weight > 0.5 && ground < height + Self.highestBank
    }
}
