// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A few hens and a rooster beside a farm. They scratch and peck, walk about, and run aside a little when the rider comes close.
public struct Chickens: Sendable {
    /// Where a flock lives: a round place that was checked, so none of them ever leaves it.
    public struct Yard: Sendable, Equatable {
        public var cell: SIMD2<Int>, centre: SIMD3<Float>
        /// How the ground rises towards the east and the north.
        public var slope: SIMD2<Float>, own: UInt64
    }
    public static let limit = 2, range: Float = 160, fades: Float = 135, tooNear: Float = 18
    /// The place (m), and from where on they run from the rider.
    public static let radius: Float = 3.4, shy: Float = 13
    static let reach = 50.0, perPiece = 3, run: Float = 1.7, walk: Float = 0.33

    /// By day in dry weather; not in winter.
    public static func areOut(sunElevation: Double, season: LiveSeason, precipitation: PrecipitationKind) -> Bool { sunElevation > 1 && season != .winter && precipitation == .none }

    /// Beside farm houses, barns and stables; most maps know few of them, so also beside some houses at the edge of a village, with grass or fields around and few neighbours.
    static func yards(farms: [[SIMD2<Double>]], homes: [BuildingMesh.Home], from start: Double, to end: Double, snowLine: Double, places: inout VillagePlaces) -> [Yard] {
        var found: [Yard] = []
        for (n, ring) in (farms + homes.map(\.ring)).enumerated() where ring.count >= 3 && found.count < perPiece {
            let middle = ring.reduce(SIMD2<Double>(), +) / Double(ring.count)
            var random = DeterministicRandom(seed: DeterministicRandom.seed(Int((middle.x * 10).rounded()), Int((middle.y * 10).rounded()), 9_113))
            guard random.unit() < (n < farms.count ? 0.85 : 0.35), let toWay = VillagePlaces.towardsWay(middle, route: places.route, from: start, to: end, within: reach),
                  !found.contains(where: { hypot(Double($0.centre.x) - middle.x, Double(-$0.centre.z) - middle.y) < 150 }) else { continue }
            let near = places.around(middle, 45)
            if n >= farms.count {
                let green = (0..<8).count { let a = Double($0) * .pi / 4, land = places.landClass(middle + SIMD2(cos(a), sin(a)) * 40); return land == .meadow || land == .farmland }
                guard green >= 3, near.houses.count <= 9 else { continue }
            }
            let own = random.next(), first = atan2(toWay.y, toWay.x)
            for turn in [0.0, 0.5, -0.5, 1.0, -1.0, 1.5, -1.5, 2.0, -2.0] {
                let out = SIMD2(cos(first + turn), sin(first + turn)), edge = ring.map { simd_dot($0 - middle, out) }.max() ?? 0, room = Double(radius) + 0.25, p = middle + out * (edge + room + 0.5)
                guard near.isFree(p, radius: room), let plane = near.plane(p, radius: room, steep: 0.2, rough: 0.12), plane.height < snowLine else { continue }
                // (Land is known by cells: the edge of a field can run through the place.)
                guard (0..<6).allSatisfy({ let a = Double($0) * .pi / 3; return near.isFree(p + SIMD2(cos(a), sin(a)) * (room - 0.3), radius: 0.2) }) else { continue }
                found.append(Yard(cell: SIMD2(Int((middle.x / 8).rounded(.down)), Int((middle.y / 8).rounded(.down))), centre: SIMD3(Float(p.x), Float(plane.height), Float(-p.y)), slope: SIMD2(Float(plane.slope.x), Float(plane.slope.y)), own: own))
                places.things.append((p, room))
                break
            }
        }
        return found
    }

    // MARK: What they do

