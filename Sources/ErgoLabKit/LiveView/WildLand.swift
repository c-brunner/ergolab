// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// What must be known of a piece of land before wild animals are put there (`Crows`, `Fox`, `Hare`, `Swallows`): what grows there, what stands there, and what else was made up there.
public struct WildLand {
    public var route: LocalRoute, season: LiveSeason, treeline: Double
    public var ground: YardLife.Ground
    /// Single trees, and lines that nobody walks through: walls, fences, hedges, streams, railways, streets (the half of their width).
    var trees: [SIMD2<Double>], lines: [(points: [SIMD2<Double>], half: Double)]
    /// Herds, bales, sprinklers, scarecrows, deer, what stands at the woods (`LandLife.taken`, from outside), and the animals of this kind that have a place already.
    var taken: [(middle: SIMD2<Double>, radius: Double)] = []

    public init(route: LocalRoute, season: LiveSeason, treeline: Double, ground: YardLife.Ground, trees: [SIMD2<Double>] = [], lines: [(points: [SIMD2<Double>], half: Double)] = []) {
        self.route = route; self.season = season; self.treeline = treeline; self.ground = ground; self.trees = trees; self.lines = lines
    }

    /// The land along the way between two distances. `data`: the detail pieces of the map around it; `seed`: that of the scenery; `halfWidth`: of the way.
    public init(route: LocalRoute, from start: Double, to end: Double, season: LiveSeason, treeline: Double, sunElevation: Double, precipitation: PrecipitationKind, data: [OSMData], seed: UInt64 = 7,
                halfWidth: (_ along: Double) -> Double, landClass: @escaping (_ place: SIMD2<Double>) -> LandClass, heightAt: @escaping (_ east: Double, _ north: Double) -> Double?) {
        // (Only what is near: a piece of the map has thousands of points.)
        var low = SIMD2(repeating: Double.infinity), high = -low
        for s in stride(from: start - 20, through: end + 20, by: 20) { let p = route.point(at: s); low = simd_min(low, p); high = simd_max(high, p) }
        low -= 260; high += 260
        func isNear(_ points: [SIMD2<Double>]) -> Bool {
            guard let first = points.first else { return false }
            let a = points.reduce(first) { simd_min($0, $1) }, b = points.reduce(first) { simd_max($0, $1) }
            return a.x < high.x && b.x > low.x && a.y < high.y && b.y > low.y
        }
        func near<T>(_ all: (OSMData) -> [T], _ points: (T) -> [SIMD2<Double>]) -> [T] { data.flatMap(all).filter { isNear(points($0)) } }
        let ground = YardLife.Ground(landClass: landClass, houses: near({ $0.buildings }, { $0.ring }).map(\.ring),
                                     rows: near({ $0.polygons }, { $0.ring }).filter { $0.crop != nil }.map(\.ring), heightAt: heightAt)
        self.init(route: route, season: season, treeline: treeline, ground: ground, trees: data.flatMap(\.trees).map(\.position).filter { isNear([$0]) },
                  lines: near({ $0.barriers }, { $0.points }).map { ($0.points, 0.3) } + near({ $0.waterways }, { $0.points }).filter { !$0.isCovered }.map { ($0.points, $0.width / 2) }
                    + near({ $0.railways }, { $0.points }).map { ($0.points, 2) }
                    // (With the verge: streets lie a little above the land.)
                    + near({ $0.streets }, { $0.points }).map { ($0.points, $0.kind.width / 2 + 1.2) })
        // Where the scenery puts herds and bales (the same rolls as there), and the water of the sprinklers.
        for piece in max(Int((start - 150) / FieldLife.spacing), 0)...max(Int((end + 150) / FieldLife.spacing), 0) {
            for (number, side) in [-1.0, 1.0].enumerated() {
                var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, number, seed &+ 500))
                let s = min(Double(piece) * FieldLife.spacing + random.range(10, 90), route.totalMeters), t = route.tangent(at: s)
                let middle = route.point(at: s) + SIMD2(t.y, -t.x) * side * (halfWidth(s) + random.range(24, 62))
                guard let kind = FieldLife.kind(piece: piece, side: number, land: landClass(middle), season: season, seed: seed) else { continue }
                taken.append((middle, kind == .cows ? 25 : kind == .sheep ? 18 : 31))
            }
        }
        if WaterJets.sprinkle(season: season, sunElevation: sunElevation, precipitation: precipitation) {
            taken += WaterJets.sprinklers(route: route, from: max(start - 150, 0), to: end + 150, seed: seed, isFree: { ground.isField($0) }, heightAt: heightAt).map { (SIMD2(Double($0.x), Double(-$0.z)), 19) }
        }
        var sowed = ground
        sowed.streets = data.flatMap(\.streets).map(\.points)          // (as in `YardLife`)
        taken += YardLife.scarecrows(route: route, from: max(start - 150, 0), to: end + 150, season: season, seed: seed, on: sowed).map { (SIMD2(Double($0.x), Double(-$0.z)), 14) }
        if RoeDeer.areOut(sunElevation: sunElevation) {
            for piece in max(Int((start - 80) / AlpineAnimals.length), 0)...max(Int((end + 80) / AlpineAnimals.length), 0) {
                for deer in RoeDeer.animals(piece: piece, route: route, treeline: treeline, isMeadow: { [.meadow, .farmland].contains(landClass(SIMD2($0, $1))) }, isWood: { landClass(SIMD2($0, $1)) == .forest }, heightAt: heightAt) ?? [] {
                    taken.append((SIMD2(Double(deer.foot.x), Double(-deer.foot.z)), 12))
                }
            }
        }
    }

    /// What stands at the woods. A raised hide is higher than swallows fly: they go round it as round a tree.
    public mutating func add(_ things: [(middle: SIMD2<Double>, radius: Double, isTall: Bool)]) {
        taken += things.map { ($0.middle, $0.radius) }
        trees += things.filter(\.isTall).map(\.middle)
    }

    /// Whether nothing stands within `clear` metres of a place on one of these kinds of land, and the way is at least `way` metres off.
    func isFree(_ p: SIMD2<Double>, on land: Set<LandClass>, clear: Double, way: Double, amongOthers: Bool = false) -> Bool {
        land.contains(ground.landClass(p)) && route.distanceToRoute(east: p.x, north: p.y, limit: way) >= way && (amongOthers || !taken.contains { simd_distance($0.middle, p) < $0.radius + clear })
            && !trees.contains { simd_distance($0, p) < clear + 0.6 } && !ground.houses.contains { WaterBirds.isNear($0, p, clear + 0.6) } && !ground.rows.contains { PolygonTriangulator.contains($0, p) }
    }
    /// Whether no street, wall, fence, hedge, stream or railway is within `clear` metres.
    func hasNoLine(near p: SIMD2<Double>, _ clear: Double) -> Bool { !lines.contains { Self.isNear($0.points, p, clear + $0.half) } }
    static func isNear(_ line: [SIMD2<Double>], _ p: SIMD2<Double>, _ width: Double) -> Bool {
        zip(line, line.dropFirst()).contains { a, b in
            let d = b - a, length = simd_length_squared(d), t = length > 0 ? min(max(simd_dot(p - a, d) / length, 0), 1) : 0
            return simd_distance(a + d * t, p) < width
        }
    }
    static func scene(_ p: SIMD2<Double>, _ height: Double) -> SIMD3<Float> { SIMD3(Float(p.x), Float(height), Float(-p.y)) }

    /// Whether one who comes along the way sees a small animal at a place: from two of five places before it, past the rises of the ground and the houses. `nil`: the heights are not there yet.
    func isSeen(_ p: SIMD2<Double>, along: Double) -> Bool? {
        guard let foot = ground.heightAt(p.x, p.y) else { return nil }
        var seen = 0
        for before in [80.0, 60, 45, 30, 15] {
            let from = route.point(at: max(along - before, 0)), far = simd_distance(from, p)
            guard let road = ground.heightAt(from.x, from.y) else { return nil }
            var isFree = true
            for d in stride(from: 4, to: far - 1.5, by: 3) where isFree {
                let share = d / far, q = from + (p - from) * share
                guard let h = ground.heightAt(q.x, q.y) else { return nil }
                isFree = h < road + 2.4 + (foot + 0.4 - road - 2.4) * share && !ground.houses.contains { PolygonTriangulator.contains($0, q) }
            }
            seen += isFree ? 1 : 0
        }
        return seen > 1
    }

    /// A place at a distance along the way and metres to its right.
    func place(_ along: Double, _ right: Double) -> SIMD2<Double> { let t = route.tangent(at: along); return route.point(at: along) + SIMD2(t.y, -t.x) * right }
}

