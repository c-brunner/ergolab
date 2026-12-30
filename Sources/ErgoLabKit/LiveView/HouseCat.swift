// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A cat beside the wall of a house: it sits or lies there, walks along the wall now and then, and turns its head after the rider.
public struct HouseCat: Sendable, Equatable {
    /// The cell of the world of its house: a piece of the map can be made more than once.
    public var cell: SIMD2<Int>
    /// Its way along the wall, one point for about a metre, the direction away from the wall, and a number of its own (0 ..< 1).
    public var path: [SIMD3<Float>], outward: SIMD3<Float>, own: Float
    public var look: Int { Int(own * 997) % Self.looks }
    public var middle: SIMD3<Float> { path[path.count / 2] }

    public static let looks = 3
    /// The most that are drawn at once, from where on they are known, and from where on they cannot be seen (m). One that turns up nearer than `tooNear` stays hidden.
    public static let limit = 4, range: Float = 125, fades: Float = 105, tooNear: Float = 14
    static let reach = 32.0, perPiece = 6, offset = 0.58, speed: Float = 0.5, change: Float = 1.3
    /// The ground is drawn in triangles that can lie some centimetres above its height: its paws would be in the grass.
    static let lift: Float = 0.035

    /// By day and at dusk, when nothing falls from the sky.
    public static func isOut(sunElevation: Double, precipitation: PrecipitationKind) -> Bool { sunElevation > -5 && precipitation == .none }

    static func cats(homes: [BuildingMesh.Home], from start: Double, to end: Double, places: VillagePlaces) -> [HouseCat] {
        var found: [HouseCat] = []
        for home in homes where home.ring.count >= 3 && found.count < perPiece {
            var random = home.random(9_109)
            let middle = home.middle
            guard random.unit() < 0.3, let toWay = VillagePlaces.towardsWay(middle, route: places.route, from: start, to: end, within: reach + 8) else { continue }
            let own = Float(random.unit()), near = places.around(middle), shift = random.unit()
            guard !found.contains(where: { hypot(Double($0.middle.x) - middle.x, Double(-$0.middle.z) - middle.y) < 60 }) else { continue }
            let walls = home.ring.indices.compactMap { i -> (a: SIMD2<Double>, along: SIMD2<Double>, out: SIMD2<Double>, length: Double)? in
                let a = home.ring[i], d = home.ring[(i + 1) % home.ring.count] - a, length = simd_length(d)
                guard length > 3 else { return nil }
                let out = SIMD2(d.y, -d.x) / length
                return simd_dot(out, toWay) > 0.2 ? (a, d / length, out, length) : nil
            }.sorted { simd_dot($0.out, toWay) > simd_dot($1.out, toWay) }
            for wall in walls {
                // The longest free piece of the wall, up to 6 m.
                let count = Int(wall.length - 1), spots = (0...count).map { wall.a + wall.along * (0.5 + (wall.length - 1) * Double($0) / Double(count)) + wall.out * offset }
                var best = 0..<0, first = 0
                var heights: [Double?] = []
                for (n, p) in spots.enumerated() {
                    let height = near.isFree(p, radius: 0.3, wall: 0.12) ? near.heightAt(p.x, p.y) : nil
                    if height == nil || (n > first && abs(height! - heights[n - 1]!) > 0.3) { first = height == nil ? n + 1 : n }
                    heights.append(height)
                    if n + 1 - first > best.count { best = first..<(n + 1) }
                }
                guard best.count >= 2 else { continue }
                let some = min(best.count, 6), from = best.lowerBound + Int(shift * Double(best.count - some + 1))
                let path = (from..<(from + some)).map { SIMD3(Float(spots[$0].x), Float(heights[$0]!) + lift, Float(-spots[$0].y)) }
                guard places.route.distanceToRoute(east: Double(path[0].x), north: Double(-path[0].z), limit: reach) < reach else { continue }
                found.append(HouseCat(cell: SIMD2(Int((middle.x / 8).rounded(.down)), Int((middle.y / 8).rounded(.down))), path: path, outward: SIMD3(Float(wall.out.x), 0, Float(-wall.out.y)), own: own))
                break
            }
        }
        return found
    }

