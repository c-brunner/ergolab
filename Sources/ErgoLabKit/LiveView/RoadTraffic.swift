// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Cars, and now and then a cyclist, a motorcycle or a tractor, that come towards the rider in the other lane. A small simulation: they keep their distance, slow down for bends and stop at a closed barrier. None
/// overtakes (it would drive through the camera), and none is on paths, narrow roads and roundabouts.
public struct RoadTraffic: Sendable {
    public enum Kind: Sendable, Equatable {
        case car, bike, motorcycle, tractor
        /// The large ones (`HeavyVehicles`).
        case plough, timber, coach
        public var isHeavy: Bool { self == .plough || self == .timber || self == .coach }
    }
    public struct Car: Sendable, Equatable {
        public var number: Int
        /// Metres along the ride (it gets smaller), m/s, and seconds since it appeared.
        public var along: Double, speed: Double, age: Double
        public var look: Int
        /// What it is, and the turns of the pedals of a cyclist (`RoadCyclist`) so far.
        public var kind = Kind.car, turns = 0.0
        public var isBike: Bool { kind == .bike }
        /// Nobody overtakes: a queue grows behind it.
        public var isSlow: Bool { kind == .bike || kind == .tractor || kind == .plough }
        /// Metres from `along` to its front end and to its back (that of the trailer of a tractor).
        public var front: Double { switch kind { case .car: RoadTraffic.length / 2; case .bike: 0.95; case .motorcycle: 1.1; case .tractor: 2; case .plough: 4.1; case .timber: 3.5; case .coach: 5.4 } }
        public var length: Double { front + back }
        public var back: Double { switch kind { case .tractor: RoadVehicles.trailer + 2.2; case .timber: HeavyVehicles.trailer + 2.8; case .plough: 3.4; default: front } }
        /// It comes out of the haze: 0 ... 1.
        public var clear: Float { smoothstep(0, 2.5, Float(age)) }
    }

    public static let capacity = 6
    /// Where they appear ahead (m), the least distance at which one may, and how far behind the rider they are taken away.
    static let far = 950.0, nearest = 380.0, behind = 60.0
    /// The narrowest road they use (m).
    public static let narrowest = 5.2
    static let length = 4.4
    /// How many of those that come are a plough, a timber lorry, a coach, where they can be.
    static let ploughShare = 0.14, timberShare = 0.06, coachShare = 0.06

    public private(set) var cars: [Car] = []
    private var wait = 4.0, made = 0
    private var random = DeterministicRandom(seed: 5_011)

    public init() {}
    public mutating func reset() { self = RoadTraffic() }

    /// The stretch of road around the rider that cars can use: wide enough asphalt without a roundabout. `nil`: the rider is on something else.
    public static func stretch(at distance: Double, total: Double, surfaces: RouteSurfaces, roundabouts: [ClosedRange<Double>]) -> ClosedRange<Double>? {
        func isFree(_ s: Double) -> Bool { surfaces.surface(at: s) == .asphalt && surfaces.width(at: s) >= narrowest && !roundabouts.contains { $0.contains(s) } }
        guard isFree(distance) else { return nil }
        var low = distance, high = distance
        while low > max(distance - 150, 0), isFree(low - 10) { low -= 10 }
        while high < min(distance + far + 60, total), isFree(high + 10) { high += 10 }
        return max(low, 0)...min(high, total)
    }

    /// Where the ride goes round a roundabout of the map (m along it, with some metres before and after).
    public static func roundabouts(_ streets: [OSMStreet], route: LocalRoute) -> [ClosedRange<Double>] {
        streets.filter(\.isRoundabout).compactMap { street in
            let hits = street.points.compactMap { route.nearest(east: $0.x, north: $0.y, limit: 12)?.along }
            guard let low = hits.min(), let high = hits.max(), high - low < 200 else { return nil }
            return (low - 25)...(high + 25)
        }
    }

    /// How fast a car may go in the bends just ahead of it (m/s).
    static func bendSpeed(at s: Double, route: LocalRoute) -> Double {
        var slowest = Double.infinity
        for back in [0.0, 14, 28, 42] {
            let at = s - back, a = route.tangent(at: at + 7), b = route.tangent(at: at - 7), turn = acos(min(max(simd_dot(a, b), -1), 1)) / 14
            // (It can brake on the way to a bend that is further off.)
            slowest = min(slowest, ((2.4 / max(turn, 1e-4)) + 2 * 2.5 * back).squareRoot())
        }
        return max(slowest, 4)
    }

