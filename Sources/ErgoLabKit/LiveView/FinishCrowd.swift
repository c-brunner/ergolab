// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// People who wait at the finish and cheer when the rider comes, and flags in plain colours along the last metres. Made up, always the same for a course.
/// Everything is drawn in a few meshes around `origin`: groups of people with some positions of the arms, and all flags with some shapes of the cloth.
public enum FinishCrowd {
    public struct Person: Sendable, Equatable {
        public var foot: SIMD3<Float>
        /// A turn about the upright axis (it looks along -z), the clothes, a number of its own (0 ..< 1).
        public var turn: Float, look: Int, own: Float
    }
    public struct Flag: Sendable, Equatable { public var foot: SIMD3<Float>, colour: Int, own: Float }
    public struct Scene: Sendable, Equatable {
        public var people: [Person] = [], flags: [Flag] = []
        public var origin: SIMD3<Float> { people.first?.foot ?? flags.first?.foot ?? .zero }
        public var isEmpty: Bool { people.isEmpty && flags.isEmpty }
    }

    public static let groups = 6, poses = 4, shapes = 8
    /// The people stand along the last metres of the ride and a little behind the line; they cheer when the rider is as near as this (m).
    static let stretch = 46.0, beyond = 7.0
    public static let cheer = 130.0, sight = 520.0

    public static func clear(ahead: Double) -> Float { smoothstep(Float(sight), Float(sight) - 120, Float(ahead)) }
    /// By day and in the evening, also in snowfall, not in the rain of a thunderstorm or by night.
    public static func come(sunElevation: Double, precipitation: PrecipitationKind) -> Bool { sunElevation > -5 && precipitation != .rain }

    /// `isFree`: no water, no house, no other road there. `heightAt`: the drawn ground. `nil`: a height is not known yet.
    public static func scene(route: LocalRoute, halfWidth: Double, roadHeight: Double, isFree: (_ east: Double, _ north: Double) -> Bool, heightAt: (_ east: Double, _ north: Double) -> Double?) -> Scene? {
        guard route.totalMeters > 200 else { return Scene() }
        var random = DeterministicRandom(seed: DeterministicRandom.seed(Int(route.totalMeters), 3, 8_807)), scene = Scene()
        let end = route.totalMeters, post = Double(FinishGate.postOffset(halfRoad: Float(halfWidth)))
        func place(_ along: Double, _ lateral: Double) -> SIMD2<Double> {
            let s = min(along, end), t = route.tangent(at: s < end ? s : end - 1)
            return route.point(at: s) + t * (along - s) + SIMD2(t.y, -t.x) * lateral
        }
        /// The ground under a place, when somebody can stand there: `nil` in the outer optional means not known yet.
        func ground(_ p: SIMD2<Double>, _ along: Double, _ lateral: Double) -> Double?? {
            guard isFree(p.x, p.y), route.distanceToRoute(east: p.x, north: p.y) > halfWidth + 0.7 || along > end, abs(along - end) > 1.2 || abs(abs(lateral) - post) > 0.8 else { return .some(nil) }
            guard let h = heightAt(p.x, p.y), let beside = heightAt(p.x + 0.8, p.y), let behind = heightAt(p.x, p.y + 0.8) else { return nil }
            // (Not on a slope, not below a bridge or above a cutting.)
            guard abs(beside - h) < 0.45, abs(behind - h) < 0.45, abs(h - roadHeight) < 3.5 else { return .some(nil) }
            return .some(h)
        }
        for side in [-1.0, 1] {
            // The front row stands close, the second one behind the gaps.
            for row in 0..<2 {
                var along = end - stretch + random.range(0, 1.5) + (row == 1 ? 14 : 0)
                while along < end + beyond {
                    let lateral = side * (halfWidth + 1.2 + Double(row) * 0.95 + random.range(-0.12, 0.2)), p = place(along, lateral), own = random.unit(), look = Int(random.unit() * 1000), step = random.range(0.75, 2.3)
                    // They look at the road, and a little towards the one who comes.
                    let t = route.tangent(at: min(along, end - 1)), view = SIMD2(-t.y, t.x) * side - t * random.range(0.2, 0.8)
                    guard let here = ground(p, along, lateral) else { return nil }
                    if let h = here { scene.people.append(Person(foot: SIMD3(Float(p.x), Float(h), Float(-p.y)), turn: Float(atan2(-view.x, view.y)), look: look, own: Float(own))) }
                    along += step
                }
            }
            for n in 0..<4 {
                let along = end - 6 - Double(n) * 11, lateral = side * (halfWidth + 3.6), p = place(along, lateral), own = random.unit()
                guard let here = ground(p, along, lateral) else { return nil }
                if let h = here { scene.flags.append(Flag(foot: SIMD3(Float(p.x), Float(h), Float(-p.y)), colour: n, own: Float(own))) }
            }
        }
        return scene
    }

    /// Which positions of the arms a group shows: still, or a wave that runs up and down, with a bounce (m).
    public static func pose(group: Int, time: Double, cheers: Bool) -> (index: Int, bounce: Float) {
        guard cheers else { return (0, 0) }
        let t = time / (0.46 + 0.05 * Double(group % 3)) + Double(group) * 0.37, share = t - t.rounded(.down)
        return ([1, 2, 3, 2][min(Int(share * 4), 3)], 0.07 * Float(max(sin(share * 2 * .pi), 0)))
    }
    public static func shape(time: Double) -> Int { Int((time * 9).truncatingRemainder(dividingBy: Double(shapes))) }