    // MARK: What it does

    /// Steps between resting (0) and standing.
    static let steps = 6, stride = 8, strideLength: Float = 0.42
    public struct Pose: Sendable, Equatable {
        public var position: SIMD3<Float>, heading: simd_quatf
        /// It lies (or sits) when it rests.
        public var lies: Bool
        /// 0: rests ... 1: stands.
        public var rise: Float
        /// Metres walked, while it walks.
        public var walked: Float?
        /// Which of `HouseCat.bodies`, and which of `HouseCat.tails`.
        public var body: Int { walked.map { 2 * steps + Int(($0 / strideLength - ($0 / strideLength).rounded(.down)) * Float(stride)) % stride } ?? tail }
        public var tail: Int { (lies ? steps : 0) + min(Int((rise * Float(steps - 1)).rounded()), steps - 1) }
        /// Where the neck and the root of the tail are, from its place on the ground.
        public var neck: SIMD3<Float> { bones(lies: lies, rise: rise).neck }
        public var root: SIMD3<Float> { bones(lies: lies, rise: rise).root }
    }

    private static func yaw(_ d: SIMD3<Float>) -> Float { atan2(-d.x, -d.z) }
    /// The place on the path so many metres from its start.
    private func place(_ metres: Float) -> SIMD3<Float> {
        var left = metres
        for (a, b) in zip(path, path.dropFirst()) { let d = simd_distance(a, b); if left <= d { return a + (b - a) * (max(left, 0) / max(d, 0.01)) }; left -= d }
        return path[path.count - 1]
    }

    /// It rests at one end for half a minute or longer, gets up, walks to the other end, rests there, and comes back.
    public func pose(time: Double) -> Pose {
        let length = zip(path, path.dropFirst()).reduce(Float(0)) { $0 + simd_distance($1.0, $1.1) }, walk = length / Self.speed, rests = (25 + 30 * own, 60 - 25 * own)
        let change = Self.change, round = rests.0 + rests.1 + 2 * walk + 4 * change
        var t = Float((time + Double(own) * 500).truncatingRemainder(dividingBy: Double(round))), isBack = false
        if t >= rests.0 + walk + 2 * change { t -= rests.0 + walk + 2 * change; isBack = true }
        let rest = isBack ? rests.1 : rests.0, begin: Float = isBack ? length : 0, sign: Float = isBack ? -1 : 1, along = simd_normalize((path[path.count - 1] - path[0]) * SIMD3(1, 0, 1)) * sign
        // Sitting it looks away from the wall, lying it lies along it. (What it does at an end stays the same.)
        let lies = isBack ? own > 0.35 : own > 0.7, liesNext = isBack ? own > 0.7 : own > 0.35
        func resting(_ lies: Bool, _ along: SIMD3<Float>) -> SIMD3<Float> { lies ? along + outward * 0.15 : outward + along * (own - 0.5) }
        func turned(_ from: SIMD3<Float>, _ to: SIMD3<Float>, _ share: Float) -> simd_quatf {
            let a = Self.yaw(from), d = remainder(Self.yaw(to) - a, 2 * .pi)
            return simd_quatf(angle: a + d * smoothstep(0, 1, share), axis: [0, 1, 0])
        }
        // (It lies down as it came, so it gets up looking the way it came from and turns.)
        let before = resting(lies, -along), after = resting(liesNext, along)
        if t < rest { return Pose(position: place(begin), heading: turned(before, before, 0), lies: lies, rise: 0, walked: nil) }
        t -= rest
        if t < change { return Pose(position: place(begin), heading: turned(before, along, t / change), lies: lies, rise: smoothstep(0, 0.6, t / change), walked: nil) }
        t -= change
        if t < walk { return Pose(position: place(begin + sign * t * Self.speed), heading: turned(along, along, 0), lies: lies, rise: 1, walked: t * Self.speed) }
        t = min(t - walk, change)
        return Pose(position: place(begin + sign * length), heading: turned(along, after, t / change), lies: liesNext, rise: 1 - smoothstep(0.4, 1, t / change), walked: nil)
    }

