// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Crows that walk and peck on fields and fly up and away when the rider comes near. Made up, always the same for a piece of the way (`WildAnimals`).
public enum FieldCrows {
    public struct Bird: Sendable, Equatable {
        /// Its place, how the ground rises there (metres a metre to the east and to the south), a number of its own (0 ..< 1), and how long it waits before it flies up (s).
        public var home: SIMD3<Float>, rise: SIMD2<Float>, own: Double, delay: Double
    }
    public struct Flock: Sendable, Equatable { public var middle: SIMD3<Float>, birds: [Bird], flight: WildTrack }

    static let radius = 5.0, off = 14.0...30.0
    /// From this distance to their middle on they fly up (m); how far away they are seen; one flock that would turn up nearer than `tooNear` is not shown.
    public static let shy: Float = 37, range: Float = 330, tooNear: Float = 55, limit = 2
    static let speed: Float = 10.5, flightLength: Float = 175
    /// Seconds until all of them are gone.
    public static let gone = 19.0

    /// By day, when the fields are bare: from autumn to spring. Not in snowfall and fog.
    public static func areOut(season: LiveSeason, sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Bool {
        season != .summer && sunElevation > 0 && precipitation != .snow && !(sky.hasObjectHaze && precipitation == .none)
    }
    /// How many of the pieces with a field have a flock.
    static func share(_ season: LiveSeason) -> Double { season == .summer ? 0 : season == .spring ? 0.4 : 0.75 }

    /// None or one; `nil`: the heights are not there yet.
    static func flock(piece: Int, on land: WildLand) -> [Flock]? {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 41, 6_101))
        guard random.unit() < share(land.season) else { return [] }
        for _ in 0..<14 {
            let along = (Double(piece) + random.range(0.1, 0.9)) * WildAnimals.length, side = random.unit() < 0.5 ? -1.0 : 1.0, middle = land.place(along, side * random.range(off.lowerBound, off.upperBound))
            func isFree(_ p: SIMD2<Double>) -> Bool { land.isFree(p, on: [.farmland], clear: 1.5, way: 7.5) && land.hasNoLine(near: p, 1) }
            guard along < land.route.totalMeters, isFree(middle), (0..<8).allSatisfy({ let a = Double($0) * .pi / 4; return isFree(middle + SIMD2(cos(a), sin(a)) * radius) }) else { continue }
            guard let ground = land.ground.heightAt(middle.x, middle.y), let isSeen = land.isSeen(middle, along: along) else { return nil }
            guard isSeen else { continue }
            guard ground < land.treeline - 50 else { return [] }
            var birds: [Bird] = []
            let count = 4 + Int(random.unit() * 4)
            for _ in 0..<40 where birds.count < count {
                let a = random.unit() * 2 * .pi, p = middle + SIMD2(cos(a), sin(a)) * (radius - 1.2) * random.unit().squareRoot(), own = random.unit()
                guard !birds.contains(where: { hypot(Double($0.home.x) - p.x, Double(-$0.home.z) - p.y) < 2 * roam + 0.4 }) else { continue }
                guard let h = land.ground.heightAt(p.x, p.y), let e = land.ground.heightAt(p.x + 1, p.y), let s = land.ground.heightAt(p.x, p.y - 1) else { return nil }
                birds.append(Bird(home: WildLand.scene(p, h), rise: SIMD2(Float(e - h), Float(s - h)), own: own, delay: random.unit() * 1.1))
            }
            guard birds.allSatisfy({ simd_length($0.rise) < 0.3 }), let flight = flight(from: middle, along: along, side: side, on: land, random: &random) else { continue }
            return [Flock(middle: WildLand.scene(middle, ground), birds: birds, flight: flight)]
        }
        return []
    }

    /// Up and away from the way, past houses and trees. `nil`: there is no free way.
    static func flight(from start: SIMD2<Double>, along: Double, side: Double, on land: WildLand, random: inout DeterministicRandom) -> WildTrack? {
        let t = land.route.tangent(at: along), out = SIMD2(t.y, -t.x) * side, first = atan2(out.y, out.x), bend = random.range(-0.006, 0.006)
        tries: for turn in [0.3, -0.3, 0.75, -0.75, 1.15, -1.15] {
            let step = 4.0, count = Int(Double(flightLength) / step)
            var p = start, line: [SIMD2<Double>] = [start], grounds: [Double] = []
            for k in 1...count { let a = first + turn + bend * Double(k) * step; p += SIMD2(cos(a), sin(a)) * step; line.append(p) }
            for (k, q) in line.enumerated() {
                let s = Double(k) * step, kind = land.ground.landClass(q)
                if s < 95, kind == .forest || land.trees.contains(where: { simd_distance($0, q) < 5 }) { continue tries }
                if s < 55, land.ground.houses.contains(where: { WaterBirds.isNear($0, q, 5) }) { continue tries }
                if s > 12, land.route.distanceToRoute(east: q.x, north: q.y, limit: 13) < 12.5 { continue tries }
                guard let h = land.ground.heightAt(q.x, q.y) ?? grounds.last else { return nil }
                grounds.append(h)
            }
            var places: [SIMD3<Float>] = [], y = grounds[0]
            for (k, q) in line.enumerated() {
                let s = Double(k) * step, top = grounds[max(k - 2, 0)...min(k + 3, count)].max()!, over = grounds[k] + (top - grounds[k]) * smoothstep(0, 16, s)
                y = max(over + 0.23 + 17 * (1 - exp(-s / 28)) + 14 * smoothstep(50, 120, s), y - 0.12 * step)
                places.append(WildLand.scene(q, k == 0 ? grounds[0] + 0.23 : y))
            }
            // (The middle of the body, whose feet were on the ground.)
            return WildTrack(places, step: 4)
        }
        return nil
    }

    // MARK: Movement

    /// The meshes: steps of its walk, how far it bends down to peck, beats of the wings.
    public static let walk = 8, peck = 6, beats = 10, frames = walk + peck + beats
    static let roam = 0.85, pace = 0.42, stride: Float = 0.3, size: Float = 1.15

    public struct Pose: Sendable, Equatable { public var position: SIMD3<Float>, orientation: simd_quatf, frame: Int, clear: Float }

    private static func stop(_ seed: Int, _ n: Int) -> SIMD2<Double> {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(seed, n, 6_102))
        let a = random.unit() * 2 * .pi
        return SIMD2(cos(a), sin(a)) * roam * random.unit().squareRoot()
    }

    /// On the ground: it walks a few steps, stops, pecks some times and looks up. Everything follows from the clock.
    static func onGround(_ bird: Bird, time: Double) -> Pose {
        let seed = Int(bird.own * 1_000_000), period = 7 + 5 * bird.own, clock = time + bird.own * 3000, n = Int((clock / period).rounded(.down)), t = clock - Double(n) * period
        let before = stop(seed, n - 2), from = stop(seed, n - 1), to = stop(seed, n), old = from - before, way = to - from, far = simd_length(way)
        func heading(_ d: SIMD2<Double>) -> Double { atan2(-d.x, -d.y) }
        let turned = smoothstep(0, 0.7, t), walked = min(max(t - 0.5, 0) * pace, far), isWalking = t > 0.5 && walked < far, p = from + (far > 0 ? way * (walked / far) : .zero)
        let turn = heading(old) + RiderMotion.angleDifference(from: heading(old), to: heading(way)) * turned, rest = t - 0.5 - far / pace
        var frame = walk
        if isWalking {
            // (The last step ends with both feet on the ground.)
            let steps = Float((far - walked)) / stride
            frame = Int((1 - (steps - steps.rounded(.down))) * Float(walk)) % walk
        } else if rest > 0.3 {
            // Quick pecks one after the other, then a look around, and pecks again.
            let u = rest.truncatingRemainder(dividingBy: 3.1 + bird.own), down = u < 1.8 ? pow(max(sin(u / 0.6 * .pi), 0), 0.6) * (u > 0.6 && u < 1.2 ? 1 : 0.92) : 0
            frame = walk + min(Int((down * Double(peck - 1)).rounded()), peck - 1)
        }
        let look = isWalking || rest < 2 ? 0 : 0.35 * sin(clock * 0.9) * smoothstep(2, 2.6, rest)
        let x = Float(p.x), z = Float(p.y)
        return Pose(position: bird.home + SIMD3(x, x * bird.rise.x + z * bird.rise.y, z), orientation: simd_quatf(angle: Float(turn + look), axis: [0, 1, 0]), frame: frame, clear: 1)
    }

    /// `flying`: seconds since the flock took fright; `away`: metres from the rider to its middle.
    public static func pose(_ bird: Bird, of flock: Flock, time: Double, flying: Double?, away: Float) -> Pose {
        let near = smoothstep(range, range - 90, away)
        guard let flying, flying > bird.delay else {
            var pose = onGround(bird, time: flying.map { time - $0 } ?? time)
            // (Frightened, it stands up and looks before it flies.)
            if flying != nil { pose.frame = walk }
            pose.clear = near
            return pose
        }
        let t = Float(flying - bird.delay), v = speed * (0.93 + 0.14 * Float(bird.own)), s = v * (t - 0.45 * (1 - exp(-t / 0.45))), track = flock.flight, start = onGround(bird, time: time - flying)
        let ahead = track.ahead(s, reach: 5), level = simd_normalize(ahead * SIMD3(1, 0, 1)), right = SIMD3(-level.z, 0, level.x), beat = Float(flying) * (3.5 - 0.7 * smoothstep(0, 5, t)) + Float(bird.own) * 7
        // They spread out on the way, and each one wavers a little.
        let offset = (start.position - track.place(0)) * (1 + s / 70), sway = right * (1.3 * sin(t * 0.9 + Float(bird.own) * 20) - 1.3 * sin(Float(bird.own) * 20)) * smoothstep(0, 3, t)
        let place = track.place(s) + SIMD3(offset.x, (start.position.y - flock.middle.y) * exp(-s / 25), offset.z) + sway + SIMD3(0, 0.05 * sin(beat * 2 * .pi), 0)
        let lean = track.bend(s, reach: 6) * v * v / 9.8 + 0.12 * cos(t * 0.9 + Float(bird.own) * 20) * smoothstep(0, 3, t), aim = WildTrack.orientation(ahead, roll: lean)
        // It turns from where it looked into its flight.
        let q = simd_slerp(start.orientation, aim, smoothstep(0, 0.5, t))
        return Pose(position: place, orientation: q, frame: walk + peck + Int((beat - beat.rounded(.down)) * Float(beats)) % beats, clear: near * smoothstep(flightLength - 4, flightLength - 45, s))
    }

    // MARK: Meshes (they look along -z)

    /// About 55 cm long. On the ground the feet are at y = 0, in flight the middle of the body is there.
    public static func mesh(frame: Int) -> MeshData {
        frame >= walk + peck ? flying(WildShape.stand(Float(frame - walk - peck) / Float(beats), high: 0.72, rest: 0.12)) : frame >= walk ? grounded(step: nil, down: Float(frame - walk) / Float(peck - 1)) : grounded(step: Float(frame) / Float(walk), down: 0)
    }

    private static func grounded(step: Float?, down: Float) -> MeshData {
        typealias I = ObjectPalette.Index
        var mesh = MeshData()
        // The body turns about the hips; the head nods with every step.
        let hips = SIMD3<Float>(0, 0.2, 0.01), tip = 0.3 - down * 0.85, nod: Float = step.map { 0.022 * sin($0 * 4 * .pi) } ?? 0
        func at(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { hips + SIMD3(x, cos(tip) * y - sin(tip) * z, sin(tip) * y + cos(tip) * z) }
        WildShape.body(&mesh, [(at(0, -0.01, 0.17), 0, 0), (at(0, -0.005, 0.14), 0.04, 0.035), (at(0, 0, 0.05), 0.075, 0.07), (at(0, 0.005, -0.05), 0.08, 0.078), (at(0, 0.02, -0.12), 0.06, 0.06), (at(0, 0.05, -0.165), 0.042, 0.045), (at(0, 0.06, -0.18), 0, 0)], I.tyre)
        let neck = at(0, 0.045, -0.15), head = at(0, 0.085 - down * 0.05, -0.2 - down * 0.045) + SIMD3(0, 0, nod), aim = simd_normalize(SIMD3<Float>(0, -0.12 - down * 1.5, -1))
        mesh.addCapsule(from: neck, to: head, radius: 0.04, sides: 7, paletteIndex: I.tyre)
        WildShape.ball(&mesh, head, SIMD3(0.037, 0.05, 0.04), along: aim, I.tyre)
        // A strong bill.
        WildShape.body(&mesh, [(head + aim * 0.035, 0.018, 0.022), (head + aim * 0.075, 0.013, 0.017), (head + aim * 0.115 - SIMD3(0, 0.006, 0), 0, 0)], sides: 6, I.post)
        for x: Float in [-1, 1] {
            // Folded wings, the tail under their tips.
            WildShape.body(&mesh, [(at(x * 0.05, 0.03, -0.11), 0, 0), (at(x * 0.066, 0.025, -0.05), 0.022, 0.055), (at(x * 0.062, 0.02, 0.07), 0.02, 0.05), (at(x * 0.022, 0.01, 0.25), 0, 0)], sides: 6, I.tyre)
            let foot: (ahead: Float, lift: Float) = step.map { WildShape.step($0 + (x > 0 ? 0 : 0.5), carries: 0.6) } ?? (0, 0), hip = hips + SIMD3(x * 0.035, -0.045, 0.005), sole = SIMD3(x * 0.037, 0.008 + foot.lift * 0.035, -0.02 - foot.ahead * stride / size * 0.3)
            WildShape.leg(&mesh, hip: hip, foot: sole, bones: SIMD2(0.092, 0.092), bend: 1, thick: SIMD2(0.018, 0.007), I.tyre, I.post)
            for toe: Float in [-0.025, 0, 0.025] { mesh.addCapsule(from: sole, to: sole + SIMD3(toe, -0.003, -0.045), radius: 0.005, sides: 4, paletteIndex: I.post, rounded: false) }
        }
        WildShape.sheet(&mesh, at(-0.025, 0, 0.12), at(0.025, 0, 0.12), at(0.035, -0.015, 0.31), at(-0.035, -0.015, 0.31), I.tyre)
        return scaled(mesh)
    }

    static let wing = WildShape.Wing(front: [SIMD2(0, -0.08), SIMD2(0.1, -0.12), SIMD2(0.21, -0.13), SIMD2(0.36, -0.08), SIMD2(0.46, 0.0)], back: [SIMD2(0, 0.08), SIMD2(0.1, 0.09), SIMD2(0.21, 0.085), SIMD2(0.34, 0.085), SIMD2(0.42, 0.08)],
                                     joint: 0.21, root: SIMD3(0.045, 0.03, 0), inner: ObjectPalette.Index.tyre, outer: ObjectPalette.Index.tyre, below: ObjectPalette.Index.tyre)

    private static func flying(_ stand: (arm: Float, hand: Float)) -> MeshData {
        typealias I = ObjectPalette.Index
        var mesh = MeshData()
        func at(_ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(0, y, z) }
        WildShape.body(&mesh, [(at(0, 0.18), 0, 0), (at(0, 0.13), 0.035, 0.025), (at(0, 0.03), 0.068, 0.058), (at(0, -0.07), 0.07, 0.062), (at(0.01, -0.14), 0.05, 0.048), (at(0.015, -0.2), 0.04, 0.04), (at(0.012, -0.235), 0.02, 0.022), (at(0, -0.31), 0, 0)], I.tyre)
        WildShape.body(&mesh, [(at(0.01, -0.232), 0.018, 0.021), (at(0.004, -0.27), 0.013, 0.015), (at(-0.004, -0.315), 0, 0)], sides: 6, I.post)
        // The tail: a rounded fan.
        for (a, b) in zip([Float(-0.075), -0.028, 0.028], [Float(-0.028), 0.028, 0.075]) { WildShape.sheet(&mesh, SIMD3(a * 0.3, 0, 0.13), SIMD3(b * 0.3, 0, 0.13), SIMD3(b, 0, 0.32 - abs(b) * 0.4), SIMD3(a, 0, 0.32 - abs(a) * 0.4), I.tyre) }
        WildShape.wings(&mesh, wing, stand)
        // Fingers at the tips.
        for side: Float in [-1, 1] {
            for (n, out) in [SIMD2<Float>(0.5, -0.005), SIMD2(0.515, 0.03), SIMD2(0.5, 0.065), SIMD2(0.465, 0.095)].enumerated() {
                func p(_ q: SIMD2<Float>) -> SIMD3<Float> { WildShape.onWing(q, wing, side: side, stand) }
                let root = SIMD2<Float>(0.4, -0.045 + 0.036 * Float(n))
                WildShape.sheet(&mesh, p(root + SIMD2(0, -0.015)), p(out + SIMD2(0, -0.007)), p(out + SIMD2(0, 0.007)), p(root + SIMD2(0, 0.018)), I.tyre)
            }
        }
        return scaled(mesh)
    }
    private static func scaled(_ mesh: MeshData) -> MeshData { var mesh = mesh; mesh.positions = mesh.positions.map { $0 * size }; return mesh }
}