    enum Act: Sendable { case stand, peck, scratch, walk, run }
    public struct Bird: Sendable {
        /// 0: the rooster.
        public var look: Int
        /// East and south of the middle of the yard (m), where it looks (radians about y), metres walked.
        public var place: SIMD2<Float>, heading: Float, walked: Float = 0
        var act = Act.stand, age: Float = 0, lasts: Float, target = SIMD2<Float>(), rest: Float = 0
        /// Which of `Chickens.meshes(look:)`.
        public var frame: Int {
            switch act {
            case .stand: return 0
            case .peck:
                // Down, a few times to the ground, up again.
                let deep = smoothstep(0, 0.25, age) * smoothstep(lasts, lasts - 0.3, age) * (0.72 + 0.28 * cos(age * 11))
                return min(Int((deep * 3).rounded()), 3)
            case .scratch: return Int(age * 5) % 4 < 2 ? 8 : 9
            case .walk, .run: return 4 + Int(walked / 0.055) % 4
            }
        }
    }
    public let yard: Yard
    public private(set) var birds: [Bird] = []
    private var random: DeterministicRandom

    public init(yard: Yard) {
        self.yard = yard
        random = DeterministicRandom(seed: yard.own)
        let hens = 4 + Int(random.unit() * 3), turn = random.range(0, 6), kind = Int(random.unit() * 3)
        for n in 0...hens {
            let a = turn + Double(n) * 2.4, r = 0.4 + 2.2 * (Double(n) / Double(hens)).squareRoot()
            // (Most hens of a flock are of one kind.)
            birds.append(Bird(look: n == 0 ? 0 : 1 + (random.unit() < 0.7 ? kind : Int(random.unit() * 3)), place: SIMD2(Float(r * cos(a)), Float(r * sin(a))), heading: Float(random.range(0, 6)), lasts: Float(random.range(0.2, 2))))
        }
    }

    public func position(_ bird: Bird) -> SIMD3<Float> { yard.centre + SIMD3(bird.place.x, yard.slope.x * bird.place.x - yard.slope.y * bird.place.y, bird.place.y) }

    public mutating func step(_ dt: Double, rider: SIMD3<Float>) {
        let dt = Float(min(max(dt, 0), 0.1)), danger = SIMD2(rider.x - yard.centre.x, rider.z - yard.centre.z)
        for n in birds.indices {
            var bird = birds[n]
            bird.age += dt
            bird.rest = max(bird.rest - dt, 0)
            let from = bird.place - danger, away = simd_length(from)
            if bird.act != .run, bird.rest == 0, away < Self.shy, away > 0.01 {
                // A few steps away from the rider, each a little differently, but not out of the yard.
                let aside = Float(random.range(-0.7, 0.7)), d = from / away, way = SIMD2(d.x - d.y * aside, d.y + d.x * aside)
                bird.target = Self.inside(bird.place + way * Float(random.range(1.3, 2.4)))
                (bird.act, bird.age, bird.lasts, bird.rest) = (.run, 0, 2.2, Float(random.range(2.5, 5)))
            }
            switch bird.act {
            case .walk, .run:
                let d = bird.target - bird.place, left = simd_length(d), isRun = bird.act == .run
                if left < 0.06 || bird.age > bird.lasts { next(&bird, near: away) } else {
                    let turn = remainder(atan2(-d.x, -d.y) - bird.heading, 2 * .pi), most = (isRun ? 9 : 3.5) * dt
                    bird.heading = remainder(bird.heading + min(max(turn, -most), most), 2 * .pi)
                    // It goes where it looks, and turns first.
                    let pace = min((isRun ? Self.run : Self.walk) * smoothstep(1.3, 0.3, abs(turn)) * dt, left)
                    bird.place = Self.inside(bird.place + SIMD2(-sin(bird.heading), -cos(bird.heading)) * pace)
                    bird.walked += pace
                }
            default: if bird.age > bird.lasts { next(&bird, near: away) }
            }
            // They do not walk through each other.
            for other in birds.indices where other != n {
                let d = bird.place - birds[other].place, gap = simd_length(d)
                if gap < 0.34, gap > 0.001 { bird.place = Self.inside(bird.place + d / gap * min(0.34 - gap, 0.4 * dt)) }
            }
            birds[n] = bird
        }
    }

