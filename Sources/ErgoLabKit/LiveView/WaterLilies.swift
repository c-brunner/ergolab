// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Patches of water lilies near the shores of lakes: round leaves on the water, in summer with white and yellow flowers. Made up, always the same for a lake.
public enum WaterLilies {
    public struct Patch: Sendable, Equatable {
        /// The cell of the world: the same lake comes with more than one window of the map.
        public var cell: SIMD2<Int>, lake: LakeKey?
        /// The middle on the water, the direction of the shore, half the length along it and across (m).
        public var centre: SIMD3<Float>, along: SIMD3<Float>, long: Float, wide: Float, own: Int
    }
    /// How far they are seen (m) and how many there are at most.
    public static let range: Float = 170, fades: Float = 150, limit = 8
    static let cell = 45.0, away = 6.0...110.0, highest = 1300.0, share = 0.55
    /// Above the water: over the glitter and the foam (`WaterShine`).
    static let lift: Float = 0.085

    /// From the middle of May until the end of September. (The lakes are frozen in winter.)
    public static func grow(dayOfYear: Int, season: LiveSeason, latitude: Double) -> Bool {
        season != .winter && (135...273).contains(latitude < 0 ? (dayOfYear + 182) % 365 : dayOfYear)
    }
    public static func bloom(season: LiveSeason) -> Bool { season == .summer }

    /// Whether the water stands: no river that was mapped as an area. `rivers`: the lines of the rivers and streams.
    public static func isStill(_ lake: LakeBoats.Lake, rivers: [[SIMD2<Double>]]) -> Bool {
        guard lake.ring.count >= 3 else { return false }
        let around = zip(lake.ring, lake.ring.dropFirst() + [lake.ring[0]]).reduce(0) { $0 + simd_distance($1.0, $1.1) }, width = 2 * abs(PolygonTriangulator.signedArea(lake.ring)) / max(around, 1)
        // (Large lakes can have the line of a river in them.)
        guard width < 450 else { return true }
        let low = lake.ring.reduce(lake.ring[0]) { simd_min($0, $1) }, high = lake.ring.reduce(lake.ring[0]) { simd_max($0, $1) }
        var inside = 0.0
        for line in rivers {
            for (a, b) in zip(line, line.dropFirst()) {
                let m = (a + b) / 2
                if m.x > low.x, m.x < high.x, m.y > low.y, m.y < high.y, PolygonTriangulator.contains(lake.ring, m) { inside += simd_distance(a, b) }
            }
        }
        return inside < around * 0.2
    }

    /// One patch at most in a cell, where the shore has neither reeds nor piers, houses, swans or herons. Nothing in a cell as long as the map or the ground is not known there.
    public static func patches(on lake: LakeBoats.Lake, banks: [ReedBelt.Bank], birds: [WaterBirds.Group], herons: [Herons.Heron], obstacles: [[SIMD2<Double>]], isKnown: (_ place: SIMD2<Double>) -> Bool,
                               heightAt: (_ east: Double, _ north: Double) -> Double?, wayDistance: (_ east: Double, _ north: Double) -> Double) -> [Patch] {
        guard lake.level < highest else { return [] }
        func isWater(_ p: SIMD2<Double>) -> Bool { PolygonTriangulator.contains(lake.ring, p) && !lake.holes.contains { PolygonTriangulator.contains($0, p) } }
        let swimmers = birds.flatMap(\.birds).map { SIMD2(Double($0.centre.x), Double(-$0.centre.z)) }, waders = herons.map { SIMD2(Double($0.foot.x), Double(-$0.foot.z)) }
        var done = Set<SIMD2<Int>>(), found: [Patch] = []
        for bank in banks {
            let key = SIMD2(Int((bank.place.x / cell).rounded(.down)), Int((bank.place.y / cell).rounded(.down)))
            guard !done.contains(key) else { continue }
            var random = DeterministicRandom(seed: DeterministicRandom.seed(key.x, key.y, 8_209))
            guard random.unit() < share else { done.insert(key); continue }
            let long = random.range(4, 7.5), wide = random.range(1.7, 2.5), middle = bank.place + bank.inward * (wide + 1.4), along = SIMD2(-bank.inward.y, bank.inward.x), own = Int(random.unit() * 100_000)
            guard isKnown(middle) else { done.insert(key); continue }
            let rim = (0..<12).map { k -> SIMD2<Double> in let a = Double(k) * .pi / 6; return middle + along * cos(a) * long + bank.inward * sin(a) * wide }
            // (The next place of the shore may do better.)
            guard away.contains(wayDistance(middle.x, middle.y)), (rim + [middle]).allSatisfy(isWater), [-1.0, -0.5, 0, 0.5, 1].allSatisfy({ ReedBelt.thickness(at: bank.place + along * long * $0) < 0.05 }),
                  !obstacles.contains(where: { WaterBirds.isNear($0, middle, long + 3) }), !swimmers.contains(where: { simd_distance($0, middle) < long + 4 }), !waders.contains(where: { simd_distance($0, middle) < long + 2 }),
                  !found.contains(where: { hypot(Double($0.centre.x) - middle.x, Double(-$0.centre.z) - middle.y) < 20 }) else { continue }
            let heights = (rim + [middle]).map { heightAt($0.x, $0.y) }
            guard heights.allSatisfy({ $0 != nil }) else { done.insert(key); continue }
            guard heights.allSatisfy({ $0! < lake.level }) else { continue }
            done.insert(key)
            found.append(Patch(cell: key, lake: lake.key, centre: SIMD3(Float(middle.x), Float(lake.level), Float(-middle.y)), along: SIMD3(Float(along.x), 0, Float(-along.y)), long: Float(long), wide: Float(wide), own: own))
        }
        return found
    }

