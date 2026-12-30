// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Stacks of cut trunks beside the way or a track, at the edge of a wood or in it. They lie along the way.
public enum LogPiles {
    public struct Pile: Sendable, Equatable {
        /// The middle, the height of the ground there, the direction of the trunks; the lowest and the highest ground under it.
        public var place: SIMD2<Double>, height: Double, along: SIMD2<Double>, low: Double, high: Double
        public var wide: Int, rows: Int, length: Double, own: Int
    }
    /// One place at most in a piece of this length (m), which has one with this chance; metres between the edge of a road or of a path and the pile. (On a road the first
    /// trees stand 3.5 m from its edge; on a path people step aside.)
    static let spacing = 250.0, share = 0.6, besideRoad = 1.4, besidePath = 1.6
    /// The middle radius of a trunk (m).
    static let radius = 0.2
    /// Piles at tracks: how far these are from the way, metres between two places, and how many in a piece of the course.
    static let trackAway = 9.0...80.0, trackCell = 90.0, trackLimit = 2

    static func width(_ wide: Int) -> Double { Double(wide) * radius * 2.06 }

    static func piles(route: LocalRoute, from start: Double, to end: Double, on ground: WoodEdge.Ground) -> [Pile] {
        var found: [Pile] = []
        /// `inner`: the side of the pile towards the way or track, `out`: away from it. `nil` in `pile`: something is in the way; in `isKnown`: heights are missing.
        func pile(inner: SIMD2<Double>, out: SIMD2<Double>, wide: Int, rows: Int, length: Double, own: Int, needsOpen: Bool, half: Double) -> (pile: Pile?, isKnown: Bool) {
            let along = SIMD2(-out.y, out.x), width = width(wide), middle = inner + out * width / 2
            let probes = [-0.5, 0, 0.5].flatMap { a in [0.0, 0.5, 1].map { inner + along * (length + 0.4) * a + out * width * $0 } }
            guard probes.allSatisfy({ ground.isOpen($0) || (!needsOpen && ground.isWood($0)) }), [2.0, 5, 9].contains(where: { ground.isWood(inner + out * (width + $0)) }),
                  // (Corners in a bend, and other parts of the course.)
                  probes.allSatisfy({ route.distanceToRoute(east: $0.x, north: $0.y) > half }), !found.contains(where: { simd_distance($0.place, middle) < 14 }) else { return (nil, true) }
            guard ground.isFree(probes, houses: 9, streets: 2.4) else { return (nil, true) }
            let heights = (probes + [middle]).map { ground.yard.heightAt($0.x, $0.y) }
            guard heights.allSatisfy({ $0 != nil }) else { return (nil, false) }
            let known = heights.compactMap { $0 }, low = known.min()!, high = known.max()!
            guard high - low < 0.75 else { return (nil, true) }
            return (Pile(place: middle, height: known.last!, along: along, low: low, high: high, wide: wide, rows: rows, length: length, own: own), true)
        }
        for piece in Int((start / spacing).rounded(.up))..<max(Int((end / spacing).rounded(.up)), Int((start / spacing).rounded(.up))) {
            var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 3, 8_101))
            guard random.unit() < share else { continue }
            let from = Double(piece) * spacing, first = random.unit() < 0.5 ? 1.0 : -1.0, rows = 3 + Int(random.unit() * 1.6), length = random.range(3.8, 5), own = Int(random.unit() * 1000), wide = 5 + Int(random.unit() * 2.99)
            search: for k in 0..<36 {
                let s = from + 14 + random.unit() * (spacing - 28), side = k % 2 == 0 ? first : -first
                // (Not at the board of a kilometre.)
                guard s < min(end, route.totalMeters) - 10, abs(s - (s / 1000).rounded() * 1000) > 9 else { continue }
                let t = route.tangent(at: s), out = SIMD2(t.y, -t.x) * side, half = ground.halfWidth(s), isPath = ground.isPath(s), gap = isPath ? besidePath : besideRoad, point = route.point(at: s)
                let inWood = ground.isWood(point + out * (half + 3))
                // In the wood there is only the strip beside a road that has no trees; elsewhere the pile can be larger and further from the way.
                if inWood, isPath { continue }
                let away = inWood ? gap : gap + random.range(0, 4), made = pile(inner: point + out * (half + away), out: out, wide: inWood ? 5 : wide, rows: inWood ? 3 : rows, length: length, own: own, needsOpen: !inWood, half: half + gap - 0.35)
                guard made.isKnown else { break search }
                guard let one = made.pile else { continue }
                found.append(one)
                // Sometimes a second one behind it.
                let next = s + length + 1.3, t2 = route.tangent(at: next), out2 = SIMD2(t2.y, -t2.x) * side
                if random.unit() < 0.4, next < min(from + spacing, end, route.totalMeters) - 8 {
                    let kept = found
                    found = []          // (they may stand close together)
                    let second = pile(inner: route.point(at: next) + out2 * (ground.halfWidth(next) + away), out: out2, wide: inWood ? 5 : max(wide - 1, 4), rows: 3, length: length - 0.3, own: own + 7, needsOpen: !inWood, half: half + gap - 0.35).pile
                    found = kept + (second.map { [$0] } ?? [])
                }
                break
            }
        }
        // At tracks nearby.
        var atTracks = 0, seen = Set<SIMD2<Int>>()
        for track in ground.tracks {
            for (a, b) in zip(track, track.dropFirst()) where atTracks < trackLimit && simd_distance(a, b) > 1 {
                for d in stride(from: 4.0, to: simd_distance(a, b), by: 12) {
                    let t = simd_normalize(b - a), p = a + t * d, cell = SIMD2(Int((p.x / trackCell).rounded(.down)), Int((p.y / trackCell).rounded(.down)))
                    guard atTracks < trackLimit, !seen.contains(cell) else { continue }
                    var random = DeterministicRandom(seed: DeterministicRandom.seed(cell.x, cell.y, 8_123))
                    guard random.unit() < 0.4 else { seen.insert(cell); continue }
                    guard let near = route.nearest(east: p.x, north: p.y, limit: 100), trackAway.contains(near.distance), near.along >= start, near.along < end else { continue }
                    let side = random.unit() < 0.5 ? 1.0 : -1.0
                    for way in [side, -side] {
                        let out = SIMD2(t.y, -t.x) * way
                        guard let one = pile(inner: p + out * 2.7, out: out, wide: 6, rows: 3, length: 4.4, own: Int(random.unit() * 1000), needsOpen: true, half: 8).pile else { continue }
                        found.append(one)
                        seen.insert(cell)
                        atTracks += 1
                        break
                    }
                }
            }
        }
        return found
    }

    private typealias I = ObjectPalette.Index

    static func add(_ pile: Pile, hasSnow: Bool, into mesh: inout MeshData) {
        let base = Placement(at: pile.place, height: pile.high, facing: pile.along), half = Float(pile.length / 2), step = Float(radius) * 2.06, width = Float(pile.wide) * step
        var random = DeterministicRandom(seed: DeterministicRandom.seed(pile.own, pile.wide, 8_127))
        // Two trunks across under the pile, on the ground wherever it is.
        let foot = Float(pile.low - pile.high) - 0.15, sill: Float = 0.12
        for z in [-half * 0.6, half * 0.6] { mesh.addBox(base, x: (-width / 2)...(width / 2), y: foot...sill, z: (z - 0.09)...(z + 0.09), front: I.trunk, side: I.wallBeige, top: I.trunk) }
        for z in [-half * 0.6, half * 0.6] { for x in [-width / 2 - 0.05, width / 2 + 0.05] { mesh.addBox(base, x: (x - 0.05)...(x + 0.05), y: (foot - 0.2)...(sill + 0.75), z: (z - 0.05)...(z + 0.05), front: I.balconyWood, side: I.trunk, top: I.wallBeige) } }
        for row in 0..<pile.rows {
            let count = pile.wide - row
            for n in 0..<count {
                let x = (Float(n) - Float(count - 1) / 2) * step + Float(random.range(-0.012, 0.012)), y = sill + Float(radius) + Float(row) * step * 0.866, r = Float(random.range(0.86, 1.03) * radius), shift = Float(random.range(-0.22, 0.22))
                // (On the upper sides that no other trunk covers.)
                let isBare = row == pile.rows - 1 || n == 0 || n == count - 1
                addTrunk(base, x: x, y: y, z: (-half + shift)...(half + shift), radius: r, snow: hasSnow && isBare, turn: Float(random.unit()), own: Int(random.unit() * 9), into: &mesh)
            }
        }
    }

    private static func addTrunk(_ base: Placement, x: Float, y: Float, z: ClosedRange<Float>, radius: Float, snow: Bool, turn: Float, own: Int, into mesh: inout MeshData) {
        let sides = 9
        func point(_ k: Int, _ z: Float, _ r: Float) -> SIMD3<Float> { let a = (Float(k % sides) + turn) / Float(sides) * 2 * .pi; return base.point(x + cos(a) * r, y + sin(a) * r, z) }
        let middle = base.point(x, y, (z.lowerBound + z.upperBound) / 2)
        for k in 0..<sides {
            let up = sin((Float(k) + 0.5 + turn) / Float(sides) * 2 * .pi), isWhite = snow && up > 0.35
            mesh.addFlatQuad(point(k, z.lowerBound, radius), point(k, z.upperBound, radius), point(k + 1, z.upperBound, radius), point(k + 1, z.lowerBound, radius),
                             uv: ObjectPalette.uv(isWhite ? I.snow : up > 0.45 ? (own % 3 == 0 ? I.plinth : I.bare) : up > -0.4 ? I.trunk : I.wetEarth), awayFrom: middle)
        }
        // The cut: a dark rim of bark, light wood, a darker heart.
        for (end, way) in [(z.lowerBound, Float(-1)), (z.upperBound, 1)] {
            for (r, lift, colour) in [(radius, Float(0), I.trunk), (radius * 0.9, 0.006, own % 2 == 0 ? I.wallBeige : I.wallYellow), (radius * 0.4, 0.012, own % 4 == 0 ? I.balconyWood : I.curtain)] {
                let hub = base.point(x, y, end + way * lift)
                for k in 0..<sides { mesh.addFlatTriangle(hub, point(k, end + way * lift, r), point(k + 1, end + way * lift, r), uv: ObjectPalette.uv(colour), awayFrom: middle) }
            }
        }
    }
}