    private static func inside(_ p: SIMD2<Float>) -> SIMD2<Float> { let r = simd_length(p); return r > radius ? p * (radius / r) : p }

    private mutating func next(_ bird: inout Bird, near away: Float) {
        let roll = random.unit()
        bird.age = 0
        // While the rider is there they look up; the rooster does so more often than the hens.
        if away < Self.shy + 3 || roll < (bird.look == 0 ? 0.35 : 0.12) { (bird.act, bird.lasts) = (.stand, Float(random.range(0.6, 2.2))) } else if roll < 0.62 { (bird.act, bird.lasts) = (.peck, Float(random.range(0.9, 2.6))) } else if roll < 0.75 {
            (bird.act, bird.lasts) = (.scratch, Float(random.range(0.8, 1.6)))
        } else {
            let a = Float(random.range(0, 2 * .pi)), r = Float(random.range(0.4, 1.8)), target = Self.inside((bird.place + SIMD2(cos(a), sin(a)) * r) * 0.94)
            (bird.act, bird.lasts, bird.target) = (.walk, 9, target)
        }
    }

    /// What becomes of a flock that is there when its piece of the map was made again. `next`: the yard of its cell now. A flock that can be seen stays as it is.
    public static func stays(_ yard: Yard, next: Yard?, away: Float) -> Bool { away < range && (away < fades || next == yard) }
    public static func clear(away: Float) -> Float { smoothstep(fades, 105, away) }

    // MARK: Meshes (they look along -z, their feet at y = 0)

    private typealias I = ObjectPalette.Index
    public static let looks = 4, frames = 10
    private static let feathers = [(I.wallBrick, I.tyre), (I.frameWhite, I.trimLight), (I.shutterBrown, I.balconyWood), (I.wallWood, I.shutterBrown)]

