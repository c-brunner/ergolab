// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// How a custom workout is edited and stored: plain segments and loops ("5 × 30 s hard, 90 s easy").
/// Loops may contain loops (e.g. 3 sets × 5 × (30 s + 30 s) with a rest between the sets). Rides always
/// run on the flattened `Segment` list, so the engine, the charts and the FIT export do not know about loops.
public enum WorkoutItem: Codable, Equatable, Sendable {
    case segment(Segment)
    case loop(count: Int, items: [WorkoutItem])

    public static let loopCountRange = 2...99
    /// The longest flat list a workout may expand to.
    public static let maxSegments = 2000
    /// Deepest nesting the editor offers (1 = a loop, 3 = a loop in a loop in a loop).
    public static let maxDepth = 3

    public static func plain(_ segments: [Segment]) -> [WorkoutItem] { segments.map { .segment($0) } }

    public static func flatten(_ items: [WorkoutItem]) -> [Segment] {
        var out: [Segment] = []
        append(items, to: &out)
        return out
    }

    private static func append(_ items: [WorkoutItem], to out: inout [Segment]) {
        for item in items {
            if out.count >= maxSegments { return }
            switch item {
            case .segment(let s): out.append(s)
            case .loop(let count, let inner):
                for _ in 0..<min(max(count, 1), loopCountRange.upperBound) {
                    append(inner, to: &out)
                    if out.count >= maxSegments { return }
                }
            }
        }
    }

    /// Number of segments after expansion, without building the list (saturates at 1 million).
    public static func expandedCount(_ items: [WorkoutItem]) -> Int {
        items.reduce(0) { total, item in
            switch item {
            case .segment: return min(total + 1, 1_000_000)
            case .loop(let count, let inner):
                return min(total + min(max(count, 1), loopCountRange.upperBound) * expandedCount(inner), 1_000_000)
            }
        }
    }

    /// Problems of the loop structure itself (the flat list is checked by `WorkoutValidation`).
    public static func issues(_ items: [WorkoutItem]) -> [String] {
        var out: [String] = []
        func check(_ items: [WorkoutItem]) {
            for case .loop(let count, let inner) in items {
                if inner.isEmpty { out.append("A loop needs at least one segment or loop."); return }
                if !loopCountRange.contains(count) {
                    out.append("A loop repeats \(loopCountRange.lowerBound) to \(loopCountRange.upperBound) times."); return
                }
                check(inner)
            }
        }
        check(items)
        if expandedCount(items) > maxSegments { out.append("The loops expand to more than \(maxSegments) segments.") }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    // MARK: Finding loops

    /// Longest block `compress` looks for (in segments).
    private static let maxLoopBlock = 200

    /// Turns a flat segment list into items, with every part that repeats back to back written as a loop,
    /// also loops inside loops ("3 sets of 5 × (30 s hard, 30 s easy) and a rest"). `flatten(compress(x)) == x`
    /// always holds. A repeat is only used when it saves at least two segments, so two equal neighbours stay plain.
    public static func compress(_ segments: [Segment]) -> [WorkoutItem] {
        compress(segments[...], depth: 1)
    }

    private static func compress(_ segs: ArraySlice<Segment>, depth: Int) -> [WorkoutItem] {
        let a = Array(segs)
        var out: [WorkoutItem] = []
        var i = 0
        while i < a.count {
            var best: (period: Int, count: Int, saved: Int)?
            if depth <= maxDepth {
                for p in 1...max(1, min((a.count - i) / 2, maxLoopBlock)) where i + 2 * p <= a.count {
                    var c = 1
                    while c < loopCountRange.upperBound, i + (c + 1) * p <= a.count,
                          a[(i + c * p)..<(i + (c + 1) * p)].elementsEqual(a[i..<(i + p)]) { c += 1 }
                    let saved = (c - 1) * p
                    if c >= 2, saved >= 2, saved > (best?.saved ?? 0) { best = (p, c, saved) }
                }
            }
            if let b = best {
                let inner = compress(a[i..<(i + b.period)], depth: depth + 1)
                out.append(.loop(count: b.count, items: inner))
                i += b.period * b.count
            } else {
                out.append(.segment(a[i]))
                i += 1
            }
        }
        return out
    }

    /// `true` when the items contain at least one loop.
    public var isLoop: Bool { if case .loop = self { return true } else { return false } }
}