/// A line through the land or the air on which an animal moves at a speed of its own: places at equal steps.
public struct WildTrack: Sendable, Equatable {
    public private(set) var places: [SIMD3<Float>], step: Float, isClosed: Bool

    /// `corners`: any line; it is cut into equal steps of about `step` metres.
    init(_ corners: [SIMD3<Float>], step: Float, isClosed: Bool = false) {
        let line = isClosed ? corners + corners.prefix(1) : corners
        var along: [Float] = [0]
        for (a, b) in zip(line, line.dropFirst()) { along.append(along.last! + simd_distance(a, b)) }
        let count = max(Int((along.last! / step).rounded()), 2), exact = along.last! / Float(count)
        var k = 0
        places = (0...count).map { n in
            let s = Float(n) * exact
            while k + 2 < along.count, along[k + 1] < s { k += 1 }
            let whole = along[k + 1] - along[k]
            return simd_mix(line[k], line[k + 1], SIMD3(repeating: whole > 0 ? min(max((s - along[k]) / whole, 0), 1) : 0))
        }
        if isClosed { places.removeLast() }
        self.step = exact
        self.isClosed = isClosed
    }

    public var length: Float { Float(isClosed ? places.count : places.count - 1) * step }

    public func place(_ s: Float) -> SIMD3<Float> {
        let count = places.count, at = s / step, low = at.rounded(.down), share = at - low
        if isClosed {
            // (A soft curve through the places: in the air every corner is seen.)
            let k = Int(low) % count
            func p(_ n: Int) -> SIMD3<Float> { places[((k + n) % count + count) % count] }
            let a = p(-1), b = p(0), c = p(1), d = p(2), x = share, first = (c - a) * x, second = (2 * a - 5 * b + 4 * c - d) * (x * x), third = (3 * b - a - 3 * c + d) * (x * x * x)
            return b + (first + second + third) * 0.5
        }
        if at <= 0 { return places[0] }
        if Int(low) >= count - 1 { return places[count - 1] }
        return simd_mix(places[Int(low)], places[Int(low) + 1], SIMD3(repeating: share))
    }
    /// The way it goes there, looked at over `reach` metres to both sides.
    public func ahead(_ s: Float, reach: Float) -> SIMD3<Float> {
        let d = place(s + reach) - place(s - reach)
        return simd_length(d) > 1e-4 ? simd_normalize(d) : SIMD3(0, 0, -1)
    }