    /// Where it wants to look: turn to the left and up (radians) from straight ahead. It watches a rider who comes near, else it looks around slowly.
    public func gaze(_ pose: Pose, rider: SIMD3<Float>, time: Double) -> SIMD2<Float> {
        let slow = Float(time.truncatingRemainder(dividingBy: 10_000)) * 0.23 + own * 40, idle = SIMD2(pose.walked == nil ? 0.5 * tanh(3 * sin(slow)) : 0, 0.05 * sin(slow * 1.7))
        let d = pose.heading.inverse.act(rider + SIMD3(0, 1.2, 0) - pose.position - pose.neck), away = simd_length(d), watches = smoothstep(38, 28, away)
        guard watches > 0 else { return idle }
        let turn = atan2(-d.x, -d.z), most: Float = pose.walked == nil ? 1.25 : 0.7
        // (It cannot look behind itself: then it looks ahead again.)
        let share = watches * smoothstep(2.7, 2.1, abs(turn))
        return idle * (1 - share) + SIMD2(min(max(turn, -most), most), min(max(atan2(d.y, hypot(d.x, d.z)), -0.3), 0.5)) * share
    }
    /// The head follows with the speed of a head.
    public static func follow(_ now: SIMD2<Float>, _ wanted: SIMD2<Float>, dt: Double) -> SIMD2<Float> {
        let d = wanted - now, most = Float(min(dt, 0.1)) * 2.4, share = 1 - exp(-Float(dt) * 5), length = simd_length(d)
        return now + (length * share > most ? d / length * most : d * share)
    }
    /// The tail sways (radians to the side), more while it walks; at rest only now and then.
    public func sway(_ pose: Pose, time: Double) -> Float {
        let t = Float(time.truncatingRemainder(dividingBy: 10_000)), now = 0.25 + 0.75 * smoothstep(0, 0.8, sin(t * 0.37 + own * 20))
        return pose.rise * 0.16 * sin(t * 2.2) + (1 - pose.rise) * 0.2 * now * sin(t * 1.6 + own * 9)
    }

    /// What becomes of a cat that is there when its piece of the map was made again. `next`: the cat of its cell now.
    public static func after(_ cat: HouseCat, next: HouseCat?, away: Float) -> HouseCat? { away >= range ? nil : away >= fades ? next : cat }
    public static func clear(away: Float) -> Float { smoothstep(fades, 80, away) }

    // MARK: Meshes (it looks along -z, its paws at y = 0)