    /// Moves everything on. `open`: the end of the road that is built. `limit`: the speed limit at a place (m/s). `stops`: closed barriers (m along the ride).
    public mutating func step(_ dt: Double, rider: Double, stretch: ClosedRange<Double>?, open: Double, route: LocalRoute, limit: (Double) -> Double, stops: [Double] = [],
                              cars hasCars: Bool = true, bikes hasBikes: Bool = false, motorcycles hasMotorcycles: Bool = false, tractors hasTractors: Bool = false, grade: (Double) -> Double = { _ in 0 },
                              ploughs hasPloughs: Bool = false, timber hasTimber: Bool = false, coaches hasCoaches: Bool = false, takesLong: (_ from: Double, _ to: Double) -> Bool = { _, _ in false }) {
        let dt = min(max(dt, 0), 0.1)
        // From the one nearest to the start of the ride on: everyone looks at the car in front.
        cars.sort { $0.along < $1.along }
        for i in cars.indices {
            let s = cars[i].along
            let isBike = cars[i].isBike, kind = cars[i].kind, front = cars[i].front
            var wanted = min(Self.wish(kind, limit: limit(s), grade: grade(s)), Self.bendSpeed(at: s, route: route) * (kind.isHeavy ? 0.85 : 1))
            func keepOff(_ place: Double, _ speed: Double) {
                let room = s - front - place - 3
                wanted = min(wanted, room <= 0 ? 0 : (speed * speed + 2 * 2.5 * room).squareRoot(), max(room / 1.2, 0) + speed * 0.5)
            }
            if i > 0 { keepOff(cars[i - 1].along + cars[i - 1].back, cars[i - 1].speed) }
            for stop in stops where stop < s && s - stop < 150 { keepOff(stop + Self.length / 2, 0) }
            cars[i].speed = wanted > cars[i].speed ? min(cars[i].speed + (kind == .car ? 1.8 : kind == .motorcycle ? 3 : 0.7) * dt, wanted) : max(cars[i].speed - 6 * dt, wanted)
            cars[i].along -= cars[i].speed * dt
            cars[i].age += dt
            if isBike, cars[i].speed < RoadCyclist.rolls { cars[i].turns += cars[i].speed * dt / RoadCyclist.gear }
        }
        let floor = stretch?.lowerBound ?? rider
        cars.removeAll { $0.along + $0.back < rider - Self.behind + Self.length / 2 || ($0.along < max(floor, 3) && $0.along + $0.back - Self.length / 2 < rider - 8) }
        wait -= dt
        let hasHeavy = hasPloughs || hasTimber || hasCoaches
        guard wait <= 0, hasCars || hasBikes || hasMotorcycles || hasTractors || hasHeavy, let stretch, cars.count < Self.capacity else { return }
        var start = min(rider + Self.far, stretch.upperBound - 5, open - 10)
        guard start > rider + Self.nearest, (cars.last.map { $0.along + $0.back } ?? -1000) < start - 58 else { wait = 1; return }
        made += 1
        // (One slow one at a time, a cyclist or a tractor: no car overtakes, and a queue would grow behind each of them.)
        let isFree = !cars.contains { $0.isSlow }, others = hasBikes || hasMotorcycles || hasTractors || hasHeavy
        var kind = Kind.car
        if hasTractors, isFree, random.unit() < (hasCars ? 0.14 : 1) { kind = .tractor }
        if kind == .car, hasBikes, isFree, !hasCars || random.unit() < 0.3 { kind = .bike }
        if kind == .car, hasMotorcycles, !hasCars || random.unit() < 0.22 { kind = .motorcycle }
        // (Of the large ones never two at a time, and the long ones only where the whole way to the rider has room for them. All of it has to stand on the road that is there.)
        if kind == .car, hasHeavy, !cars.contains(where: { $0.kind.isHeavy }), start - 12 > rider + Self.nearest {
            if hasPloughs, isFree, random.unit() < Self.ploughShare { kind = .plough }
            if kind == .car, hasTimber || hasCoaches {
                let roll = random.unit()
                let wish: Kind? = hasTimber && roll < Self.timberShare ? .timber : hasCoaches && roll >= Self.timberShare && roll < Self.timberShare + Self.coachShare ? .coach : nil
                if let wish, takesLong(max(rider - Self.behind - 15, 0), start) { kind = wish }
            }
            if kind.isHeavy { start -= 12 }
        }
        guard kind != .car || hasCars, others || hasCars else { wait = hasHeavy ? 14 : 2; return }          // (Without cars the large ones stay as rare.)
        let looks = switch kind { case .car: Self.looks; case .bike: RoadCyclist.looks; case .motorcycle, .tractor: RoadVehicles.looks; case .plough, .timber, .coach: HeavyVehicles.looks }
        let speed = min(Self.wish(kind, limit: limit(start), grade: grade(start)), Self.bendSpeed(at: start, route: route))
        cars.append(Car(number: made, along: start, speed: speed, age: 0, look: Int(random.unit() * Double(looks)) % looks, kind: kind))
        // Now and then two or three behind each other, then nobody for a while.
        wait = random.unit() < 0.3 ? random.range(3, 6) : random.range(10, 38)
    }