    /// The turn (about the upright axis) and the climb with which something that looks along -z looks along a direction.
    static func turn(_ d: SIMD3<Float>) -> Float { atan2(-d.x, -d.z) }
    static func climb(_ d: SIMD3<Float>) -> Float { atan2(d.y, max((d.x * d.x + d.z * d.z).squareRoot(), 1e-4)) }
    static func orientation(_ d: SIMD3<Float>, roll: Float = 0) -> simd_quatf {
        simd_quatf(angle: turn(d), axis: [0, 1, 0]) * simd_quatf(angle: climb(d), axis: [1, 0, 0]) * simd_quatf(angle: roll, axis: [0, 0, 1])
    }
    /// How fast it turns to the left there (radians a metre).
    func bend(_ s: Float, reach: Float) -> Float {
        let a = Self.turn(place(s) - place(s - reach)), b = Self.turn(place(s + reach) - place(s))
        return Float(RiderMotion.angleDifference(from: Double(a), to: Double(b))) / reach
    }

    /// Corners cut off, some times over.
    static func soften(_ line: [SIMD2<Double>], times: Int) -> [SIMD2<Double>] {
        var line = line
        for _ in 0..<times where line.count > 2 {
            var next = [line[0]]
            for (a, b) in zip(line, line.dropFirst()) { next += [a + (b - a) * 0.25, a + (b - a) * 0.75] }
            line = next + [line[line.count - 1]]
        }
        return line
    }
    /// A line over the ground. `nil`: the heights are not there yet.
    static func onGround(_ line: [SIMD2<Double>], step: Float, heightAt: (_ east: Double, _ north: Double) -> Double?) -> WildTrack? {
        let flat = WildTrack(line.map { WildLand.scene($0, 0) }, step: step)
        var made = flat
        for k in flat.places.indices {
            guard let h = heightAt(Double(flat.places[k].x), Double(-flat.places[k].z)) else { return nil }
            made.places[k].y = Float(h)
        }
        return made
    }
}