    private struct Bones {
        var hip, chest, neck, root: SIMD3<Float>, shoulder, elbow, paw, thigh, knee, heel, foot: SIMD3<Float>
        func mixed(_ o: Bones, _ t: Float) -> Bones {
            func m(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { a + (b - a) * t }
            return Bones(hip: m(hip, o.hip), chest: m(chest, o.chest), neck: m(neck, o.neck), root: m(root, o.root), shoulder: m(shoulder, o.shoulder), elbow: m(elbow, o.elbow), paw: m(paw, o.paw),
                         thigh: m(thigh, o.thigh), knee: m(knee, o.knee), heel: m(heel, o.heel), foot: m(foot, o.foot))
        }
    }
    private static let stands = Bones(hip: [0, 0.215, 0.13], chest: [0, 0.21, -0.12], neck: [0, 0.27, -0.185], root: [0, 0.25, 0.2], shoulder: [0.045, 0.18, -0.13], elbow: [0.045, 0.1, -0.105], paw: [0.04, 0.015, -0.135],
                                      thigh: [0.045, 0.19, 0.14], knee: [0.05, 0.12, 0.09], heel: [0.045, 0.075, 0.185], foot: [0.045, 0.015, 0.15])
    private static let sits = Bones(hip: [0, 0.105, 0.09], chest: [0, 0.225, -0.045], neck: [0, 0.31, -0.08], root: [0, 0.045, 0.165], shoulder: [0.042, 0.19, -0.075], elbow: [0.042, 0.11, -0.075], paw: [0.034, 0.015, -0.115],
                                    thigh: [0.07, 0.095, 0.075], knee: [0.085, 0.09, 0.0], heel: [0.075, 0.025, 0.11], foot: [0.08, 0.015, -0.035])
    private static let lies = Bones(hip: [0, 0.085, 0.13], chest: [0, 0.09, -0.11], neck: [0, 0.155, -0.16], root: [0, 0.045, 0.21], shoulder: [0.055, 0.07, -0.13], elbow: [0.06, 0.025, -0.1], paw: [0.042, 0.017, -0.255],
                                    thigh: [0.075, 0.075, 0.11], knee: [0.09, 0.07, 0.04], heel: [0.085, 0.02, 0.15], foot: [0.09, 0.016, 0.01])
    private static func bones(lies isLying: Bool, rise: Float) -> Bones { (isLying ? lies : sits).mixed(stands, rise) }

    private typealias I = ObjectPalette.Index
    /// Grey, black with a white chest, ginger. (No colours that turn white in winter.)
    private static let coats = [(I.rockDark, I.post), (I.tyre, I.frameWhite), (I.skin, I.frameWhite)]

    /// How many `bodies` there are: the number of the head in a list of bodies, head and tails.
    public static let headMesh = 2 * steps + stride
    /// Sitting up in `steps`, lying up in `steps`, then `stride` steps of a walk.
    public static func bodies(look: Int) -> [MeshData] {
        let rises = (0..<2 * steps).map { body(bones(lies: $0 >= steps, rise: Float($0 % steps) / Float(steps - 1)), walk: nil, look: look) }
        return rises + (0..<stride).map { body(stands, walk: Float($0) / Float(stride) * 2 * .pi, look: look) }
    }
    private static func body(_ b: Bones, walk: Float?, look: Int) -> MeshData {
        let (coat, second) = coats[look % coats.count]
        var mesh = MeshData()
        func blob(_ c: SIMD3<Float>, _ r: SIMD3<Float>, _ along: SIMD3<Float>, _ colour: Int, _ sides: Int = 8, _ rings: Int = 5) {
            let axis = simd_normalize(along), right = SIMD3<Float>(1, 0, 0)
            mesh.addEllipsoid(center: c, radii: r, axisX: right, axisY: axis, axisZ: simd_normalize(simd_cross(right, axis)), sides: sides, rings: rings, paletteIndex: colour)
        }
        mesh.addLimb(from: b.hip, to: b.chest, radii: [SIMD2(0.068, 0.074), SIMD2(0.08, 0.084), SIMD2(0.076, 0.08), SIMD2(0.062, 0.072)], sides: 9, paletteIndex: coat)
        mesh.addLimb(from: b.chest, to: b.neck + (b.neck - b.chest) * 0.15, radii: [SIMD2(0.06, 0.066), SIMD2(0.048, 0.05)], sides: 7, paletteIndex: coat, roundA: false, roundB: true)
        blob(b.chest + SIMD3(0, -0.012, -0.03), SIMD3(0.042, 0.06, 0.045), b.neck - b.chest, second, 7, 5)
        for side: Float in [-1, 1] {
            let m = SIMD3<Float>(side, 1, 1)
            // Walking: the legs swing one after the other, the hind paw a quarter of a stride before the front paw of its side.
            func swung(_ paw: SIMD3<Float>, _ shift: Float) -> SIMD3<Float> {
                guard let walk else { return paw }
                let a = walk + shift + (side > 0 ? .pi : 0)
                return paw + SIMD3(0, 0.035 * max(0, cos(a)), -0.075 * sin(a))
            }
            let front = swung(b.paw, 0), hind = swung(b.foot, .pi / 2), pull = (front - b.paw) * SIMD3(0, 0.4, 0.45), push = (hind - b.foot) * SIMD3(0, 0.7, 0.8)
            mesh.addCapsule(from: b.shoulder * m, to: (b.elbow + pull) * m, radius: 0.027, sides: 6, paletteIndex: coat)
            mesh.addCapsule(from: (b.elbow + pull) * m, to: front * m, radius: 0.021, sides: 6, paletteIndex: coat, rounded: false)
            blob((front + SIMD3(0, 0, -0.012)) * m, SIMD3(0.02, 0.03, 0.016), SIMD3(0, 0, -1), second, 6, 4)
            blob((b.thigh * 0.55 + b.knee * 0.45) * m, SIMD3(0.034, 0.07, 0.05), b.knee - b.thigh, coat, 7, 5)
            mesh.addCapsule(from: b.knee * m, to: (b.heel + push) * m, radius: 0.023, sides: 6, paletteIndex: coat)
            mesh.addCapsule(from: (b.heel + push) * m, to: hind * m, radius: 0.019, sides: 6, paletteIndex: coat, rounded: false)
            blob((hind + SIMD3(0, 0, -0.015)) * m, SIMD3(0.02, 0.035, 0.016), SIMD3(0, 0, -1), second, 6, 4)
        }
        return mesh
    }

