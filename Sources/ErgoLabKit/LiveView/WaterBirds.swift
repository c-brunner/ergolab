// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Swans and ducks that swim slowly near the shores of lakes. Made up, always the same for a lake.
public enum WaterBirds {
    public enum Kind: Int, Sendable, CaseIterable { case swan, cygnet, drake, duck }
    public struct Bird: Sendable, Equatable {
        public var kind: Kind
        /// The middle of the water where it swims, how far it goes (m), and a number of its own (0 ..< 1).
        public var centre: SIMD3<Float>, reach: Float, own: Float
    }
    public struct Group: Sendable, Equatable {
        /// The cell of the world: the same lake comes with more than one window of the map.
        public var cell: SIMD2<Int>
        public var birds: [Bird]
    }
    static let cell = 75.0, away = 7.0...150.0, houseMargin = 8.0

    /// By day, not in winter (the lakes are frozen in the live view then).
    public static func swim(sunElevation: Double, season: LiveSeason) -> Bool { sunElevation > -5 && season != .winter }

    /// One group at most in a cell, in free water in front of a place on the shore (`WaterMesh.Result.banks`).
    /// Not at a house or pier (`houses`), and only where the ground (`heightAt`) lies under the water. Nothing in a cell as long as the map or the
    /// ground is not known there (`isKnown`, a height of `nil`): the group would move when it comes.
    public static func groups(banks: [ReedBelt.Bank], lakes: [LakeBoats.Lake], houses: [[SIMD2<Double>]] = [], isKnown: (_ place: SIMD2<Double>) -> Bool = { _ in true },
                              heightAt: (_ east: Double, _ north: Double) -> Double? = { _, _ in -.infinity },
                              wayDistance: (_ east: Double, _ north: Double) -> Double) -> [Group] {
        var done = Set<SIMD2<Int>>(), found: [Group] = []
        for bank in banks {
            let key = SIMD2(Int((bank.place.x / cell).rounded(.down)), Int((bank.place.y / cell).rounded(.down)))
            guard !done.contains(key) else { continue }
            var random = DeterministicRandom(seed: DeterministicRandom.seed(key.x, key.y, 3_407))
            guard random.unit() < 0.3 else { done.insert(key); continue }
            let isSwans = random.unit() < 0.45, spread = isSwans ? 3.2 : 4.0, middle = bank.place + bank.inward * random.range(10, 14)
            guard isKnown(middle), circle(middle, spread + 2).allSatisfy({ heightAt($0.x, $0.y) != nil }) else { done.insert(key); continue }
            // (The next place of the shore may do better.)
            guard Self.away.contains(wayDistance(middle.x, middle.y)), let lake = lakes.first(where: { abs($0.level - bank.level) < 0.5 && isFree($0, middle, spread + 3.2) }),
                  !houses.contains(where: { isNear($0, middle, spread + houseMargin) }),
                  circle(middle, spread + 2).allSatisfy({ (heightAt($0.x, $0.y) ?? .infinity) < lake.level }) else { continue }
            done.insert(key)
            let kinds: [Kind] = isSwans ? [.swan, .swan] + Array(repeating: .cygnet, count: Int(random.unit() * 4)) : [.drake] + (0..<(2 + Int(random.unit() * 3))).map { $0 % 3 == 2 ? .drake : .duck }
            let birds = kinds.enumerated().map { n, kind in
                let a = (Double(n) + random.range(-0.25, 0.25)) / Double(kinds.count) * 2 * .pi, p = middle + SIMD2(cos(a), sin(a)) * spread
                return Bird(kind: kind, centre: SIMD3(Float(p.x), Float(lake.level), Float(-p.y)), reach: Float(random.range(0.7, 1.1)), own: Float(random.unit()))
            }
            found.append(Group(cell: key, birds: birds))
        }
        return found
    }

    private static func isFree(_ lake: LakeBoats.Lake, _ middle: SIMD2<Double>, _ radius: Double) -> Bool {
        func isWater(_ p: SIMD2<Double>) -> Bool { PolygonTriangulator.contains(lake.ring, p) && !lake.holes.contains { PolygonTriangulator.contains($0, p) } }
        return isWater(middle) && circle(middle, radius).allSatisfy(isWater)
    }
    private static func circle(_ middle: SIMD2<Double>, _ radius: Double) -> [SIMD2<Double>] {
        (0..<12).map { let a = Double($0) * .pi / 6; return middle + SIMD2(cos(a), sin(a)) * radius }
    }
    /// Is a wall of the house within `radius` of the place (or the place inside the house)?
    static func isNear(_ house: [SIMD2<Double>], _ place: SIMD2<Double>, _ radius: Double) -> Bool {
        guard let first = house.first, simd_distance(first, place) < radius + 400 else { return false }
        if PolygonTriangulator.contains(house, place) { return true }
        return house.indices.contains { n in
            let a = house[n], side = house[(n + 1) % house.count] - a, length = simd_length_squared(side)
            let t = length > 0 ? min(max(simd_dot(place - a, side) / length, 0), 1) : 0
            return simd_distance(a + side * t, place) < radius
        }
    }

    /// The height of the water that is seen at a place. Every window of the map measures the level of a lake for itself, and where two of them
    /// overlap the higher sheet hides the lower one.
    public static func level(at place: SIMD2<Double>, sheets: [Sheet]) -> Double? {
        sheets.compactMap { sheet -> Double? in
            guard place.x >= sheet.clip.minEast, place.x <= sheet.clip.maxEast, place.y >= sheet.clip.minNorth, place.y <= sheet.clip.maxNorth else { return nil }
            return sheet.lakes.filter { PolygonTriangulator.contains($0.ring, place) }.map(\.level).max()
        }.max()
    }
    public struct Sheet: Sendable {
        public var clip: (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double), lakes: [LakeBoats.Lake]
        public init(clip: (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double), lakes: [LakeBoats.Lake]) { self.clip = clip; self.lakes = lakes }
    }