/// The wild animals of a piece of the way. Decided once and kept, so that nothing starts again when more of the map or of the heights arrives.
public enum WildAnimals {
    public static let length = 280.0, ahead = 620.0, behind = 260.0

    public struct Wishes: Sendable, Equatable {
        public var crows: Bool, fox: Bool, hare: Bool, swallows: Bool
        public init(crows: Bool, fox: Bool, hare: Bool, swallows: Bool) { self.crows = crows; self.fox = fox; self.hare = hare; self.swallows = swallows }
        public var isEmpty: Bool { !crows && !fox && !hare && !swallows }
    }
    public struct Piece: Sendable, Equatable { public var crows: FieldCrows.Flock?, fox: Fox.Walk?, hare: Hare.Seat?, swallows: [Swallows.Swallow] = [] }

    public static func pieces(at distance: Double, total: Double) -> [Int] {
        guard total > 0 else { return [] }
        let last = Int(min(distance + ahead, total - 1) / length)
        return Array(min(max(Int((distance - behind) / length), 0), last)...last)
    }

    /// `nil`: some heights are not there yet.
    public static func piece(_ k: Int, wishes: Wishes, on land: WildLand) -> Piece? {
        var land = land, piece = Piece()
        func take(_ track: WildTrack, _ radius: Double) { for p in track.places.enumerated() where p.offset % 4 == 0 { land.taken.append((SIMD2(Double(p.element.x), Double(-p.element.z)), radius)) } }
        if wishes.fox {
            guard let fox = Fox.walk(piece: k, on: land) else { return nil }
            piece.fox = fox.first
            if let one = fox.first { take(one.track, 5) }
        }
        if wishes.crows {
            guard let crows = FieldCrows.flock(piece: k, on: land) else { return nil }
            piece.crows = crows.first
            if let one = crows.first { land.taken.append((SIMD2(Double(one.middle.x), Double(-one.middle.z)), FieldCrows.radius + 3)) }
        }
        if wishes.hare {
            guard let hare = Hare.seat(piece: k, on: land) else { return nil }
            piece.hare = hare.first
        }
        if wishes.swallows {
            guard let swallows = Swallows.swallows(piece: k, on: land) else { return nil }
            piece.swallows = swallows
        }
        return piece
    }
}

/// Parts of the meshes that the wild animals share.
enum WildShape {
    typealias I = ObjectPalette.Index