    /// The head from the end of the neck.
    public static func head(look: Int) -> MeshData {
        let (coat, second) = coats[look % coats.count]
        var mesh = MeshData()
        mesh.addEllipsoid(center: [0, 0.03, -0.035], radii: [0.062, 0.054, 0.06], sides: 10, rings: 7, paletteIndex: coat)
        mesh.addEllipsoid(center: [0, 0.012, -0.085], radii: [0.028, 0.021, 0.022], sides: 7, rings: 5, paletteIndex: second)
        mesh.addEllipsoid(center: [0, 0.022, -0.106], radii: [0.008, 0.006, 0.006], sides: 5, rings: 3, paletteIndex: I.wallPink)
        for side: Float in [-1, 1] {
            mesh.addLimb(from: [side * 0.034, 0.06, -0.032], to: [side * 0.044, 0.108, -0.036], radii: [SIMD2(0.026, 0.014), SIMD2(0.004, 0.003)], sides: 5, paletteIndex: coat, roundA: false, roundB: false)
            mesh.addEllipsoid(center: [side * 0.025, 0.038, -0.086], radii: [0.0105, 0.0105, 0.007], sides: 6, rings: 4, paletteIndex: I.flowerYellow)
            mesh.addEllipsoid(center: [side * 0.0255, 0.038, -0.0915], radii: [0.004, 0.0085, 0.004], sides: 5, rings: 3, paletteIndex: I.tyre)
        }
        return mesh
    }

    /// The tail from its root: around the paws on the ground at rest, up in the air while it walks. In the order of the first `bodies`.
    public static func tails(look: Int) -> [MeshData] {
        let rest: [SIMD3<Float>] = [[0, 0, 0], [0.05, -0.02, 0.055], [0.12, -0.026, 0.05], [0.165, -0.026, -0.01], [0.17, -0.026, -0.08]], up: [SIMD3<Float>] = [[0, 0, 0], [0, 0.04, 0.05], [0, 0.11, 0.08], [0, 0.18, 0.08], [0, 0.24, 0.05]]
        return (0..<2 * steps).map { n in
            let t = Float(n % steps) / Float(steps - 1), line = zip(rest, up).map { $0 + ($1 - $0) * t }
            var mesh = MeshData()
            for (k, (a, b)) in zip(line, line.dropFirst()).enumerated() { mesh.addCapsule(from: a, to: b, radius: 0.018 - Float(k) * 0.0015, sides: 6, paletteIndex: k == 3 ? coats[look % coats.count].1 : coats[look % coats.count].0) }
            return mesh
        }
    }
}