    /// Standing, three steps of pecking, four of walking, two of scratching.
    public static func meshes(look: Int) -> [MeshData] { (0..<frames).map { mesh(frame: $0, look: look) } }
    static func mesh(frame: Int, look: Int) -> MeshData {
        let isRooster = look == 0, (coat, dark) = feathers[look % feathers.count], size: Float = isRooster ? 1.2 : 1, down: Float = (1...3).contains(frame) ? Float(frame) / 3 : frame >= 8 ? 0.45 : 0
        var mesh = MeshData()
        func blob(_ c: SIMD3<Float>, _ r: SIMD3<Float>, _ along: SIMD3<Float>, _ colour: Int, _ sides: Int = 7, _ rings: Int = 5) {
            let axis = simd_normalize(along), right = SIMD3<Float>(1, 0, 0)
            mesh.addEllipsoid(center: c * size, radii: r * size, axisX: right, axisY: axis, axisZ: simd_normalize(simd_cross(right, axis)), sides: sides, rings: rings, paletteIndex: colour)
        }
        // The body tips forward when the head goes down.
        let tip = down * 0.5, ahead = SIMD3<Float>(0, 0.22 - sin(tip) * 0.9, -1), middle = SIMD3<Float>(0, 0.2, 0.01)
        blob(middle, SIMD3(0.078, 0.125, 0.085), ahead, coat, 9, 6)
        let breast = middle + SIMD3(0, 0.03 - 0.05 * down, -0.075)
        blob(breast, SIMD3(0.06, 0.08, 0.062), ahead + SIMD3(0, 0.6 * (1 - down), 0), coat, 8, 5)
        for x: Float in [-1, 1] { blob(middle + SIMD3(x * 0.066, 0.012 + 0.02 * down, 0.025), SIMD3(0.018, 0.09, 0.05), ahead, dark) }
        // Neck and head: from upright down to the ground.
        let a = down * 1.95, reach: Float = 0.17 + 0.05 * sin(a), head = breast + SIMD3(0, cos(a) * reach, -0.035 - sin(a) * reach)
        mesh.addLimb(from: breast * size, to: head * size, radii: [SIMD2(0.046, 0.046) * size, SIMD2(0.024, 0.026) * size], sides: 7, paletteIndex: isRooster ? I.wallYellow : coat, roundA: false, roundB: false)
        blob(head, SIMD3(0.025, 0.033, 0.027), SIMD3(0, -0.2 - down * 0.7, -1), isRooster ? I.wallYellow : coat)
        let look = simd_normalize(SIMD3<Float>(0, -0.15 - down * 1.1, -1)), top = SIMD3<Float>(0, -look.z, look.y)
        mesh.addLimb(from: (head + look * 0.024) * size, to: (head + look * 0.056) * size, radii: [SIMD2(0.01, 0.01) * size, SIMD2(0.002, 0.002) * size], sides: 5, paletteIndex: I.flowerYellow, roundA: false, roundB: false)
        let comb: Float = isRooster ? 1.6 : 0.8
        blob(head + top * (0.024 + 0.008 * comb), SIMD3(0.005, 0.021 * comb, 0.016 * comb), look, I.flowerRed, 5, 4)
        blob(head + look * 0.026 - top * 0.025, SIMD3(0.007, 0.013 * comb, 0.009), top, I.flowerRed, 5, 3)
        // The tail: a fan of feathers; long and curved on the rooster.
        let back = middle - simd_normalize(ahead) * 0.1
        if isRooster {
            for k in 0..<4 {
                let s = Float(k) * 0.03, x = (Float(k) - 1.5) * 0.014, p = back + SIMD3(x, 0.03, 0), q = p + SIMD3(x, 0.13 - s, 0.07 + s * 0.6), r = q + SIMD3(x, 0.0 - s * 1.3, 0.085)
                mesh.addLimb(from: p * size, to: q * size, radii: [SIMD2(0.018, 0.02), SIMD2(0.016, 0.02)], sides: 5, paletteIndex: k % 2 == 0 ? I.tyre : I.shutterGreen, roundA: false, roundB: false)
                mesh.addLimb(from: q * size, to: r * size, radii: [SIMD2(0.016, 0.02), SIMD2(0.004, 0.006)], sides: 5, paletteIndex: k % 2 == 0 ? I.tyre : I.shutterGreen, roundA: false, roundB: false)
            }
        } else { for x: Float in [-1, 0, 1] { blob(back + SIMD3(x * 0.018, 0.06, 0.04), SIMD3(0.012, 0.075, 0.034), SIMD3(x * 0.15, 1, 0.75), x == 0 ? coat : dark, 6, 4) } }
        for side: Float in [-1, 1] {
            var foot = SIMD3<Float>(side * 0.036, 0.008, -0.005)
            if (4...7).contains(frame) { let p = Float(frame - 4) * .pi / 2 + (side > 0 ? .pi : 0); foot += SIMD3(0, 0.03 * max(0, cos(p)), -0.05 * sin(p)) }
            if frame >= 8, side < 0 { foot += frame == 8 ? SIMD3(0, 0.012, -0.05) : SIMD3(0, 0.03, 0.07) }
            let hip = SIMD3<Float>(side * 0.034, 0.14, 0.015), knee = (hip + foot) / 2 + SIMD3(0, 0, 0.022)
            blob(hip, SIMD3(0.026, 0.045, 0.032), SIMD3(0, -1, 0.2), coat, 6, 4)
            mesh.addCapsule(from: hip * size, to: knee * size, radius: 0.009 * size, sides: 5, paletteIndex: I.wallYellow, rounded: false)
            mesh.addCapsule(from: knee * size, to: foot * size, radius: 0.007 * size, sides: 5, paletteIndex: I.wallYellow, rounded: false)
            for x: Float in [-0.5, 0, 0.5] { mesh.addCapsule(from: foot * size, to: (foot + SIMD3(x * 0.035, -0.003, -0.04)) * size, radius: 0.005 * size, sides: 4, paletteIndex: I.wallYellow, rounded: false) }
        }
        return mesh
    }
}