    /// A body along the line of its rings: place, half its width and half its height.
    static func body(_ mesh: inout MeshData, _ rings: [(at: SIMD3<Float>, wide: Float, high: Float)], sides: Int = 8, _ colour: Int) {
        let right = SIMD3<Float>(1, 0, 0)
        mesh.addLoft(rings.indices.map { k in
            let along = rings[min(k + 1, rings.count - 1)].at - rings[max(k - 1, 0)].at, up = simd_length(along) > 1e-5 ? simd_normalize(simd_cross(right, simd_normalize(along))) : SIMD3(0, 1, 0)
            return LoftSection(centre: rings[k].at, right: right, up: up, radiusRight: rings[k].wide, radiusUp: rings[k].high)
        }, sides: sides, paletteIndex: colour)
    }
    static func ball(_ mesh: inout MeshData, _ c: SIMD3<Float>, _ r: SIMD3<Float>, along: SIMD3<Float> = SIMD3(0, 0, -1), sides: Int = 7, rings: Int = 5, _ colour: Int) {
        let axis = simd_normalize(along), right = SIMD3<Float>(1, 0, 0)
        mesh.addEllipsoid(center: c, radii: r, axisX: right, axisY: axis, axisZ: simd_normalize(simd_cross(right, axis)), sides: sides, rings: rings, paletteIndex: colour)
    }
    /// A face that is seen from both sides.
    static func sheet(_ mesh: inout MeshData, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>?, _ colour: Int, below: Int? = nil) {
        let middle = (a + b + c) / 3, cross = simd_cross(b - a, c - a), n = simd_length(cross) > 1e-9 ? simd_normalize(cross) : SIMD3(0, 1, 0), up = n.y < 0 ? -n : n
        for (from, one) in [(middle - up, colour), (middle + up, below ?? colour)] {
            let uv = ObjectPalette.uv(one)
            if let d { mesh.addFlatQuad(a, b, c, d, uv: uv, awayFrom: from) } else { mesh.addFlatTriangle(a, b, c, uv: uv, awayFrom: from) }
        }
    }
    static func sheet(_ mesh: inout MeshData, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ colour: Int) { sheet(&mesh, a, b, c, nil, colour) }
    /// A leg of two bones whose foot is at a place; the knee goes to `bend` (-1 forward, 1 back).
    static func leg(_ mesh: inout MeshData, hip: SIMD3<Float>, foot: SIMD3<Float>, bones: SIMD2<Float>, bend: Float, thick: SIMD2<Float>, _ upper: Int, _ lower: Int) {
        let way = foot - hip, far = min(max(simd_length(way), abs(bones.x - bones.y) + 0.02), (bones.x + bones.y) * 0.999), axis = simd_normalize(way), along = (far * far + bones.x * bones.x - bones.y * bones.y) / (2 * far)
        let out = simd_normalize(SIMD3(0, axis.z, -axis.y) * (axis.y < 0 ? 1 : -1)), knee = hip + axis * along + out * (max(bones.x * bones.x - along * along, 0).squareRoot() * bend)
        mesh.addLimb(from: hip, to: knee, radii: [SIMD2(repeating: thick.x), SIMD2(repeating: (thick.x + thick.y) / 2)], sides: 6, paletteIndex: upper, roundA: thick.x > 0.04, roundB: thick.x > 0.04)
        mesh.addLimb(from: knee, to: hip + axis * far, radii: [SIMD2(repeating: (thick.x + thick.y) / 2), SIMD2(repeating: thick.y)], sides: 6, paletteIndex: lower, roundA: false, roundB: false)
    }
    /// Where a foot is in its step: from `reach` in front to `reach` behind while it carries (a share `carries` of the step), and back through the air. `phase` counts whole steps.
    static func step(_ phase: Float, carries: Float) -> (ahead: Float, lift: Float) {
        let p = phase - phase.rounded(.down)
        if p < carries { return (1 - 2 * p / carries, 0) }
        let t = (p - carries) / (1 - carries)
        return (-1 + 2 * t * t * (3 - 2 * t), sin(.pi * t))
    }

    /// A wing: points of its front and back edge from the body to the tip (outwards, back), and the joint from which on it bends on its own.
    struct Wing { var front: [SIMD2<Float>], back: [SIMD2<Float>], joint: Float, root: SIMD3<Float>, inner: Int, outer: Int, below: Int }
    /// How a wing stands at a moment of a beat (0 ... 1): the arm goes first, the hand follows. `nil` = it glides.
    static func stand(_ beat: Float?, high: Float, rest: Float) -> (arm: Float, hand: Float) {
        guard let beat else { return (rest, rest * 0.4) }
        let a = beat * 2 * .pi
        // (At the beginning and the end of a beat it stands as in gliding.)
        let near = (1 + cos(a)) / 2
        return (rest + high * sin(a), rest * 0.4 + high * (sin(a - 0.75) + 0.68 * near * near * near * near))
    }
    static func onWing(_ p: SIMD2<Float>, _ wing: Wing, side: Float, _ stand: (arm: Float, hand: Float)) -> SIMD3<Float> {
        let arm = min(p.x, wing.joint), hand = max(p.x - wing.joint, 0)
        return SIMD3(side * (wing.root.x + cos(stand.arm) * arm + cos(stand.hand) * hand), wing.root.y + sin(stand.arm) * arm + sin(stand.hand) * hand, wing.root.z + p.y)
    }
    static func wings(_ mesh: inout MeshData, _ wing: Wing, _ stand: (arm: Float, hand: Float)) {
        for side: Float in [-1, 1] {
            for k in 0..<wing.front.count - 1 {
                func at(_ p: SIMD2<Float>) -> SIMD3<Float> { onWing(p, wing, side: side, stand) }
                let isOuter = wing.front[k].x >= wing.joint - 0.001
                sheet(&mesh, at(wing.front[k]), at(wing.front[k + 1]), at(wing.back[k + 1]), at(wing.back[k]), isOuter ? wing.outer : wing.inner, below: isOuter ? wing.outer : wing.below)
            }
        }
    }
}
