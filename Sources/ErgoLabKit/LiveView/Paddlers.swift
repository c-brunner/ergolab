// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// People who stand on boards and paddle slowly round a circle of free water, alone or two behind each other, on warm days. Made up, always the same for a lake.
public enum Paddlers {
    public struct Group: Sendable, Equatable {
        /// The cell of the world, that of the boats (`LakeBoats`): where one has a boat there is no paddler, so they never meet.
        public var cell: SIMD2<Int>, lake: LakeKey?
        /// Each goes round like a small boat.
        public var boats: [LakeBoats.Boat], looks: [Int]
    }
    /// How far they are seen (m), how many groups there are at most.
    public static let range: Float = 430, fades: Float = 400, limit = 3
    public static let looks = 2
    /// Free water around the circle (lilies, reeds and most birds are nearer to the shore), farthest from the way, highest lake (m).
    static let margin = 21.0, reach = 330.0, highest = 1200.0, share = 0.7

    /// Warm: in summer, dry, with the sun out.
    public static func areOut(season: LiveSeason, sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Bool {
        season == .summer && LakeBoats.sail(sunElevation: sunElevation, sky: sky, precipitation: precipitation, season: season) && sunElevation > 10 && sky.sunVisibility > 0.5
    }

    /// `boats`: the cells that have a boat. Nothing in a cell as long as the map is not known there.
    public static func groups(on lake: LakeBoats.Lake, clip: (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double), boats: Set<SIMD2<Int>>, birds: [WaterBirds.Group] = [], obstacles: [[SIMD2<Double>]] = [],
                              isKnown: (_ place: SIMD2<Double>) -> Bool = { _ in true }, wayDistance: (_ east: Double, _ north: Double) -> Double) -> [Group] {
        guard lake.ring.count >= 3, lake.level < highest, abs(PolygonTriangulator.signedArea(lake.ring)) > LakeBoats.smallest / 2 else { return [] }
        let size = LakeBoats.cell, low = SIMD2(max(lake.ring.map(\.x).min()!, clip.minEast), max(lake.ring.map(\.y).min()!, clip.minNorth)), high = SIMD2(min(lake.ring.map(\.x).max()!, clip.maxEast), min(lake.ring.map(\.y).max()!, clip.maxNorth))
        guard low.x < high.x, low.y < high.y else { return [] }
        func isWater(_ p: SIMD2<Double>) -> Bool { PolygonTriangulator.contains(lake.ring, p) && !lake.holes.contains { PolygonTriangulator.contains($0, p) } }
        let swimmers = birds.flatMap(\.birds).map { SIMD2(Double($0.centre.x), Double(-$0.centre.z)) }
        var found: [Group] = []
        for i in Int((low.x / size).rounded(.down))...Int((high.x / size).rounded(.down)) {
            for j in Int((low.y / size).rounded(.down))...Int((high.y / size).rounded(.down)) where !boats.contains(SIMD2(i, j)) {
                var random = DeterministicRandom(seed: DeterministicRandom.seed(i, j, 8_231))
                guard random.unit() < share else { continue }
                let isPair = random.unit() < 0.5, start = Float(random.unit()) * 2 * .pi, side: Float = random.unit() < 0.5 ? -1 : 1, speed = Float(random.range(0.8, 1.1)), look = Int(random.unit() * 2)
                // The free place of some that is nearest to the way.
                var best: (centre: SIMD2<Double>, radius: Double, away: Double)?
                for _ in 0..<14 {
                    let radius = random.range(13, 24), free = radius + margin, space = size / 2 - free - 2, centre = SIMD2((Double(i) + 0.5) * size + random.range(-1, 1) * space, (Double(j) + 0.5) * size + random.range(-1, 1) * space)
                    let away = wayDistance(centre.x, centre.y)
                    guard away < reach, away < best?.away ?? .infinity, isWater(centre), [free, free * 0.7, free * 0.35].allSatisfy({ r in WoodEdge.circle(centre, r, 38).allSatisfy(isWater) }), isKnown(centre),
                          !obstacles.contains(where: { WaterBirds.isNear($0, centre, radius + 8) }), !swimmers.contains(where: { simd_distance($0, centre) < radius + 7 }) else { continue }
                    best = (centre, radius, away)
                }
                guard let best else { continue }
                let centre = SIMD3(Float(best.centre.x), Float(lake.level), Float(-best.centre.y)), radius = Float(best.radius)
                let one = LakeBoats.Boat(cell: SIMD2(i, j), kind: .rowing, centre: centre, radius: radius, start: start, turn: side * speed / radius)
                // (The second one some metres behind, on a circle that is a little wider; with the same turn they stay together.)
                var two = one
                two.radius += 1.8
                two.start -= side * 6.5 / radius
                found.append(Group(cell: one.cell, lake: lake.key, boats: isPair ? [one, two] : [one], looks: isPair ? [look, 1 - look] : [look]))
            }
        }
        return found
    }

    public static func clear(away: Float) -> Float { smoothstep(fades, fades - 90, away) }

    // MARK: Strokes

    /// Meshes of one stroke on the right, then of the paddle's way over the board to the left; then the same for the left (mirrored).
    static let strokeFrames = 14, changeFrames = 6
    public static let frames = 2 * (strokeFrames + changeFrames)
    /// Seconds of a stroke and of the change of sides; strokes on each side.
    static let stroke = 1.7, change = 0.7, strokes = 4

    /// Which mesh of a look is right at a time. `own`: a shift (s).
    public static func frame(time: Double, own: Double) -> Int {
        let half = stroke * Double(strokes) + change, t = (time + own).truncatingRemainder(dividingBy: 2 * half), isLeft = t >= half, u = isLeft ? t - half : t, first = isLeft ? strokeFrames + changeFrames : 0
        if u >= half - change { return first + strokeFrames + min(Int((u - half + change) / change * Double(changeFrames)), changeFrames - 1) }
        let phase = (u / stroke).truncatingRemainder(dividingBy: 1)
        return first + min(Int(phase * Double(strokeFrames)), strokeFrames - 1)
    }

    static let shaft: Float = 2.0
    /// The lower end of the paddle and its upper end; the hands: the one on the knob and the one on the shaft (right and left hand), and how far the body bends (0 ... 1).
    static func paddle(frame: Int) -> (blade: SIMD3<Float>, knob: SIMD3<Float>, right: SIMD3<Float>, left: SIMD3<Float>, bend: Float) {
        func ease(_ t: Float) -> Float { t * t * (3 - 2 * t) }
        let rest = SIMD3<Float>(0.6, 0.16, -0.72)
        var blade = rest, side: Float = 1, bend: Float = 0.35
        if frame < strokeFrames {
            let t = Float(frame) / Float(strokeFrames)
            if t < 0.12 { let u = ease(t / 0.12); blade = SIMD3(0.6 - 0.08 * u, 0.16 - 0.42 * u, -0.72 - 0.12 * u); bend = 0.35 + 0.65 * u }
            else if t < 0.6 { let u = (t - 0.12) / 0.48; blade = SIMD3(0.52, -0.26 - 0.06 * sin(u * .pi), -0.84 + 1.12 * ease(u)); bend = 1 - 0.8 * u }
            else { let u = ease((t - 0.6) / 0.4); blade = SIMD3(0.52 + 0.08 * u + 0.2 * sin(u * .pi), -0.26 + 0.42 * u + 0.12 * sin(u * .pi), 0.28 - u); bend = 0.2 + 0.15 * u }
        } else {
            let u = ease((Float(frame - strokeFrames) + 0.5) / Float(changeFrames))
            side = 1 - 2 * u
            blade = SIMD3(rest.x * side, rest.y + 0.35 * sin(u * .pi), rest.z - 0.2 * sin(u * .pi))
            bend = 0.35
        }
        let aim = SIMD3(0.12 * side, 1.6, -0.3 + blade.z * 0.12), way = simd_normalize(aim - blade), knob = blade + way * shaft, grip = blade + way * (shaft - 0.78), share = (side + 1) / 2
        return (blade, knob, knob + (grip - knob) * share, grip + (knob - grip) * share, bend)
    }

    /// Board, person and paddle, looking along -z; the water is at y = 0.
    public static func mesh(frame: Int, look: Int) -> MeshData {
        typealias I = ObjectPalette.Index
        let single = strokeFrames + changeFrames, isMirrored = frame >= single, p = paddle(frame: frame % single)
        let looks: [(board: Int, deck: Int, shirt: Int, shorts: Int, hair: Int)] = [(I.frameWhite, I.flowerBlue, I.flowerRed, I.shorts, I.trunk), (I.frameWhite, I.roofOrange, I.flowerYellow, I.frame, I.wallYellow)], c = looks[look % looks.count]
        var mesh = MeshData()
        let ahead = SIMD3<Float>(0, 0, -1), up = SIMD3<Float>(0, 1, 0), right = SIMD3<Float>(1, 0, 0)
        mesh.addEllipsoid(center: SIMD3(0, 0.03, 0), radii: SIMD3(0.4, 1.6, 0.085), axisX: right, axisY: ahead, axisZ: up, sides: 10, rings: 10, paletteIndex: c.board)
        mesh.addEllipsoid(center: SIMD3(0, 0.07, 0.25), radii: SIMD3(0.31, 0.95, 0.062), axisX: right, axisY: ahead, axisZ: up, sides: 10, rings: 8, paletteIndex: c.deck)
        let deck: Float = 0.125, hip = SIMD3<Float>(0, deck + 0.86 - 0.05 * p.bend, 0.05 + 0.05 * p.bend), neck = hip + SIMD3(0.03 * p.bend, 0.55 - 0.05 * p.bend, -0.08 - 0.17 * p.bend)
        for x: Float in [-1, 1] {
            let ankle = SIMD3(x * 0.17, deck + 0.05, 0.03), top = hip + SIMD3(x * 0.09, 0, 0), knee = (top + ankle) / 2 + SIMD3(x * 0.03, 0, -0.06 - 0.05 * p.bend)
            mesh.addLimb(from: top, to: top + (knee - top) * 0.75, radii: [SIMD2(0.1, 0.1), SIMD2(0.082, 0.082)], sides: 7, paletteIndex: c.shorts, roundB: false)
            mesh.addLimb(from: top + (knee - top) * 0.7, to: knee, radii: [SIMD2(0.065, 0.065), SIMD2(0.055, 0.055)], sides: 7, paletteIndex: I.skin, roundA: false)
            mesh.addLimb(from: knee, to: ankle, radii: [SIMD2(0.055, 0.055), SIMD2(0.055, 0.058), SIMD2(0.034, 0.034)], sides: 7, paletteIndex: I.skin, roundA: false, roundB: false)
            mesh.addEllipsoid(center: ankle + SIMD3(0, -0.025, -0.06), radii: SIMD3(0.042, 0.12, 0.034), axisX: right, axisY: ahead, axisZ: up, sides: 7, rings: 5, paletteIndex: I.skin)
        }
        mesh.addLimb(from: hip - SIMD3(0, 0.03, 0), to: hip + (neck - hip) * 0.2, radii: [SIMD2(0.15, 0.11), SIMD2(0.15, 0.105)], sides: 9, paletteIndex: c.shorts)
        mesh.addLimb(from: hip + (neck - hip) * 0.15, to: neck - (neck - hip) * 0.1, radii: [SIMD2(0.148, 0.105), SIMD2(0.155, 0.11), SIMD2(0.18, 0.105)], sides: 9, paletteIndex: c.shirt)
        let head = neck + SIMD3(0, 0.2, -0.03)
        mesh.addCapsule(from: neck - up * 0.02, to: head - up * 0.06, radius: 0.05, sides: 7, paletteIndex: I.skin)
        mesh.addEllipsoid(center: head, radii: SIMD3(0.078, 0.112, 0.095), sides: 9, rings: 7, paletteIndex: I.skin)
        mesh.addEllipsoid(center: head + SIMD3(0, 0.025, 0.018), radii: SIMD3(0.088, 0.108, 0.1), axisY: simd_normalize(SIMD3(0, 1, 0.35)), axisZ: simd_normalize(SIMD3(0, -0.35, 1)), sides: 9, rings: 6, sweep: 1.75, paletteIndex: c.hair)
        for (x, hand) in [(Float(1), p.right), (-1, p.left)] {
            let shoulder = neck + SIMD3(x * 0.185, -0.06, 0), middle = (shoulder + hand) / 2, reach = simd_distance(shoulder, hand), bow = max(0.3 * 0.3 - reach * reach / 4, 0.0004).squareRoot()
            let elbow = middle + simd_normalize(SIMD3(x * 0.8, -0.7, 0.35)) * bow
            mesh.addLimb(from: shoulder, to: elbow, radii: [SIMD2(0.06, 0.06), SIMD2(0.045, 0.045)], sides: 7, paletteIndex: c.shirt)
            mesh.addLimb(from: elbow, to: hand, radii: [SIMD2(0.042, 0.042), SIMD2(0.03, 0.03)], sides: 7, paletteIndex: I.skin)
            mesh.addEllipsoid(center: hand, radii: SIMD3(0.045, 0.045, 0.045), sides: 6, rings: 4, paletteIndex: I.skin)
        }
        // The paddle with its blade.
        let way = simd_normalize(p.knob - p.blade), across = simd_normalize(simd_cross(way, ahead)), thin = simd_cross(across, way)
        mesh.addCapsule(from: p.blade + way * 0.35, to: p.knob, radius: 0.016, sides: 6, paletteIndex: I.tyre)
        mesh.addCapsule(from: p.knob - across * 0.05, to: p.knob + across * 0.05, radius: 0.018, sides: 6, paletteIndex: I.tyre)
        mesh.addEllipsoid(center: p.blade + way * 0.21, radii: SIMD3(0.095, 0.22, 0.013), axisX: across, axisY: way, axisZ: thin, sides: 8, rings: 6, paletteIndex: c.deck)
        guard isMirrored else { return mesh }
        for n in mesh.positions.indices { mesh.positions[n].x *= -1; mesh.normals[n].x *= -1 }
        for n in stride(from: 0, to: mesh.indices.count, by: 3) { mesh.indices.swapAt(n + 1, n + 2) }
        return mesh
    }
}

/// What lives and moves on the lakes around the rider besides boats and birds.
public enum LakeLife {
    /// What is known about a lake's surroundings; made on the main thread, used on another one.
    public struct Surroundings: Sendable {
        public var route: LocalRoute, lakes: [LakeBoats.Lake], rivers: [[SIMD2<Double>]], birds: [WaterBirds.Group], herons: [Herons.Heron], houses: [[SIMD2<Double>]], piers: [[SIMD2<Double>]]
        /// Pieces of the map around that have not arrived yet (`OSMDetails`).
        public var missing: [Int]
        public init(route: LocalRoute, lakes: [LakeBoats.Lake], rivers: [[SIMD2<Double>]], birds: [WaterBirds.Group], herons: [Herons.Heron], houses: [[SIMD2<Double>]], piers: [[SIMD2<Double>]], missing: [Int]) {
            self.route = route; self.lakes = lakes; self.rivers = rivers; self.birds = birds; self.herons = herons; self.houses = houses; self.piers = piers; self.missing = missing
        }
    }