    private typealias I = ObjectPalette.Index
    /// The people of a group (every sixth one) with their arms in a position.
    public static func people(_ scene: Scene, group: Int, pose: Int, isCold: Bool = false) -> MeshData {
        var mesh = MeshData()
        for (n, person) in scene.people.enumerated() where n % groups == group { add(person, pose: pose, isCold: isCold, origin: scene.origin, into: &mesh) }
        return mesh
    }

    static func add(_ person: Person, pose: Int, isCold: Bool, origin: SIMD3<Float>, into mesh: inout MeshData) {
        let turn = simd_quatf(angle: person.turn, axis: [0, 1, 0]), tall: Float = 0.9 + 0.17 * person.own - (person.look % 9 == 0 ? 0.35 : 0)
        func at(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { person.foot - origin + turn.act(SIMD3(x, y, z) * tall) }
        func limb(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ r: Float, _ colour: Int) { mesh.addCapsule(from: a, to: b, radius: r * tall, sides: 6, paletteIndex: colour) }
        let tops = [I.flowerRed, I.flowerBlue, I.flowerYellow, I.frameWhite, I.shutterGreen, I.roofOrange, I.flowerPink, I.post], legs = [I.post, I.shutterBrown, I.window, I.wallBeige], hairs = [I.shutterBrown, I.tyre, I.wallWood, I.metal]
        let top = tops[person.look % tops.count], leg = legs[person.look / 8 % legs.count], hair = hairs[person.look / 32 % hairs.count]
        // Some clap in front of the chest, the others throw up their arms.
        let claps = person.look / 128 % 5 < 2, share = [Float(0), 0.35, 0.7, 1][pose]
        for x: Float in [-1, 1] {
            limb(at(x * 0.09, 0.88, 0), at(x * 0.11, 0.08, 0.01), 0.07, leg)
            limb(at(x * 0.11, 0.05, 0.03), at(x * 0.12, 0.05, -0.12), 0.05, I.tyre)
            let shoulder = SIMD3<Float>(x * 0.2, 1.4, 0), elbow: SIMD3<Float>, hand: SIMD3<Float>
            if pose == 0 { elbow = SIMD3(x * 0.27, 1.12, 0.03); hand = SIMD3(x * 0.25, 0.87, -0.06) }
            else if claps { elbow = SIMD3(x * 0.3, 1.16, -0.12); hand = SIMD3(x * (0.2 - 0.17 * share), 1.3, -0.36) }
            else { elbow = SIMD3(x * (0.4 - 0.08 * share), 1.35 + 0.25 * share, -0.06); hand = SIMD3(x * (0.45 - 0.12 * share), 1.6 + 0.3 * share, -0.1) }
            let e = at(elbow.x, elbow.y, elbow.z), h = at(hand.x, hand.y, hand.z)
            limb(at(shoulder.x, shoulder.y, shoulder.z), e, 0.052, top)
            limb(e, h, 0.04, isCold ? top : I.skin)
        }
        mesh.addEllipsoid(center: at(0, 1.18, 0), radii: SIMD3(0.19, 0.33, 0.125) * tall, axisX: turn.act(SIMD3(1, 0, 0)), axisY: SIMD3(0, 1, 0), axisZ: turn.act(SIMD3(0, 0, 1)), sides: 8, rings: 6, paletteIndex: top)
        limb(at(0, 1.4, 0), at(0, 1.55, 0), 0.05, I.skin)
        mesh.addEllipsoid(center: at(0, 1.66, -0.01), radii: SIMD3(0.09, 0.12, 0.105) * tall, sides: 8, rings: 6, paletteIndex: I.skin)
        mesh.addEllipsoid(center: at(0, 1.705, 0.02), radii: SIMD3(0.1, 0.1, 0.105) * tall, sides: 8, rings: 6, paletteIndex: isCold ? tops[(person.look / 3) % tops.count] : hair)
    }

    static let pole: Float = 5.2, cloth = SIMD2<Float>(1.7, 1.05)
    /// All flags, their cloth in one of the shapes of a wave that runs through it.
    public static func flags(_ scene: Scene, shape: Int) -> MeshData {
        var mesh = MeshData()
        let colours = [I.flowerRed, I.flowerYellow, I.flowerBlue, I.shutterGreen], wind = simd_normalize(SIMD3<Float>(0.8, 0, 0.6)), across = SIMD3<Float>(-wind.z, 0, wind.x), parts = 8
        for flag in scene.flags {
            let foot = flag.foot - scene.origin, top = foot + SIMD3(0, pole, 0), uv = ObjectPalette.uv(colours[flag.colour % colours.count])
            mesh.addCapsule(from: foot - SIMD3(0, 0.2, 0), to: top, radius: 0.035, sides: 6, paletteIndex: I.frameWhite)
            func at(_ k: Int, _ v: Float) -> SIMD3<Float> {
                let u = Float(k) / Float(parts), wave = sin(u * 7 - Float(shape) / Float(shapes) * 2 * .pi + flag.own * 6) * 0.16 * u.squareRoot()
                return top + wind * (0.05 + u * cloth.x * 0.96) + across * wave - SIMD3(0, 0.08 + v * cloth.y + 0.12 * u * u, 0)
            }
            for k in 0..<parts {
                let a = at(k, 0), b = at(k + 1, 0), c = at(k + 1, 1), d = at(k, 1), middle = (a + c) / 2
                // (Both sides are seen.)
                for side: Float in [-1, 1] { mesh.addFlatQuad(a, b, c, d, uv: uv, awayFrom: middle + across * side) }
            }
        }
        return mesh
    }
}