    /// The speed that someone would like to have on a straight road (m/s).
    static func wish(_ kind: Kind, limit: Double, grade: Double) -> Double {
        switch kind { case .car, .motorcycle: limit; case .bike: RoadCyclist.speed(grade: grade); case .tractor: min(RoadVehicles.tractorSpeed(grade: grade), limit)
        case .plough: min(8.9, limit)
        case .timber: min(18 / (1 + 11 * max(grade, 0)), limit)
        case .coach: min(20 / (1 + 6 * max(grade, 0)), limit) }
    }

    // MARK: Meshes

    private typealias Index = ObjectPalette.Index
    private static let paints = [Index.wallWhite, Index.metal, Index.post, Index.frame, Index.shutterRed, Index.shutterGreen, Index.wallBeige]
    private static let shapes = 3
    public static let looks = 21

    /// Where the lamps of a car are (for their shine by night).
    public static func lamps(look: Int) -> [SIMD3<Float>] { let shape = Self.shape(look); return [-0.62, 0.62].map { SIMD3($0, shape.lamp, -shape.half - 0.04) } }

    public static let shineSize = 64
    /// The shine around a lamp by night: white, soft towards the edge (RGBA).
    public static func shine() -> [UInt8] {
        (0..<shineSize * shineSize).flatMap { k -> [UInt8] in
            let x = (Float(k % shineSize) + 0.5) / Float(shineSize) * 2 - 1, y = (Float(k / shineSize) + 0.5) / Float(shineSize) * 2 - 1, r = x * x + y * y
            let light = (0.95 * exp(-r / 0.02) + 0.4 * exp(-r / 0.16)) * max(1 - r, 0)
            return [255, 255, 255, UInt8(min(light, 1) * 255)]
        }
    }

    private struct Shape { var half: Float, hood: Float, belt: Float, roof: Float, glass: Float, roofFront: Float, roofBack: Float, back: Float, lamp: Float }
    /// A small car, an estate car, a van.
    private static func shape(_ look: Int) -> Shape {
        switch look % shapes {
        case 0: return Shape(half: 1.95, hood: 0.82, belt: 0.95, roof: 1.48, glass: -0.95, roofFront: -0.25, roofBack: 1.35, back: 1.85, lamp: 0.66)
        case 1: return Shape(half: 2.3, hood: 0.82, belt: 0.95, roof: 1.46, glass: -0.95, roofFront: -0.2, roofBack: 1.75, back: 2.2, lamp: 0.66)
        default: return Shape(half: 2.5, hood: 1.0, belt: 1.2, roof: 1.98, glass: -1.75, roofFront: -1.1, roofBack: 2.38, back: 2.46, lamp: 0.74)
        }
    }