    /// Everything within sight of a place; each cell once.
    public static func find(_ all: Surroundings, around rider: SIMD2<Double>, lilies: Bool, paddlers: Bool, heightAt: (_ east: Double, _ north: Double) -> Double?) -> (lilies: [WaterLilies.Patch], paddlers: [Paddlers.Group]) {
        func box(_ reach: Double) -> (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double) { (rider.x - reach, rider.y - reach, rider.x + reach, rider.y + reach) }
        let route = all.route, gaps = all.missing.map { OSMDetails.bounds(route: route, index: $0) }, obstacles = all.houses + all.piers
        func isKnown(_ p: SIMD2<Double>) -> Bool { !gaps.contains { p.x > $0.minEast && p.x < $0.maxEast && p.y > $0.minNorth && p.y < $0.maxNorth } }
        var patches: [WaterLilies.Patch] = [], groups: [Paddlers.Group] = [], seen: Set<LakeKey> = [], taken = Set<SIMD2<Int>>()
        let near = box(Double(WaterLilies.range)), far = box(Double(Paddlers.range))
        for lake in all.lakes where lake.ring.count >= 3 {
            // (The same lake comes with more than one window of the map.)
            if let key = lake.key, !seen.insert(key).inserted { continue }
            let low = lake.ring.reduce(lake.ring[0]) { simd_min($0, $1) }, high = lake.ring.reduce(lake.ring[0]) { simd_max($0, $1) }
            guard low.x < far.maxEast, high.x > far.minEast, low.y < far.maxNorth, high.y > far.minNorth, WaterLilies.isStill(lake, rivers: all.rivers) else { continue }
            if lilies {
                var foam = MeshData(), banks: [ReedBelt.Bank] = []
                WaterShine.addShore(ring: lake.ring, holes: lake.holes, clip: near, level: lake.level, heightAt: heightAt, into: &foam, banks: &banks)
                for patch in WaterLilies.patches(on: lake, banks: banks, birds: all.birds, herons: all.herons, obstacles: obstacles, isKnown: isKnown, heightAt: heightAt, wayDistance: { route.distanceToRoute(east: $0, north: $1, limit: 150) }) where taken.insert(patch.cell).inserted { patches.append(patch) }
            }
            if paddlers {
                let way = { (east: Double, north: Double) in route.farDistance(east: east, north: north) }
                let boats = Set(LakeBoats.boats(on: lake, clip: far, wayDistance: { _, _ in 0 }).map(\.cell))
                groups += Paddlers.groups(on: lake, clip: far, boats: boats, birds: all.birds, obstacles: obstacles, isKnown: isKnown, wayDistance: way)
            }
        }
        func distance(_ p: SIMD3<Float>) -> Double { hypot(Double(p.x) - rider.x, Double(-p.z) - rider.y) }
        return (Array(patches.sorted { distance($0.centre) < distance($1.centre) }.prefix(WaterLilies.limit)), Array(groups.sorted { distance($0.boats[0].centre) < distance($1.boats[0].centre) }.prefix(Paddlers.limit)))
    }

    /// The level of a lake is measured better during a ride: things on it keep their place and take the height that it has now.
    public static func level(of key: LakeKey?, in lakes: [LakeBoats.Lake], before: Float) -> Float { lakes.first { $0.key == key && key != nil }.map { Float($0.level) } ?? before }
}
