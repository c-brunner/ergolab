// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Barn swallows that hunt low over meadows and between houses beside the way. Each flies a crooked closed line that was looked at beforehand: free of houses, trees, the ground and the way.
public enum Swallows {
    public struct Swallow: Sendable, Equatable { public var loop: WildTrack, own: Float, speed: Float }

    /// Seen up to this distance (m); at most so many at a time.
    public static let range: Float = 150, full: Float = 110, tooNear: Float = 30, limit = 9
    /// Metres from the middle of the way, and over the ground.
    static let way = 6.5, low = 1.3, high = 5.5, size: Float = 1.9

    /// They come in spring and stay for the summer; by day when it is dry.
    public static func fly(season: LiveSeason, sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Bool {
        (season == .spring || season == .summer) && sunElevation > 4 && precipitation == .none && !sky.hasObjectHaze
    }

    /// The swallows of a piece: none, or three to five. `nil`: the heights are not there yet.
    static func swallows(piece: Int, on land: WildLand) -> [Swallow]? {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 47, 6_301))
        guard random.unit() < 0.7 else { return [] }
        for _ in 0..<12 {
            let along = (Double(piece) + random.range(0.15, 0.85)) * WildAnimals.length, side = random.unit() < 0.5 ? -1.0 : 1.0, middle = land.place(along, side * random.range(19, 27)), t = land.route.tangent(at: along)
            guard along < land.route.totalMeters, land.isFree(middle, on: [.meadow, .farmland, .urban], clear: 3, way: 14, amongOthers: true) else { continue }
            guard let ground = land.ground.heightAt(middle.x, middle.y) else { return nil }
            guard ground < land.treeline - 300 else { return [] }
            var found: [Swallow] = []
            for _ in 0..<(3 + Int(random.unit() * 3)) {
                // (A line that does not fit is drawn again, smaller each time.)
                for smaller in [1.0, 0.85, 0.7, 0.55] {
                    let own = random.unit(), long = random.range(17, 27) * smaller, wide = random.range(8.5, 13) * smaller, round = random.unit() < 0.5 ? -1.0 : 1.0, shift = SIMD2(random.range(-6, 6), random.range(-1.5, 3))
                    let line = (0..<120).map { k -> SIMD2<Double> in
                        // Twice round, and neither round is like the other.
                        let a = Double(k) / 120 * 4 * .pi, r = 1 + 0.24 * sin(a / 2 + own * 6) + 0.1 * sin(a * 1.5 + own * 17), x = cos(a * round) * long * r + shift.x, y = sin(a * round) * wide * r + shift.y
                        return middle + t * x + SIMD2(t.y, -t.x) * side * y
                    }
                    guard line.enumerated().allSatisfy({ $0.offset % 2 == 1 || land.isFree($0.element, on: [.meadow, .farmland, .urban, .scrub], clear: 1.8, way: way + 0.4, amongOthers: true) }) else { continue }
                    var tops: [Double] = []
                    for p in line {
                        guard let h = land.ground.heightAt(p.x, p.y) else { return nil }
                        // (Over the backs of cows, over fences and hedges.)
                        let isTaken = land.taken.contains { simd_distance($0.middle, p) < $0.radius + 2 } || land.lines.contains { WildTrack.crosses($0.points, p) }
                        tops.append(h + (isTaken ? 1.3 : 0))
                    }
                    let places = line.indices.map { k -> SIMD3<Float> in
                        let a = Double(k) / 120 * 4 * .pi, around = (-4...4).map { tops[(k + $0 + 120) % 120] }, up = 0.5 + 0.32 * sin(a * 1.5 + own * 11) + 0.18 * sin(a * 2.5 + own * 23)
                        return WildLand.scene(line[k], max(around.reduce(0, +) / 9, tops[k], tops[(k + 1) % 120], tops[(k + 119) % 120]) + low + (high - low) * up * up)
                    }
                    found.append(Swallow(loop: WildTrack(places, step: 1.6, isClosed: true), own: Float(own), speed: Float(random.range(9.5, 12))))
                    break
                }
            }
            if found.count > 1 { return found }
        }
        return []
    }

    public struct Pose: Sendable, Equatable { public var position: SIMD3<Float>, orientation: simd_quatf, frame: Int }
    public static let beats = 8, frames = beats + 1

    public static func pose(_ one: Swallow, time: Double) -> Pose {
        let s = Float((time * Double(one.speed) + Double(one.own) * 500).truncatingRemainder(dividingBy: Double(one.loop.length))), ahead = one.loop.ahead(s, reach: 1.2)
        let bend = (one.loop.bend(s - 1.5, reach: 3) + one.loop.bend(s + 1.5, reach: 3)) / 2, lean = max(-1.15, min(1.15, atan(bend * one.speed * one.speed / 9.8)))
        // Some quick beats, then it shoots along with its wings held back.
        let t = time + Double(one.own) * 60, period = 1.5 + 0.9 * Double(one.own), u = (t / period - (t / period).rounded(.down)) * period, burst = 5.0 / 7.5
        return Pose(position: one.loop.place(s), orientation: WildTrack.orientation(ahead, roll: lean), frame: u < burst ? 1 + Int((u * 7.5).truncatingRemainder(dividingBy: 1) * Double(beats)) % beats : 0)
    }
    public static func clear(away: Float) -> Float { smoothstep(range, full, away) }

    // MARK: Mesh (it flies along -z)

    /// Real ones are 33 cm from tip to tip; these are nearly twice as large, or they could not be seen.
    public static func mesh(frame: Int) -> MeshData {
        typealias I = ObjectPalette.Index
        var mesh = MeshData()
        let isGliding = frame == 0, stand = WildShape.stand(isGliding ? nil : Float(frame - 1) / Float(beats), high: 0.75, rest: 0.1), back: Float = isGliding ? 0.03 : 0
        let wing = WildShape.Wing(front: [SIMD2(0, -0.032), SIMD2(0.035, -0.045), SIMD2(0.065, -0.043), SIMD2(0.115, -0.012 + back), SIMD2(0.16 - back * 0.5, 0.04 + back)],
                                  back: [SIMD2(0, 0.015), SIMD2(0.035, 0.012), SIMD2(0.06, 0.008), SIMD2(0.105, 0.022 + back), SIMD2(0.158 - back * 0.5, 0.046 + back)],
                                  joint: 0.065, root: SIMD3(0.012, 0.006, 0), inner: I.window, outer: I.window, below: I.post)
        func at(_ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(0, y, z) }
        WildShape.body(&mesh, [(at(0, 0.075), 0, 0), (at(0, 0.055), 0.009, 0.008), (at(0, 0.01), 0.018, 0.017), (at(0, -0.03), 0.02, 0.019), (at(0.002, -0.058), 0.016, 0.016), (at(0.002, -0.076), 0.01, 0.011), (at(0, -0.09), 0, 0)], sides: 8, I.window)
        // The light belly and the red throat.
        WildShape.ball(&mesh, at(-0.0045, 0.0), SIMD3(0.0165, 0.05, 0.0165), sides: 8, I.trimLight)
        WildShape.ball(&mesh, at(-0.004, -0.064), SIMD3(0.012, 0.017, 0.011), I.wallBrick)
        WildShape.wings(&mesh, wing, stand)
        for x: Float in [-1, 1] {
            // The fork: two long thin feathers.
            let spread: Float = isGliding ? 0.6 : 1
            WildShape.sheet(&mesh, at(0, 0.05), SIMD3(x * 0.012, 0, 0.055), SIMD3(x * 0.02 * spread, 0, 0.1), at(0, 0.083), I.window, below: I.trimLight)
            WildShape.sheet(&mesh, SIMD3(x * 0.009 * spread, 0, 0.088), SIMD3(x * 0.02 * spread, 0, 0.095), SIMD3(x * 0.038 * spread, 0, 0.165), I.window)
        }
        mesh.positions = mesh.positions.map { $0 * size }
        return mesh
    }
}

extension WildTrack {
    /// Whether a line comes within some metres of a place (a bird has to be over it).
    static func crosses(_ line: [SIMD2<Double>], _ p: SIMD2<Double>) -> Bool { WildLand.isNear(line, p, 2.5) }
}