    /// It swims round a crooked loop at about a third of a metre a second. The meshes look along -z, the water is at y = 0.
    public static func pose(_ bird: Bird, time: Double) -> (position: SIMD3<Float>, orientation: simd_quatf) {
        let side: Float = bird.own < 0.5 ? -1 : 1, slow = 0.24 / bird.reach
        func place(_ t: Float) -> SIMD3<Float> {
            let a = t * slow * side + bird.own * 40
            return bird.centre + SIMD3(cos(a) + 0.25 * cos(2 * a + bird.own * 9), 0, sin(a) + 0.25 * sin(2 * a + bird.own * 5)) * bird.reach
        }
        let t = Float(time.truncatingRemainder(dividingBy: 20_000)), here = place(t), ahead = place(t + 0.4) - here
        return (here + SIMD3(0, 0.015 * sin(t * 1.4 + bird.own * 20), 0), simd_quatf(angle: atan2(-ahead.x, -ahead.z), axis: [0, 1, 0]) * simd_quatf(angle: 0.02 * sin(t * 1.1 + bird.own * 7), axis: [0, 0, 1]))
    }
    public static func clear(away: Float) -> Float { smoothstep(260, 190, away) }

    public static func mesh(_ kind: Kind) -> MeshData {
        typealias I = ObjectPalette.Index
        var mesh = MeshData()
        let right = SIMD3<Float>(1, 0, 0)
        func blob(_ c: SIMD3<Float>, _ r: SIMD3<Float>, _ along: SIMD3<Float>, _ colour: Int, _ s: Float) {
            let axis = simd_normalize(along)
            mesh.addEllipsoid(center: c * s, radii: r * s, axisX: right, axisY: axis, axisZ: simd_normalize(simd_cross(right, axis)), sides: 10, rings: 7, paletteIndex: colour)
        }
        let ahead = SIMD3<Float>(0, 0, -1)
        switch kind {
        case .swan, .cygnet:
            let s: Float = kind == .swan ? 1.1 : 0.55, coat = kind == .swan ? I.frameWhite : I.metal
            blob(SIMD3(0, 0.12, 0.05), SIMD3(0.24, 0.52, 0.19), SIMD3(0, 0.05, -1), coat, s)
            blob(SIMD3(0, 0.2, 0.56), SIMD3(0.09, 0.17, 0.05), SIMD3(0, 0.55, 1), coat, s)
            for x: Float in [-1, 1] { blob(SIMD3(x * 0.15, 0.25, 0.14), SIMD3(0.09, 0.4, 0.14), SIMD3(-x * 0.12, 0.16, 1), coat, s) }
            // The neck in an S.
            let line: [SIMD3<Float>] = [SIMD3(0, 0.16, -0.36), SIMD3(0, 0.34, -0.5), SIMD3(0, 0.54, -0.45), SIMD3(0, 0.72, -0.4), SIMD3(0, 0.84, -0.46)]
            for (n, (a, b)) in zip(line, line.dropFirst()).enumerated() { mesh.addCapsule(from: a * s, to: b * s, radius: (0.075 - 0.01 * Float(n)) * s, sides: 8, paletteIndex: coat) }
            blob(SIMD3(0, 0.85, -0.5), SIMD3(0.05, 0.085, 0.055), SIMD3(0, -0.2, -1), coat, s)
            blob(SIMD3(0, 0.815, -0.61), SIMD3(0.026, 0.07, 0.022), SIMD3(0, -0.35, -1), kind == .swan ? I.roofOrange : I.tyre, s)
            if kind == .swan { blob(SIMD3(0, 0.855, -0.565), SIMD3(0.024, 0.024, 0.024), ahead, I.tyre, s) }
        case .drake, .duck:
            let s: Float = 1.2, isDrake = kind == .drake
            blob(SIMD3(0, 0.06, 0.03), SIMD3(0.12, 0.25, 0.1), SIMD3(0, 0.06, -1), isDrake ? I.metal : I.wallWood, s)
            blob(SIMD3(0, 0.08, -0.13), SIMD3(0.1, 0.12, 0.09), ahead, isDrake ? I.shutterBrown : I.wallWood, s)
            blob(SIMD3(0, 0.11, 0.27), SIMD3(0.05, 0.09, 0.03), SIMD3(0, 0.4, 1), isDrake ? I.tyre : I.balconyWood, s)
            for x: Float in [-1, 1] { blob(SIMD3(x * 0.085, 0.11, 0.06), SIMD3(0.04, 0.18, 0.06), SIMD3(0, 0.08, 1), isDrake ? I.metal : I.balconyWood, s) }
            mesh.addCapsule(from: SIMD3(0, 0.1, -0.19) * s, to: SIMD3(0, 0.23, -0.22) * s, radius: 0.045 * s, sides: 8, paletteIndex: isDrake ? I.shutterGreen : I.wallWood)
            if isDrake { mesh.addCapsule(from: SIMD3(0, 0.135, -0.2) * s, to: SIMD3(0, 0.15, -0.204) * s, radius: 0.049 * s, sides: 8, paletteIndex: I.frameWhite) }
            blob(SIMD3(0, 0.255, -0.24), SIMD3(0.05, 0.07, 0.055), SIMD3(0, -0.1, -1), isDrake ? I.shutterGreen : I.wallWood, s)
            blob(SIMD3(0, 0.235, -0.325), SIMD3(0.024, 0.05, 0.012), SIMD3(0, -0.15, -1), isDrake ? I.flowerYellow : I.roofOrange, s)
        }
        return mesh
    }
}
