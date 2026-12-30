// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A brown hare that sits on a meadow or field in the morning and evening and runs off in zigzags when the rider comes near. Made up, always the same for a piece of the way (`WildAnimals`).
public enum Hare {
    public struct Seat: Sendable, Equatable {
        /// Where it runs: from its seat, into a wood or bushes (`hides`) or far away.
        public var track: WildTrack, hides: Bool
        /// How it sits (a turn about the upright axis), a number of its own (0 ..< 1).
        public var turn: Float, own: Double
        public var place: SIMD3<Float> { track.places[0] }
    }

    /// Seen up to this distance (m); it sits up when the rider is this near, and runs. One that would turn up nearer than `tooNear` is not shown.
    public static let range: Float = 150, alert: Float = 62, shy: Float = 25, tooNear: Float = 42, limit = 3
    static let off = 10.0...20.0, speed: Float = 11, size: Float = 1.3, stride: Float = 2.3

    /// In the morning and the evening, and in the first and last light; dry.
    public static func isOut(sunElevation: Double, precipitation: PrecipitationKind) -> Bool { sunElevation > -8 && sunElevation < 15 && precipitation == .none }

    /// None or one; `nil`: the heights are not there yet.
    static func seat(piece: Int, on land: WildLand) -> [Seat]? {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 59, 6_501))
        guard random.unit() < 0.65 else { return [] }
        let open: Set<LandClass> = [.meadow, .farmland], cover: Set<LandClass> = [.forest, .scrub]
        for _ in 0..<24 {
            let along = (Double(piece) + random.unit()) * WildAnimals.length, side = random.unit() < 0.5 ? -1.0 : 1.0, p = land.place(along, side * random.range(off.lowerBound, off.upperBound)), own = random.unit()
            let t = land.route.tangent(at: along), out = SIMD2(t.y, -t.x) * side, away = atan2(out.y, out.x) + random.range(-0.5, 0.5), sits = random.unit() * 2 * .pi
            var zig = random.unit() < 0.5 ? 1.0 : -1.0
            guard along < land.route.totalMeters, land.isFree(p, on: open, clear: 1.5, way: 9), land.hasNoLine(near: p, 1) else { continue }
            // Legs of some metres, now to the one side, now to the other.
            var corners = [p]
            while corners.count < 14 { let a = away + zig * random.range(0.4, 0.85), long = random.range(7, 14); corners.append(corners[corners.count - 1] + SIMD2(cos(a), sin(a)) * long); zig = -zig }
            let line = WildTrack([corners[0]].map { WildLand.scene($0, 0) } + WildTrack.soften(corners, times: 2).dropFirst().map { WildLand.scene($0, 0) }, step: 1)
            var free: [SIMD2<Double>] = [], inside = 0
            for q in line.places {
                let q = SIMD2(Double(q.x), Double(-q.z)), isCover = cover.contains(land.ground.landClass(q))
                guard land.isFree(q, on: open.union(cover), clear: 0.6, way: 8.5), land.hasNoLine(near: q, 0.4) else { break }
                free.append(q)
                inside = isCover ? inside + 1 : 0
                if inside > 7 || free.count > 105 { break }
            }
            let hides = inside > 7
            guard hides ? free.count > 22 : free.count > 72 else { continue }
            guard let isSeen = land.isSeen(p, along: along) else { return nil }
            guard isSeen else { continue }
            guard let track = WildTrack.onGround(free, step: 1, heightAt: land.ground.heightAt) else { return nil }
            guard track.places[0].y < Float(land.treeline) - 50, zip(track.places, track.places.dropFirst()).allSatisfy({ abs($1.y - $0.y) < 0.7 }) else { continue }
            return [Seat(track: track, hides: hides, turn: Float(sits), own: own)]
        }
        return []
    }

    // MARK: Movement

    public struct State: Sendable, Equatable {
        /// How far it sits up (0 ... 1); seconds since it ran off.
        public var raise: Float = 0.25, running: Double?
        public var isGone = false
        public init() {}
    }
    public static func step(_ state: inout State, _ seat: Seat, dt: Double, time: Double, away: Float) {
        let dt = min(dt, 0.1)
        guard !state.isGone else { return }
        if let running = state.running {
            state.running = running + dt
            if way(running + dt) >= seat.track.length { state.isGone = true }
        } else if away < shy { state.running = 0 }
        // It nibbles low over the ground, looks up now and then, and sits up straight when somebody comes.
        let t = time + seat.own * 500, u = (t / 11 - (t / 11).rounded(.down)) * 11, wish: Float = away < alert ? 1 : u < 7 ? 0.1 + 0.1 * Float(sin(t * 5.5)) * (sin(t * 1.1) > 0 ? 1 : 0) : 0.55
        state.raise += (wish - state.raise) * Float(min(dt * 5, 1))
    }
    /// How far it has run after some seconds (m).
    static func way(_ seconds: Double) -> Float { let t = Float(seconds); return speed * (t - 0.35 * (1 - exp(-t / 0.35))) }

    public struct Pose: Sendable, Equatable { public var position: SIMD3<Float>, orientation: simd_quatf, frame: Int, clear: Float }
    /// The meshes: from crouching to sitting up, then the bounds of its run.
    public static let sits = 9, bounds = 12, frames = sits + bounds
    public static func pose(_ state: State, _ seat: Seat, time: Double, away: Float) -> Pose {
        let near = smoothstep(range, range - 45, away)
        // On its seat it leans with the slope.
        let up = seat.track.ahead(0, reach: 1), forward = SIMD3(-sin(seat.turn), 0, -cos(seat.turn)), slope = up.y / max((up.x * up.x + up.z * up.z).squareRoot(), 0.01) * simd_dot(simd_normalize(SIMD3(up.x, 0, up.z)), forward)
        let rests = simd_quatf(angle: seat.turn, axis: [0, 1, 0]) * simd_quatf(angle: atan(slope), axis: [1, 0, 0])
        guard let running = state.running else {
            return Pose(position: seat.place, orientation: rests, frame: min(max(Int((state.raise * Float(sits - 1)).rounded()), 0), sits - 1), clear: near)
        }
        let s = way(running), track = seat.track, lean = max(-0.5, min(0.5, track.bend(s, reach: 1.6) * speed * speed / 9.8 * 0.5)), phase = s / stride + 0.5
        let q = simd_slerp(rests, WildTrack.orientation(track.ahead(s, reach: 1.1), roll: lean), Float(smoothstep(0, 0.22, running)))
        // Gone in the bushes, or lost in the distance.
        let end = smoothstep(track.length - 0.5, track.length - (seat.hides ? 5 : 24), s)
        return Pose(position: track.place(s), orientation: q, frame: sits + Int((phase - phase.rounded(.down)) * Float(bounds)) % bounds, clear: state.isGone ? 0 : near * end)
    }

    // MARK: Meshes (they look along -z, the feet at y = 0)

    public static func mesh(frame: Int) -> MeshData {
        var mesh = MeshData()
        if frame < sits { sitting(&mesh, raise: Float(frame) / Float(sits - 1)) } else { running(&mesh, phase: Float(frame - sits) / Float(bounds)) }
        mesh.positions = mesh.positions.map { $0 * size }
        return mesh
    }

    private typealias I = ObjectPalette.Index
    /// The head with its long ears. `aim`: where the nose points; `ears`: which way they stand.
    private static func head(_ mesh: inout MeshData, at c: SIMD3<Float>, aim: SIMD3<Float>, ears: SIMD3<Float>) {
        let aim = simd_normalize(aim), up = simd_normalize(ears), over = simd_normalize(simd_cross(SIMD3(1, 0, 0), aim))
        WildShape.body(&mesh, [(c - aim * 0.055, 0, 0), (c - aim * 0.04, 0.026, 0.028), (c, 0.036, 0.041), (c + aim * 0.035, 0.028, 0.032), (c + aim * 0.062, 0.017, 0.02), (c + aim * 0.072, 0, 0)], sides: 8, I.balconyWood)
        WildShape.ball(&mesh, c + aim * 0.042 - over * 0.012, SIMD3(0.02, 0.026, 0.017), along: aim, sides: 6, rings: 4, I.trimLight)
        for x: Float in [-1, 1] {
            let root = c - aim * 0.022 + over * 0.03 + SIMD3(x * 0.014, 0, 0), tip = root + up * 0.135 + SIMD3(x * 0.028, 0, 0), along = simd_normalize(tip - root), half = root + (tip - root) * 0.55, black = root + (tip - root) * 0.82
            let deep = simd_normalize(simd_cross(SIMD3(1, 0, 0), along))
            func ring(_ p: SIMD3<Float>, _ w: Float, _ d: Float) -> LoftSection { LoftSection(centre: p, right: SIMD3(1, 0, 0), up: deep, radiusRight: w, radiusUp: d) }
            mesh.addLoft([ring(root, 0.008, 0.008), ring(half, 0.0175, 0.008), ring(black, 0.013, 0.0065)], sides: 6, paletteIndex: I.wallWood)
            mesh.addLoft([ring(black, 0.0135, 0.007), ring(tip, 0, 0)], sides: 6, paletteIndex: I.tyre)
            WildShape.ball(&mesh, c + SIMD3(x * 0.032, 0, 0) + aim * 0.012 + over * 0.01, SIMD3(0.0065, 0.008, 0.008), sides: 6, rings: 4, I.tyre)
        }
    }

    private static func sitting(_ mesh: inout MeshData, raise r: Float) {
        func mix(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD3<Float> { let p = a + (b - a) * r; return SIMD3(0, p.x, p.y) }
        let rump = SIMD3<Float>(0, 0.1, 0.1), back = mix(SIMD2(0.135, 0.03), SIMD2(0.18, 0.055)), chest = mix(SIMD2(0.115, -0.09), SIMD2(0.265, -0.015)), nape = mix(SIMD2(0.13, -0.15), SIMD2(0.335, -0.035))
        WildShape.body(&mesh, [(rump + SIMD3(0, -0.02, 0.085), 0, 0), (rump + SIMD3(0, -0.01, 0.06), 0.06, 0.065), (rump, 0.088, 0.095), (back, 0.08, 0.085), (chest, 0.058, 0.062), (nape, 0.036, 0.038)], sides: 9, I.balconyWood)
        WildShape.ball(&mesh, (chest + back) / 2 + SIMD3(0, -0.03 + 0.012 * r, -0.012 - 0.03 * r), SIMD3(0.052, 0.08, 0.05), along: chest - back, sides: 7, rings: 5, I.trimLight)
        mesh.addCapsule(from: nape, to: nape + SIMD3(0, 0.03, -0.028), radius: 0.034, sides: 8, paletteIndex: I.balconyWood)
        head(&mesh, at: nape + SIMD3(0, 0.035, -0.035), aim: SIMD3(0, -0.45 + 0.3 * r, -1), ears: SIMD3(0, 1, 0.75 - 0.65 * r))
        for x: Float in [-1, 1] {
            // Big thighs, the long hind feet flat on the ground.
            WildShape.ball(&mesh, SIMD3(x * 0.066, 0.085, 0.075), SIMD3(0.038, 0.078, 0.07), along: SIMD3(0, 0.5, -1), I.wallWood)
            mesh.addCapsule(from: SIMD3(x * 0.07, 0.016, 0.12), to: SIMD3(x * 0.068, 0.014, -0.02), radius: 0.017, sides: 6, paletteIndex: I.wallWood)
            WildShape.leg(&mesh, hip: chest + SIMD3(x * 0.03, -0.015, 0), foot: SIMD3(x * 0.026, 0.012, -0.1 - 0.02 * (1 - r)), bones: SIMD2(0.075 + 0.055 * r, 0.075 + 0.055 * r), bend: 1, thick: SIMD2(0.02, 0.011), I.balconyWood, I.wallWood)
        }
        tail(&mesh, SIMD3(0, 0.075, 0.185), SIMD3(0, 0.6, 1))
    }

    private static func tail(_ mesh: inout MeshData, _ p: SIMD3<Float>, _ along: SIMD3<Float>) {
        WildShape.ball(&mesh, p, SIMD3(0.022, 0.036, 0.02), along: along, sides: 6, rings: 5, I.frameWhite)
        WildShape.ball(&mesh, p + SIMD3(0, 0.009, -0.004), SIMD3(0.015, 0.036, 0.016), along: along, sides: 6, rings: 5, I.tyre)
    }

    /// One bound: stretched out (0), drawn together with the hind feet in front of the fore feet (0.5).
    private static func running(_ mesh: inout MeshData, phase: Float) {
        let a = phase * 2 * .pi, long = cos(a), high: Float = 0.175 + 0.045 * abs(long), pitch = 0.16 * sin(a)
        func at(_ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(0, high + y - z * pitch, z * (1 + 0.2 * long)) }
        let arch = 0.045 * max(-long, 0)
        WildShape.body(&mesh, [(at(-0.01, 0.2), 0, 0), (at(0, 0.17), 0.052, 0.055), (at(0.012 + arch * 0.6, 0.09), 0.074, 0.08), (at(0.012 + arch, -0.02), 0.066, 0.066), (at(0, -0.12), 0.056, 0.06), (at(0.025, -0.19), 0.035, 0.038)], sides: 9, I.balconyWood)
        WildShape.ball(&mesh, at(-0.032 + arch * 0.6, 0), SIMD3(0.048, 0.14 * (1 + 0.2 * long), 0.034), sides: 7, rings: 5, I.trimLight)
        mesh.addCapsule(from: at(0.022, -0.185), to: at(0.05, -0.22), radius: 0.033, sides: 8, paletteIndex: I.balconyWood)
        head(&mesh, at: at(0.055, -0.225), aim: SIMD3(0, -0.22, -1), ears: SIMD3(0, 0.62, 1))
        // Hind feet: they push from in front of the fore feet to far behind, and come back through the air. The fore feet touch between.
        for x: Float in [-1, 1] {
            let late = x * 0.035, h = phase + late, isBack = h - h.rounded(.down) < 0.5
            let hind = SIMD3(x * 0.052, isBack ? 0.025 + 0.045 * sin(h * 2 * .pi) : 0.012, 0.145 + 0.27 * cos(h * 2 * .pi)), hip = at(-0.01, 0.13) + SIMD3(x * 0.045, 0, 0)
            WildShape.leg(&mesh, hip: hip, foot: hind, bones: SIMD2(0.17, 0.19), bend: -1, thick: SIMD2(0.044, 0.013), I.wallWood, I.wallWood)
            mesh.addCapsule(from: hind, to: hind + SIMD3(0, isBack ? -0.035 : 0, isBack ? 0.06 : -0.075), radius: 0.0135, sides: 5, paletteIndex: I.wallWood)
            let f = phase + late * 2, isDown = f - f.rounded(.down) < 0.5, fore = SIMD3(x * 0.03, isDown ? 0.012 : 0.012 + 0.1 * sin((f - 0.5) * 2 * .pi).magnitude, -0.16 - 0.17 * cos(f * 2 * .pi))
            WildShape.leg(&mesh, hip: at(-0.025, -0.13) + SIMD3(x * 0.032, 0, 0), foot: fore, bones: SIMD2(0.12, 0.125), bend: 1, thick: SIMD2(0.026, 0.0105), I.balconyWood, I.wallWood)
        }
        tail(&mesh, at(0.02, 0.215), SIMD3(0, 0.9, 1))
    }
}
