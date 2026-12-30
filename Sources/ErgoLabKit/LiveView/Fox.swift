// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A fox that walks along the edge of a wood at dusk, at night and at dawn, stops to look at the rider and trots into the wood. Made up, always the same for a piece of the way (`WildAnimals`).
public enum Fox {
    /// Its way: over the open land to `edge` (m), from there into the wood.
    public struct Walk: Sendable, Equatable { public var track: WildTrack, edge: Float, own: Double }

    /// Seen up to this distance (m); it sets off when the rider is this near, stops to look, and leaves at the latest at the last one. One that would turn up nearer than `tooNear` is not shown.
    public static let range: Float = 230, starts: Float = 185, looks: Float = 66, leaves: Float = 34, tooNear: Float = 60, limit = 2
    static let off = 21.0...62.0, wayOff = 14.0, size: Float = 1.2

    /// From dusk to dawn in all seasons, not in rain.
    public static func isOut(sunElevation: Double, precipitation: PrecipitationKind) -> Bool { sunElevation < 4 && precipitation != .rain }

    /// None or one; `nil`: the heights are not there yet.
    static func walk(piece: Int, on land: WildLand) -> [Walk]? {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 53, 6_401))
        guard random.unit() < 0.6 else { return [] }
        let open: Set<LandClass> = [.meadow, .farmland], fields = open.union([.scrub, .forest])
        for _ in 0..<30 {
            let along = (Double(piece) + random.unit()) * WildAnimals.length, side = random.unit() < 0.5 ? -1.0 : 1.0, p = land.place(along, side * random.range(off.lowerBound, off.upperBound)), first = random.unit() * 2 * .pi, own = random.unit()
            guard along < land.route.totalMeters, land.isFree(p, on: open, clear: 1.5, way: wayOff) else { continue }
            func to(_ a: Double, _ r: Double) -> SIMD2<Double> { p + SIMD2(cos(a), sin(a)) * r }
            func isWood(_ q: SIMD2<Double>) -> Bool { land.ground.landClass(q) == .forest }
            // The nearest wood, deep enough to be gone in it.
            var wood: (turn: Double, far: Double)?
            for far in stride(from: 6.0, through: 26, by: 4) where wood == nil {
                for k in 0..<12 { let a = first + Double(k) * .pi / 6; if isWood(to(a, far)), isWood(to(a, far + 5)), isWood(to(a, far + 11)) { wood = (a, far); break } }
            }
            guard let wood else { continue }
            for turn in [1.65, -1.65, 2.2, -2.2] {
                // It comes along the edge, in a slight bend, and turns into the wood.
                let far = random.range(30, 38), bend = random.range(-3, 3), a = wood.turn + turn, across = SIMD2(-sin(a), cos(a))
                let walk: [SIMD2<Double>] = stride(from: far, to: 0, by: -3).map { (r: Double) in to(a, r) + across * (bend * sin(r / far * .pi)) } + [p]
                let into: [SIMD2<Double>] = [p, to(a + .pi, 2.5), to(wood.turn, wood.far * 0.5) + (to(a + .pi, 2) - p), to(wood.turn, wood.far + 3), to(wood.turn, wood.far + 11)]
                let line = walk.dropLast() + WildTrack.soften(into, times: 3)
                guard walk.allSatisfy({ land.isFree($0, on: open, clear: 1.2, way: wayOff) && land.hasNoLine(near: $0, 0.8) }),
                      line.dropFirst(walk.count - 1).allSatisfy({ land.isFree($0, on: fields, clear: 0, way: wayOff) && land.hasNoLine(near: $0, 0.6) }) else { continue }
                guard let atEdge = land.isSeen(p, along: along), let atFirst = land.isSeen(walk[0], along: along) else { return nil }
                guard atEdge, atFirst else { continue }
                guard let track = WildTrack.onGround(Array(line), step: 1.2, heightAt: land.ground.heightAt) else { return nil }
                guard track.places[0].y < Float(land.treeline) - 50, zip(track.places, track.places.dropFirst()).allSatisfy({ abs($1.y - $0.y) < 0.75 }) else { continue }
                return [Walk(track: track, edge: Float(zip(walk, walk.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }), own: own)]
            }
        }
        return []
    }

    // MARK: Behaviour

    public enum Mood: Sendable, Equatable { case walks, sniffs, looks, trots, isGone }
    static let walking: Float = 0.95, trotting: Float = 3.1
    /// Metres of one step cycle.
    static let walkStride: Float = 0.52, trotStride: Float = 0.92

    /// What it does now. (Not only a matter of the clock: it depends on where the rider is, and stays so.)
    public struct State: Sendable, Equatable {
        public var mood = Mood.walks, way: Float = 0, pace: Float = 0
        /// Seconds in this mood, and where it stops next.
        var since: Double = 0, stop: Float = 7
        /// Where it looks: to the side (radians, left), and up (from low over the ground, -1, to straight ahead, 0).
        public var side: Float = 0, up: Float = -0.25
        var phase: Float = 0
        public init() {}
    }

    /// `away`: metres to the rider; `bearing`: where the rider is, seen from the fox (a turn about the upright axis from where its body looks, left).
    public static func step(_ state: inout State, _ walk: Walk, dt: Double, away: Float, bearing: Float) {
        let dt = min(dt, 0.1), t = Float(dt), before = state.way
        state.since += dt
        func change(_ mood: Mood) { state.mood = mood; state.since = 0 }
        var side: Float = 0, up: Float = -0.25, wish: Float = 0
        switch state.mood {
        case .walks:
            if away < Self.looks { change(.looks); break }
            guard away < starts else { break }
            wish = walking
            side = 0.18 * sin(state.way * 0.7)
            if state.way >= min(state.stop, walk.edge) - 0.25 { change(.sniffs) }
        case .sniffs:
            // Nose to the ground, then a look around.
            if away < Self.looks { change(.looks); break }
            let u = Float(state.since)
            (side, up) = u < 2.6 ? (0.35 * sin(u * 2.1), -1) : (0.8 * sin((u - 2.6) * 0.9), 0.1)
            if u > 5.5 {
                if state.way < walk.edge - 0.5 { state.stop = min(state.way + 7 + 5 * sin(state.way * 3).magnitude, walk.edge); change(.walks) } else { state.since = 0 }
            }
        case .looks:
            (side, up) = (max(-1.45, min(1.45, bearing)), 0.12)
            if state.since > 3.6 || (away < leaves && state.since > 0.9) { change(.trots) }
        case .trots:
            wish = trotting
            // One more look back.
            if state.way < walk.edge, state.since > 1.2, state.since < 2.4 { (side, up) = (max(-1, min(1, bearing)), 0) }
            if state.way >= walk.track.length - 0.05 { change(.isGone) }
        case .isGone: return
        }
        state.pace += (wish - state.pace) * min(t * (wish > state.pace ? 2.2 : 5), 1)
        // It stops with all paws on the ground, that is after a quarter of a step.
        let isTrot = state.mood == .trots, length = isTrot ? trotStride : walkStride
        if wish == 0 {
            let rest = 0.25 - state.phase.truncatingRemainder(dividingBy: 0.25), need = rest > 0.2499 || rest < 0.002 ? 0 : rest * length
            state.pace = need > 0 ? max(state.pace, 0.3) : 0
            state.way += min(state.pace * t, need)
        } else { state.way += state.pace * t }
        state.way = min(state.way, walk.track.length)
        state.phase = (state.phase + (state.way - before) / length).truncatingRemainder(dividingBy: 1)
        state.side += (side - state.side) * min(t * 4.5, 1)
        state.up += (up - state.up) * min(t * 4, 1)
    }

    public struct Pose: Sendable, Equatable { public var position: SIMD3<Float>, orientation: simd_quatf, head: simd_quatf, frame: Int, clear: Float }
    /// The meshes of the body: walking and trotting; the head comes after them.
    public static let gaits = 12, frames = 2 * gaits
    public static func pose(_ state: State, _ walk: Walk, away: Float) -> Pose {
        let track = walk.track, ahead = track.ahead(state.way, reach: 0.6), isTrot = state.mood == .trots || state.mood == .isGone, clear = smoothstep(range, range - 50, away) * smoothstep(track.length - 0.5, track.length - 5, state.way)
        return Pose(position: track.place(state.way), orientation: WildTrack.orientation(ahead), head: simd_quatf(angle: state.side, axis: [0, 1, 0]) * simd_quatf(angle: state.up * 0.95, axis: [1, 0, 0]),
                    frame: (isTrot ? gaits : 0) + Int((state.phase * Float(gaits)).rounded()) % gaits, clear: state.mood == .isGone ? 0 : clear)
    }
    /// Where the rider is, seen from the fox: for `step`.
    public static func bearing(from pose: Pose, to rider: SIMD3<Float>) -> Float {
        let d = pose.orientation.inverse.act(rider - pose.position)
        return WildTrack.turn(d)
    }

    // MARK: Meshes (they look along -z)

    /// Where the head is fastened to the body.
    public static let neck = SIMD3<Float>(0, 0.375, -0.235) * size

    /// The body with legs and tail; the paws at y = 0. About 40 cm high at the shoulder, with a tail nearly as long as the body.
    public static func body(frame: Int) -> MeshData {
        typealias I = ObjectPalette.Index
        var mesh = MeshData()
        let isTrot = frame >= gaits, phase = Float(frame % gaits) / Float(gaits), bob: Float = isTrot ? 0.012 * cos(phase * 4 * .pi) : 0.004 * cos(phase * 4 * .pi)
        func at(_ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(0, y + bob, z) }
        // Slender: a deep chest, a drawn-in belly.
        WildShape.body(&mesh, [(at(0.355, 0.3), 0, 0), (at(0.352, 0.27), 0.05, 0.055), (at(0.345, 0.18), 0.072, 0.082), (at(0.35, 0.05), 0.066, 0.07), (at(0.338, -0.09), 0.073, 0.084), (at(0.337, -0.18), 0.071, 0.09), (at(0.352, -0.25), 0.05, 0.066), (at(0.365, -0.285), 0, 0)], sides: 9, I.wallBrick)
        // White below the throat and along the chest.
        WildShape.ball(&mesh, at(0.302, -0.215), SIMD3(0.046, 0.075, 0.05), along: SIMD3(0, 0.6, -1), I.frameWhite)
        WildShape.ball(&mesh, at(0.283, -0.07), SIMD3(0.043, 0.15, 0.03), I.trimLight)
        // Black stockings. Walking, one paw after the other; trotting, the opposite corners together.
        let carries: Float = isTrot ? 0.5 : 0.75, reach = (isTrot ? trotStride : walkStride) / size * carries / 2
        for (n, corner) in [SIMD2<Float>(-0.045, 0.2), SIMD2(-0.045, -0.175), SIMD2(0.045, 0.2), SIMD2(0.045, -0.175)].enumerated() {
            let own: Float = isTrot ? (n == 0 || n == 3 ? 0 : 0.5) : Float(n) * 0.25, isFront = corner.y < 0, foot = WildShape.step(phase + own, carries: carries)
            let hip = SIMD3(corner.x, 0.31 + bob, corner.y), paw = SIMD3(corner.x * 0.8, 0.022 + foot.lift * (isTrot ? 0.075 : 0.04), corner.y - foot.ahead * reach + (isFront ? 0 : 0.02))
            WildShape.leg(&mesh, hip: hip, foot: paw, bones: SIMD2(0.178, 0.178), bend: isFront ? 1 : -1, thick: isFront ? SIMD2(0.036, 0.0145) : SIMD2(0.047, 0.015), I.wallBrick, I.tyre)
            WildShape.ball(&mesh, paw + SIMD3(0, -0.004, -0.012), SIMD3(0.02, 0.031, 0.018), sides: 6, rings: 4, I.tyre)
        }
        // The brush: thick, held low and level, with a white tip; it swings a little.
        let sway = 0.035 * sin(phase * 2 * .pi), low: Float = isTrot ? 0.035 : 0
        func tail(_ y: Float, _ z: Float, _ share: Float) -> SIMD3<Float> { SIMD3(sway * share, y + bob + low * share, z) }
        WildShape.body(&mesh, [(tail(0.36, 0.265, 0), 0.02, 0.02), (tail(0.335, 0.33, 0.2), 0.033, 0.033), (tail(0.285, 0.43, 0.5), 0.056, 0.056), (tail(0.245, 0.53, 0.8), 0.062, 0.062), (tail(0.23, 0.585, 0.95), 0.054, 0.054)], sides: 8, I.wallBrick)
        WildShape.body(&mesh, [(tail(0.23, 0.58, 0.95), 0.0545, 0.0545), (tail(0.224, 0.63, 1.05), 0.038, 0.038), (tail(0.224, 0.675, 1.15), 0, 0)], sides: 8, I.frameWhite)
        return scaled(mesh)
    }

    /// Head and neck, fastened at the origin.
    public static func head() -> MeshData {
        typealias I = ObjectPalette.Index
        var mesh = MeshData()
        func at(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(x, y, z) }
        // Round about the place where it is fastened: nothing stands out of the back when it lowers its head.
        WildShape.body(&mesh, [(at(0, -0.004, 0.05), 0, 0), (at(0, -0.004, 0.034), 0.034, 0.036), (at(0, -0.002, 0.008), 0.046, 0.052), (at(0, 0.02, -0.035), 0.046, 0.054), (at(0, 0.055, -0.085), 0.04, 0.045)], sides: 8, I.wallBrick)
        // A broad skull that runs into a thin muzzle.
        WildShape.body(&mesh, [(at(0, 0.075, -0.055), 0, 0), (at(0, 0.075, -0.075), 0.045, 0.04), (at(0, 0.074, -0.115), 0.058, 0.048), (at(0, 0.064, -0.155), 0.043, 0.037), (at(0, 0.05, -0.19), 0.022, 0.022), (at(0, 0.042, -0.24), 0.0135, 0.0145), (at(0, 0.04, -0.252), 0, 0)], sides: 9, I.wallBrick)
        WildShape.ball(&mesh, at(0, 0.045, -0.253), SIMD3(0.0105, 0.01, 0.0095), sides: 6, rings: 4, I.tyre)
        // White cheeks and chin.
        WildShape.body(&mesh, [(at(0, 0.048, -0.09), 0.01, 0.005), (at(0, 0.04, -0.125), 0.046, 0.026), (at(0, 0.036, -0.165), 0.03, 0.021), (at(0, 0.031, -0.205), 0.0135, 0.01), (at(0, 0.032, -0.236), 0, 0)], sides: 8, I.frameWhite)
        for x: Float in [-1, 1] {
            // Large pointed ears, black behind and light inside.
            let root = [at(x * 0.012, 0.108, -0.098), at(x * 0.057, 0.09, -0.1), at(x * 0.042, 0.098, -0.075)], tip = at(x * 0.052, 0.188, -0.09)
            let inside = (root[0] + root[1] + root[2] + tip) / 4
            mesh.addFlatTriangle(root[0], root[1], tip, uv: ObjectPalette.uv(I.trimLight), awayFrom: inside)
            mesh.addFlatTriangle(root[1], root[2], tip, uv: ObjectPalette.uv(I.tyre), awayFrom: inside)
            mesh.addFlatTriangle(root[2], root[0], tip, uv: ObjectPalette.uv(I.tyre), awayFrom: inside)
            // Its eyes shine by night (a dark window has the colour of a lamp then).
            WildShape.ball(&mesh, at(x * 0.033, 0.079, -0.152), SIMD3(0.0075, 0.0075, 0.0075), sides: 6, rings: 4, I.windowLit)
        }
        return scaled(mesh)
    }
    private static func scaled(_ mesh: MeshData) -> MeshData { var mesh = mesh; mesh.positions = mesh.positions.map { $0 * size }; return mesh }
}