    /// A car that looks along -z, its wheels on the ground at y = 0. No make: simple shapes, plates without letters.
    /// Without `wheels` they are left out, to be put on as turning ones (`wheel`, `wheelPlaces`).
    public static func mesh(look: Int, wheels: Bool = true) -> MeshData {
        var mesh = MeshData()
        let s = shape(look), paint = paints[look / shapes % paints.count], wide: Float = look % shapes == 2 ? 0.95 : 0.88, inside = SIMD3<Float>(0, 0.7, 0)
        let isVan = look % shapes == 2
        func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ colour: Int, from: SIMD3<Float>? = nil) { mesh.addFlatQuad(a, b, c, d, uv: ObjectPalette.uv(colour), awayFrom: from ?? inside) }
        // The body: its outline from the side (z, y), from the front bumper over the bonnet to the back; narrower in front and behind.
        let outline: [(z: Float, y: Float, w: Float)] = [(-s.half + 0.05, 0.28, 0.86), (-s.half, 0.55, 0.88), (-s.half + 0.12, s.hood - 0.06, 0.92), (s.glass, s.belt, 1), (s.back, s.belt, 0.97), (s.half, s.belt - 0.12, 0.93), (s.half, 0.3, 0.9)]
        for (a, b) in zip(outline, outline.dropFirst()) { quad(SIMD3(-wide * a.w, a.y, a.z), SIMD3(wide * a.w, a.y, a.z), SIMD3(wide * b.w, b.y, b.z), SIMD3(-wide * b.w, b.y, b.z), paint) }
        for x in [-wide, wide] {
            for (a, b) in zip(outline.dropFirst(), outline.dropFirst(2)) where b.z > a.z {
                quad(SIMD3(x * a.w, a.y, a.z), SIMD3(x * b.w, b.y, b.z), SIMD3(x * b.w, 0.28, b.z), SIMD3(x * a.w, 0.28, a.z), paint)
            }
        }
        // The cabin: glass all round, a painted roof and pillars.
        let top = wide * (isVan ? 0.9 : 0.76), low = wide * 0.97, glass = Index.window
        func base(_ z: Float, _ x: Float) -> SIMD3<Float> { SIMD3(x * low, s.belt, z) }
        func high(_ z: Float, _ x: Float) -> SIMD3<Float> { SIMD3(x * top, s.roof, z) }
        quad(base(s.glass, -1), base(s.glass, 1), high(s.roofFront, 1), high(s.roofFront, -1), glass)
        quad(base(s.back, -1), base(s.back, 1), high(s.roofBack, 1), high(s.roofBack, -1), isVan ? paint : glass)
        quad(high(s.roofFront, -1), high(s.roofFront, 1), high(s.roofBack, 1), high(s.roofBack, -1), paint)
        let split = isVan ? Float(-0.2) : 0.35
        for x: Float in [-1, 1] {
            quad(base(s.glass, x), base(split, x), high(split, x), high(s.roofFront, x), glass)
            quad(base(split, x), base(s.back, x), high(s.roofBack, x), high(split, x), isVan ? paint : glass)
            for (a, b) in [(base(s.glass, x), high(s.roofFront, x)), (base(split, x), high(split, x)), (base(s.back, x), high(s.roofBack, x))] { mesh.addBeam(from: a, to: b, width: 0.07, height: 0.07, paletteIndex: paint) }
            // Mirrors.
            mesh.addOrientedBox(base: SIMD3(x * (wide + 0.1), s.belt - 0.02, s.glass + 0.35), right: SIMD3(1, 0, 0), forward: SIMD3(0, 0, -1), halfRight: 0.09, halfForward: 0.05, height: 0.14, paletteIndex: Index.tyre)
        }
        // Lamps, grille, plates.
        let front = -s.half - 0.03, rear = s.half + 0.03
        func plate(_ x: Float, _ y: Float, _ z: Float, _ halfWide: Float, _ halfHigh: Float, _ colour: Int) { quad(SIMD3(x - halfWide, y - halfHigh, z), SIMD3(x + halfWide, y - halfHigh, z), SIMD3(x + halfWide, y + halfHigh, z), SIMD3(x - halfWide, y + halfHigh, z), colour, from: SIMD3(0, y, 0)) }
        for x: Float in [-0.62, 0.62] { plate(x, s.lamp, front, 0.15, 0.08, Index.lampGlass); plate(x * 1.12, s.belt - 0.24, rear, 0.09, 0.12, Index.postRed) }
        plate(0, 0.5, front, 0.42, 0.09, Index.tyre)
        plate(0, 0.38, front - 0.01, 0.26, 0.055, Index.postWhite)
        plate(0, 0.6, rear, 0.26, 0.055, Index.postWhite)
        // Wheels.
        if wheels { for c in wheelPlaces(look: look) { addWheel(centre: c, out: c.x < 0 ? -1 : 1, into: &mesh) } }
        return mesh
    }

    /// Snow that lies on the roof and the bonnet of a car that was left outside: soft slabs.
    public static func snow(look: Int) -> MeshData {
        var mesh = MeshData()
        let s = shape(look), isVan = look % shapes == 2, wide: Float = isVan ? 0.95 : 0.88, top = wide * (isVan ? 0.9 : 0.76), uv = ObjectPalette.uv(Index.snow)
        func slab(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ thick: Float) {
            let low = [a, b, c, d], middle = (a + b + c + d) / 4, high = low.map { middle + ($0 - middle) * 0.88 + SIMD3(0, thick, 0) }
            mesh.addFlatQuad(high[0], high[1], high[2], high[3], uv: uv, awayFrom: middle - SIMD3(0, 1, 0))
            for k in 0..<4 { let n = (k + 1) % 4; mesh.addFlatQuad(low[k], low[n], high[n], high[k], uv: uv, awayFrom: middle - SIMD3(0, 0.2, 0)) }
        }
        slab(SIMD3(-top, s.roof, s.roofFront), SIMD3(top, s.roof, s.roofFront), SIMD3(top, s.roof, s.roofBack), SIMD3(-top, s.roof, s.roofBack), 0.13)
        let front = -s.half + 0.16, hood = wide * 0.9
        if s.glass - front > 0.6 { slab(SIMD3(-hood, s.hood - 0.05, front), SIMD3(hood, s.hood - 0.05, front), SIMD3(hood, s.belt, s.glass - 0.04), SIMD3(-hood, s.belt, s.glass - 0.04), 0.09) }
        return mesh
    }

    public static let wheelRadius: Float = 0.32
    /// The middles of the four wheels.
    public static func wheelPlaces(look: Int) -> [SIMD3<Float>] {
        let half = shape(look).half, wide: Float = look % shapes == 2 ? 0.95 : 0.88
        return [-half + 0.78, half - 0.76].flatMap { z in [-1, 1].map { SIMD3(Float($0) * (wide - 0.06), wheelRadius, z) } }
    }
    /// A wheel around its middle that shows that it turns: five light spokes on dark ground, the same on both sides.
    public static func wheel() -> MeshData {
        var mesh = MeshData()
        let sides = 16, r = wheelRadius, half: Float = 0.095, tyre = ObjectPalette.uv(Index.tyre), metal = ObjectPalette.uv(Index.metal)
        func at(_ angle: Float, _ r: Float, _ x: Float) -> SIMD3<Float> { SIMD3(x, cos(angle) * r, sin(angle) * r) }
        for k in 0..<sides {
            let a = Float(k) / Float(sides) * 2 * .pi, b = Float(k + 1) / Float(sides) * 2 * .pi
            mesh.addFlatQuad(at(a, r, half), at(b, r, half), at(b, r, -half), at(a, r, -half), uv: tyre, awayFrom: .zero)
            for x in [half, -half] { mesh.addFlatTriangle(SIMD3(x, 0, 0), at(a, r, x), at(b, r, x), uv: tyre, awayFrom: .zero) }
        }
        for x in [half + 0.008, -half - 0.008] {
            for k in 0..<5 {
                let a = Float(k) / 5 * 2 * .pi
                mesh.addFlatQuad(at(a - 0.6, 0.05, x), at(a + 0.6, 0.05, x), at(a + 0.2, 0.215, x), at(a - 0.2, 0.215, x), uv: metal, awayFrom: .zero)
            }
            for k in 0..<10 {
                let a = Float(k) / 10 * 2 * .pi, b = Float(k + 1) / 10 * 2 * .pi
                mesh.addFlatQuad(at(a, 0.2, x), at(b, 0.2, x), at(b, 0.23, x), at(a, 0.23, x), uv: metal, awayFrom: .zero)
                mesh.addFlatTriangle(SIMD3(x, 0, 0), at(a, 0.055, x), at(b, 0.055, x), uv: metal, awayFrom: .zero)
            }
        }
        return mesh
    }

    private static func addWheel(centre c: SIMD3<Float>, out: Float, into mesh: inout MeshData) {
        let sides = 12
        func rim(_ k: Int, _ r: Float, _ x: Float) -> SIMD3<Float> { let a = Float(k) / Float(sides) * 2 * .pi; return c + SIMD3(x, cos(a) * r, sin(a) * r) }
        let near = out * 0.09, far = -out * 0.1, tyre = ObjectPalette.uv(Index.tyre), metal = ObjectPalette.uv(Index.metal), middle = c + SIMD3(near + out * 0.01, 0, 0)
        for k in 0..<sides {
            mesh.addFlatQuad(rim(k, 0.32, near), rim(k + 1, 0.32, near), rim(k + 1, 0.32, far), rim(k, 0.32, far), uv: tyre, awayFrom: c)
            mesh.addFlatQuad(rim(k, 0.32, near), rim(k + 1, 0.32, near), rim(k + 1, 0.2, near), rim(k, 0.2, near), uv: tyre, awayFrom: c - SIMD3(out, 0, 0))
            mesh.addFlatTriangle(middle, rim(k, 0.2, near), rim(k + 1, 0.2, near), uv: metal, awayFrom: c - SIMD3(out, 0, 0))
        }
    }
}