    public static func clear(away: Float) -> Float { smoothstep(fades, fades - 45, away) }
    /// The leaves drift a few centimetres on their stalks.
    public static func drift(_ patch: Patch, time: Double) -> SIMD3<Float> {
        let t = Float(time.truncatingRemainder(dividingBy: 20_000)), own = Float(patch.own % 97)
        return SIMD3(0.035 * sin(t * 0.41 + own), 0.006 * sin(t * 0.83 + own * 2), 0.035 * sin(t * 0.33 + own * 3))
    }

    /// Leaves and flowers around the middle of the patch; the water is at y = 0.
    public static func mesh(_ patch: Patch, blooms: Bool) -> MeshData {
        typealias I = ObjectPalette.Index
        var mesh = MeshData(), random = DeterministicRandom(seed: DeterministicRandom.seed(patch.own, 1, 8_219)), leaves: [(place: SIMD2<Float>, radius: Float)] = []
        let across = SIMD3(-patch.along.z, 0, patch.along.x)
        func place(_ p: SIMD2<Float>, _ y: Float) -> SIMD3<Float> { patch.along * p.x + across * p.y + SIMD3(0, y, 0) }
        for n in 0..<330 where leaves.count < 150 {
            // Dense in the middle, single leaves outside; in clumps.
            let a = random.unit() * 2 * .pi, r = pow(random.unit(), 0.62), p = SIMD2(Float(cos(a) * r) * patch.long, Float(sin(a) * r) * patch.wide), radius = Float(random.range(0.13, 0.25)), turn = Float(random.unit()) * 2 * .pi, tone = random.unit()
            guard ValueNoise.fbm(Double(p.x) / 1.7 + Double(patch.own % 89), Double(p.y) / 1.7, octaves: 2, seed: 8_221) > 0.36, !leaves.contains(where: { simd_distance($0.place, p) < ($0.radius + radius) * 0.92 }) else { continue }
            leaves.append((p, radius))
            let y = lift + Float(n % 5) * 0.002, uv = ObjectPalette.uv(tone < 0.5 ? I.coniferMid : tone < 0.8 ? I.shutterGreen : I.coniferLight), sides = 8
            // A round leaf with a slit from the edge to the middle.
            for k in 0..<sides {
                func rim(_ k: Int) -> SIMD3<Float> { let b = turn + 0.2 + (2 * .pi - 0.4) * Float(k) / Float(sides); return place(p + SIMD2(cos(b), sin(b)) * radius, y + (k % 3 == 0 ? 0.006 : 0)) }
                mesh.addFlatTriangle(place(p, y), rim(k), rim(k + 1), uv: uv, awayFrom: place(p, y - 1))
            }
        }
        guard blooms else { return mesh }
        for (n, leaf) in leaves.enumerated() where n % 9 == 4 {
            let isWhite = (patch.own + n / 9) % 3 != 0, size: Float = isWhite ? 0.12 : 0.07, foot = place(leaf.place + SIMD2(leaf.radius * 0.8, 0), lift + 0.02 + (isWhite ? 0 : 0.05)), petals = isWhite ? 8 : 6
            for (ring, up) in [(Float(1), Float(0.35)), (0.7, 0.9)] {
                for k in 0..<petals {
                    let a = (Float(k) + ring) / Float(petals) * 2 * .pi, out = SIMD3(cos(a), 0, sin(a)), side = SIMD3(-sin(a), 0, cos(a)), tip = foot + (out * ring + SIMD3(0, up * ring, 0)) * size, bend = foot + (out * 0.55 * ring + SIMD3(0, up * 0.35, 0)) * size
                    // (Seen from both sides.)
                    for way: Float in [-1, 1] { mesh.addFlatQuad(foot, bend + side * size * 0.24, tip, bend - side * size * 0.24, uv: ObjectPalette.uv(isWhite ? I.flowerWhite : I.flowerYellow), awayFrom: foot + SIMD3(0, 3 * way, 0)) }
                }
            }
            mesh.addCone(base: foot + SIMD3(0, size * 0.15, 0), radius: size * 0.24, height: size * 0.35, sides: 6, rotation: 0, paletteIndex: isWhite ? I.flowerYellow : I.wallYellow, bottom: false)
        }
        return mesh
    }
}
