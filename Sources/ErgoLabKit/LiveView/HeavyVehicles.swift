// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Large vehicles among the oncoming ones (`RoadTraffic`): a snow plough in winter, a timber lorry with a trailer, a coach. Simple shapes of no make and without
/// lettering; they look along -z, their wheels at y = 0, the middle between their axles at z = 0.
public enum HeavyVehicles {
    public static let looks = 3
    private typealias I = ObjectPalette.Index

    // MARK: When

    /// In winter while it snows, or on a road that lies in the snow.
    public static func ploughs(season: LiveSeason, precipitation: PrecipitationKind, altitude: Double, snowLine: Double) -> Bool {
        season == .winter && precipitation != .rain && (precipitation == .snow || altitude > snowLine)
    }
    /// From before sunrise to after sunset, not while it snows.
    public static func hauls(sunElevation: Double, precipitation: PrecipitationKind) -> Bool { sunElevation > -9 && precipitation != .snow }
    /// At any hour, but not while it snows.
    public static func tours(precipitation: PrecipitationKind) -> Bool { precipitation != .snow }

    // MARK: On the road

    /// From the middle of the lorry back to the middle of its trailer (m).
    public static let trailer = 7.7
    /// Between the axles (of two axles close together: their middle).
    public static func wheelbase(_ kind: RoadTraffic.Kind) -> Double { switch kind { case .coach: 5.6; case .timber: 4.2; default: 3.4 } }
    public static let trailerWheelbase = 2.6
    /// The tightest bend that a coach or a timber lorry drives without leaving its lane (m), and the narrowest road.
    static let tightest = 30.0, narrowest = 5.9

    /// Whether no bend between two distances is too tight for the long ones, and the road is wide enough.
    public static func fits(from start: Double, to end: Double, route: LocalRoute, surfaces: RouteSurfaces?) -> Bool {
        var s = max(start, 0)
        while s < min(end, route.totalMeters) {
            let middle = min(max(s, 7), max(route.totalMeters - 7, 7)), a = route.tangent(at: middle + 6), b = route.tangent(at: middle - 6)
            if acos(min(max(simd_dot(a, b), -1), 1)) > 12 / tightest || surfaces.map({ $0.width(at: s) < narrowest }) ?? false { return false }
            s += 5
        }
        return true
    }

    /// The middle of the oncoming lane (straight on beyond the ends of the course).
    static func lane(at s: Double, route: LocalRoute, surfaces: RouteSurfaces) -> SIMD2<Double> {
        let inside = min(max(s, 0), route.totalMeters), t = route.tangent(at: inside)
        return route.point(at: inside) + t * (s - inside) - SIMD2(t.y, -t.x) * surfaces.width(at: inside) / 4
    }
    /// Where the two axles are, both in the middle of the lane: only so does a long vehicle stay in it in a bend. It drives towards the start.
    public static func axles(along: Double, wheelbase: Double, route: LocalRoute, surfaces: RouteSurfaces) -> (front: SIMD2<Double>, back: SIMD2<Double>) {
        (lane(at: along - wheelbase / 2, route: route, surfaces: surfaces), lane(at: along + wheelbase / 2, route: route, surfaces: surfaces))
    }
    /// Place and direction of a body on its axles; the heights are those of the road under them.
    public static func pose(_ axles: (front: SIMD2<Double>, back: SIMD2<Double>), front: Double, back: Double) -> (position: SIMD3<Float>, orientation: simd_quatf) {
        let d = axles.front - axles.back, middle = (axles.front + axles.back) / 2
        return (SIMD3(Float(middle.x), Float((front + back) / 2), Float(-middle.y)),
                simd_quatf(angle: Float(atan2(-d.x, d.y)), axis: [0, 1, 0]) * simd_quatf(angle: Float(atan2(front - back, simd_length(d))), axis: [1, 0, 0]))
    }

    /// The parts of the ride that are main roads (from one that joins villages up), looked at every 20 m between two distances: a coach or a timber lorry takes no lane.
    /// The numbers are those of the pieces of 20 m.
    public static func mainRoad(_ streets: [OSMStreet], route: LocalRoute, from start: Double, to end: Double) -> Set<Int> {
        let main = streets.filter { $0.kind == .primary || $0.kind == .secondary }
        var found = Set<Int>()
        for n in Int(start / 20)..<max(Int((min(end, route.totalMeters) / 20).rounded(.up)), Int(start / 20)) {
            let s = Double(n) * 20 + 10, p = route.point(at: s), t = route.tangent(at: s)
            if main.contains(where: { street in RoadPosts.nearest(on: street.points, to: p).map { $0.distance < 14 && abs(simd_dot($0.direction, t)) > 0.75 } ?? false }) { found.insert(n) }
        }
        return found
    }
    public static func isMain(_ pieces: Set<Int>, from start: Double, to end: Double) -> Bool {
        let first = Int(max(start, 0) / 20), last = Int(max(end, 0) / 20)
        // (Now and then a crossing or a wrong match hides a piece.)
        return first <= last && (first...last).count { !pieces.contains($0) } <= (last - first + 1) / 12
    }

    // MARK: Lamps

    public static func lamps(_ kind: RoadTraffic.Kind) -> [SIMD3<Float>] {
        switch kind {
        case .coach: [SIMD3(-0.92, 0.72, -5.32), SIMD3(0.92, 0.72, -5.32)]
        case .timber: [SIMD3(-0.88, 0.8, -3.45), SIMD3(0.88, 0.8, -3.45)]
        // (Over the blade.)
        default: [SIMD3(-0.8, 1.62, -3.05), SIMD3(0.8, 1.62, -3.05)]
        }
    }
    /// The orange lights on the cab of the plough.
    public static let beacons = [SIMD3<Float>(-0.72, 2.93, -2.1), SIMD3<Float>(0.72, 2.93, -2.1)]
    /// 0 ... 1: how a turning light looks to somebody at one place: a short flash each turn. The two of them turn against each other.
    public static func beacon(_ n: Int, time: Double) -> Float {
        let turn = cos(time * 2 * .pi / 0.95 + Double(n) * .pi)
        return 0.16 + 0.84 * Float(pow(max(turn, 0), 3))
    }
    /// Where the snow leaves the blade: its right end, at the edge of the road; and the way it flies.
    public static let throwPlace = SIMD3<Float>(1.35, 0.35, -3.35), throwWay = simd_normalize(SIMD3<Float>(1, 0, -0.35))

    // MARK: Wheels

    public static func wheels(_ kind: RoadTraffic.Kind) -> [RoadVehicles.Wheel] {
        func pair(_ x: Float, _ z: Float, _ radius: Float, _ half: Float, _ hub: Int) -> [RoadVehicles.Wheel] { [-x, x].map { RoadVehicles.Wheel(place: SIMD3($0, radius, z), radius: radius, half: half, hub: hub, isLugged: false) } }
        switch kind {
        case .coach: return pair(1.05, -2.8, 0.48, 0.15, I.metal) + pair(1.02, 2.8, 0.48, 0.18, I.metal)
        case .timber: return pair(1.0, -2.1, 0.5, 0.15, I.metal) + pair(0.95, 1.55, 0.5, 0.2, I.metal) + pair(0.95, 2.65, 0.5, 0.2, I.metal)
        default: return pair(1.0, -1.7, 0.5, 0.15, I.metal) + pair(0.95, 1.7, 0.5, 0.2, I.metal)
        }
    }
    public static let trailerWheels = [Float(-0.95), 0.95].flatMap { x in [Float(-1.3), 1.3].map { RoadVehicles.Wheel(place: SIMD3(x, 0.46, $0), radius: 0.46, half: 0.2, hub: I.metal, isLugged: false) } }

    // MARK: Meshes

    /// All of them: the plough, then each look of the lorry, of its trailer and of the coach. Without `wheels` they are put on as turning ones.
    public static func meshes(wheels: Bool) -> [MeshData] {
        func whole(_ mesh: MeshData, _ all: [RoadVehicles.Wheel]) -> MeshData {
            var mesh = mesh
            if wheels {
                for wheel in all {
                    var part = RoadVehicles.mesh(of: wheel.form)
                    for k in part.positions.indices { part.positions[k] += wheel.place }
                    mesh.append(part)
                }
            }
            return mesh
        }
        return [whole(plough(), Self.wheels(.plough))] + (0..<looks).map { whole(lorry(look: $0), Self.wheels(.timber)) } + (0..<looks).map { whole(logTrailer(look: $0), trailerWheels) }
            + (0..<looks).map { whole(coach(look: $0), Self.wheels(.coach)) }
    }
    public static let meshCount = 1 + 3 * looks
    public static func meshIndex(_ kind: RoadTraffic.Kind, look: Int) -> Int { switch kind { case .timber: 1 + look % looks; case .coach: 1 + 2 * looks + look % looks; default: 0 } }
    public static func trailerIndex(look: Int) -> Int { 1 + looks + look % looks }

    private static func box(_ mesh: inout MeshData, _ low: SIMD3<Float>, _ high: SIMD3<Float>, _ colour: Int) {
        mesh.addOrientedBox(base: SIMD3((low.x + high.x) / 2, low.y, (low.z + high.z) / 2), right: SIMD3(1, 0, 0), forward: SIMD3(0, 0, -1), halfRight: (high.x - low.x) / 2, halfForward: (high.z - low.z) / 2, height: high.y - low.y, paletteIndex: colour)
    }
    /// An upright plate that looks along z.
    private static func plate(_ mesh: inout MeshData, _ low: SIMD2<Float>, _ high: SIMD2<Float>, z: Float, _ colour: Int) {
        mesh.addFlatQuad(SIMD3(low.x, low.y, z), SIMD3(high.x, low.y, z), SIMD3(high.x, high.y, z), SIMD3(low.x, high.y, z), uv: ObjectPalette.uv(colour), awayFrom: SIMD3(0, low.y, 0))
    }
    /// The dark half round over a wheel, on both sides.
    private static func arch(_ mesh: inout MeshData, x: Float, z: Float, radius r: Float, y: Float) {
        for side in [-x, x] {
            func rim(_ k: Int) -> SIMD3<Float> { let a = Float(k) / 8 * .pi; return SIMD3(side, y + sin(a) * r, z + cos(a) * r) }
            for k in 0..<8 { mesh.addFlatTriangle(SIMD3(side, y, z), rim(k), rim(k + 1), uv: ObjectPalette.uv(I.tyre), awayFrom: SIMD3(0, y, z)) }
        }
    }

    /// The cab of a lorry from its front at `front` to its back at `back`: painted below, glass above, a roof.
    private static func addCab(_ mesh: inout MeshData, front: Float, back: Float, paint: Int, wide: Float = 1.15, roof: Float = 2.75) {
        let belt: Float = 1.65, floor: Float = 0.55, inside = SIMD3<Float>(0, 1.6, (front + back) / 2), glass = ObjectPalette.uv(I.window)
        box(&mesh, SIMD3(-wide, floor, front), SIMD3(wide, belt, back), paint)
        let low = [SIMD2(-wide * 0.99, front + 0.02), SIMD2(wide * 0.99, front + 0.02), SIMD2(wide * 0.99, back), SIMD2(-wide * 0.99, back)], high = [SIMD2(-wide * 0.93, front + 0.22), SIMD2(wide * 0.93, front + 0.22), SIMD2(wide * 0.93, back), SIMD2(-wide * 0.93, back)]
        for k in 0..<4 {
            let n = (k + 1) % 4, a = SIMD3(low[k].x, belt, low[k].y), b = SIMD3(low[n].x, belt, low[n].y), c = SIMD3(high[n].x, roof, high[n].y), d = SIMD3(high[k].x, roof, high[k].y)
            // (No window at the back.)
            mesh.addFlatQuad(a, b, c, d, uv: k == 2 ? ObjectPalette.uv(paint) : glass, awayFrom: inside)
            mesh.addBeam(from: a, to: d, width: 0.13, height: 0.13, paletteIndex: paint)
        }
        // (The glass of the doors ends before the back.)
        for x in [-wide, wide] { mesh.addFlatQuad(SIMD3(x, belt, back - 0.55), SIMD3(x, belt, back), SIMD3(x * 0.945, roof, back), SIMD3(x * 0.945, roof, back - 0.55), uv: ObjectPalette.uv(paint), awayFrom: inside) }
        box(&mesh, SIMD3(-wide * 0.95, roof, front + 0.18), SIMD3(wide * 0.95, roof + 0.12, back), paint)
        // Grille, bumper, plate without letters, mirrors.
        plate(&mesh, SIMD2(-0.68, 0.98), SIMD2(0.68, 1.5), z: front - 0.012, I.tyre)
        for y: Float in [1.1, 1.24, 1.38] { plate(&mesh, SIMD2(-0.62, y - 0.02), SIMD2(0.62, y + 0.02), z: front - 0.02, I.metal) }
        box(&mesh, SIMD3(-wide, 0.42, front - 0.08), SIMD3(wide, 0.68, front + 0.25), I.post)
        plate(&mesh, SIMD2(-0.26, 0.48), SIMD2(0.26, 0.59), z: front - 0.092, I.postWhite)
        for x: Float in [-1, 1] { box(&mesh, SIMD3(x * (wide + 0.09) - 0.07, 1.85, front + 0.05), SIMD3(x * (wide + 0.09) + 0.07, 2.3, front + 0.13), I.tyre) }
    }
    private static func addLamps(_ mesh: inout MeshData, _ places: [SIMD3<Float>]) { for p in places { box(&mesh, p + SIMD3(-0.15, -0.09, 0), p + SIMD3(0.15, 0.09, 0.07), I.lampGlass) } }

    /// The plough: an orange lorry with a hopper for grit and a blade across the front, its right end further back, so that the snow goes to the edge of the road.
    public static func plough() -> MeshData {
        var mesh = MeshData()
        addCab(&mesh, front: -3.0, back: -1.15, paint: I.jersey, roof: 2.65)
        addLamps(&mesh, lamps(.plough))
        for x: Float in [-0.8, 0.8] { mesh.addBeam(from: SIMD3(x, 1.0, -2.95), to: SIMD3(x, 1.6, -3.0), width: 0.06, height: 0.06, paletteIndex: I.post) }
        arch(&mesh, x: 1.158, z: -1.7, radius: 0.6, y: 0.52)
        box(&mesh, SIMD3(-0.45, 0.62, -1.4), SIMD3(0.45, 0.85, 2.9), I.post)
        // The hopper, narrower below, with a grid of bars over the grit.
        let top: [SIMD2<Float>] = [SIMD2(-1.1, -0.95), SIMD2(1.1, -0.95), SIMD2(1.1, 2.75), SIMD2(-1.1, 2.75)], middle = SIMD3<Float>(0, 1.6, 0.9)
        for k in 0..<4 {
            let n = (k + 1) % 4
            func at(_ m: Int, _ y: Float, _ share: Float) -> SIMD3<Float> { SIMD3(top[m].x * share, y, (top[m].y - 0.9) * (share + 1) / 2 + 0.9) }
            mesh.addFlatQuad(at(k, 1.65, 1), at(n, 1.65, 1), at(n, 2.3, 1), at(k, 2.3, 1), uv: ObjectPalette.uv(I.jersey), awayFrom: middle)
            mesh.addFlatQuad(at(k, 0.98, 0.55), at(n, 0.98, 0.55), at(n, 1.65, 1), at(k, 1.65, 1), uv: ObjectPalette.uv(I.metal), awayFrom: middle)
        }
        mesh.addFlatQuad(SIMD3(-1.1, 2.22, -0.95), SIMD3(1.1, 2.22, -0.95), SIMD3(1.1, 2.22, 2.75), SIMD3(-1.1, 2.22, 2.75), uv: ObjectPalette.uv(I.wallStone), awayFrom: middle)
        for z: Float in [-0.95, 0.28, 1.5, 2.75] { mesh.addBeam(from: SIMD3(-1.1, 2.3, z), to: SIMD3(1.1, 2.3, z), width: 0.08, height: 0.08, paletteIndex: I.post) }
        // The spreader and the lights at the back.
        mesh.addCone(base: SIMD3(0, 0.42, 3.05), radius: 0.32, height: 0.16, sides: 10, rotation: 0, paletteIndex: I.metal, bottom: true)
        for x: Float in [-0.95, 0.95] { box(&mesh, SIMD3(x - 0.12, 0.85, 2.76), SIMD3(x + 0.12, 1.0, 2.82), I.postRed) }
        for x: Float in [-0.98, 0.98] { box(&mesh, SIMD3(x - 0.2, 1.03, 1.1), SIMD3(x + 0.2, 1.08, 2.3), I.post) }
        // The blade: four strips of a hollow plate, seen from both sides, a dark edge on the road, arms to the lorry, two rods that show its ends.
        let ends = (left: SIMD3<Float>(-1.38, 0, -4.0), right: SIMD3<Float>(1.38, 0, -3.4)), along = simd_normalize(ends.right - ends.left), ahead = SIMD3(along.z, 0, -along.x)
        let profile: [(y: Float, out: Float)] = [(0.04, 0.1), (0.24, -0.02), (0.55, -0.09), (0.85, -0.04), (1.05, 0.1)]
        for (n, (a, b)) in zip(profile, profile.dropFirst()).enumerated() {
            func at(_ end: SIMD3<Float>, _ p: (y: Float, out: Float), _ back: Float) -> SIMD3<Float> { end + ahead * (p.out - back) + SIMD3(0, p.y, 0) }
            let colour = ObjectPalette.uv(n == 0 ? I.post : I.flowerYellow), centre = (ends.left + ends.right) / 2 + SIMD3(0, 0.5, 0)
            mesh.addFlatQuad(at(ends.left, a, 0), at(ends.right, a, 0), at(ends.right, b, 0), at(ends.left, b, 0), uv: colour, awayFrom: centre - ahead * 5)
            mesh.addFlatQuad(at(ends.left, a, 0.06), at(ends.right, a, 0.06), at(ends.right, b, 0.06), at(ends.left, b, 0.06), uv: ObjectPalette.uv(I.post), awayFrom: centre + ahead * 5)
        }
        for x: Float in [-0.55, 0.55] { mesh.addBeam(from: SIMD3(x, 0.6, -2.95), to: SIMD3(x, 0.5, -3.58 + x * 0.2), width: 0.13, height: 0.16, paletteIndex: I.post) }
        for end in [ends.left, ends.right] { mesh.addBeam(from: end + SIMD3(0, 1.0, 0), to: end + SIMD3(0, 1.75, 0), width: 0.035, height: 0.035, paletteIndex: I.postRed) }
        for place in beacons {
            box(&mesh, place - SIMD3(0.09, 0.16, 0.09), place + SIMD3(0.09, -0.1, 0.09), I.tyre)
            mesh.addEllipsoid(center: place, radii: SIMD3(0.1, 0.12, 0.1), sides: 8, rings: 5, paletteIndex: I.flowerYellow)
        }
        return mesh
    }

    /// Logs that lie along z in rows between the posts of the bed at `y`: bark round them, light ends.
    private static func addLogs(_ mesh: inout MeshData, from front: Float, to back: Float, y: Float, seed: Int) {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(seed, 5, 8_111))
        let r: Float = 0.255, sides = 8, barks = [I.trunk, I.shutterBrown, I.bare]
        for row in 0..<4 {
            let count = row % 2 == 0 ? 4 : row == 1 ? 3 : 2
            for n in 0..<count {
                let c = SIMD2((Float(n) - Float(count - 1) / 2) * r * 2.02, y + r + Float(row) * r * 1.74), own = r * Float(random.range(0.9, 1)), turn = Float(random.unit())
                let a = front + Float(random.range(0, 0.22)), b = back - Float(random.range(0, 0.22)), bark = ObjectPalette.uv(barks[Int(random.unit() * 3) % 3]), wood = ObjectPalette.uv(random.unit() < 0.5 ? I.wallBeige : I.curtain)
                func rim(_ k: Int, _ z: Float) -> SIMD3<Float> { let w = (Float(k) + turn) / Float(sides) * 2 * .pi; return SIMD3(c.x + cos(w) * own, c.y + sin(w) * own, z) }
                for k in 0..<sides {
                    mesh.addFlatQuad(rim(k, a), rim(k + 1, a), rim(k + 1, b), rim(k, b), uv: bark, awayFrom: SIMD3(c.x, c.y, (a + b) / 2))
                    for z in [a, b] { mesh.addFlatTriangle(SIMD3(c.x, c.y, z), rim(k, z), rim(k + 1, z), uv: wood, awayFrom: SIMD3(c.x, c.y, (a + b) / 2)) }
                }
            }
        }
    }
    /// Cross beams with a post at each end that hold the logs.
    private static func addStakes(_ mesh: inout MeshData, at places: [Float], y: Float) {
        for z in places {
            mesh.addBeam(from: SIMD3(-1.15, y - 0.06, z), to: SIMD3(1.15, y - 0.06, z), width: 0.12, height: 0.12, paletteIndex: I.metal)
            for x: Float in [-1.12, 1.12] { mesh.addBeam(from: SIMD3(x, y - 0.1, z), to: SIMD3(x, y + 1.95, z), width: 0.07, height: 0.09, paletteIndex: I.metal) }
        }
    }

    public static func lorry(look: Int) -> MeshData {
        var mesh = MeshData()
        let paint = [I.shutterGreen, I.wallWhite, I.shutterRed][look % looks]
        addCab(&mesh, front: -3.4, back: -1.4, paint: paint)
        addLamps(&mesh, lamps(.timber))
        arch(&mesh, x: 1.158, z: -2.1, radius: 0.6, y: 0.52)
        box(&mesh, SIMD3(-0.42, 0.72, -1.5), SIMD3(0.42, 0.98, 3.75), I.post)
        box(&mesh, SIMD3(-1.05, 0.5, -1.2), SIMD3(-0.5, 0.95, 0.4), I.metal)
        // A grid that keeps the logs off the cab.
        for x: Float in [-1.05, -0.35, 0.35, 1.05] { mesh.addBeam(from: SIMD3(x, 1.0, -1.22), to: SIMD3(x, 2.95, -1.22), width: 0.06, height: 0.06, paletteIndex: I.post) }
        for y: Float in [1.6, 2.3, 2.95] { mesh.addBeam(from: SIMD3(-1.08, y, -1.22), to: SIMD3(1.08, y, -1.22), width: 0.06, height: 0.06, paletteIndex: I.post) }
        addStakes(&mesh, at: [-0.5, 0.95, 3.3], y: 1.16)
        addLogs(&mesh, from: -1.1, to: 3.95, y: 1.16, seed: look)
        for x: Float in [-0.85, 0.85] { box(&mesh, SIMD3(x - 0.13, 0.7, 3.75), SIMD3(x + 0.13, 0.84, 3.8), I.postRed) }
        return mesh
    }

    public static func logTrailer(look: Int) -> MeshData {
        var mesh = MeshData()
        mesh.addBeam(from: SIMD3(0, 0.72, -3.95), to: SIMD3(0, 0.82, -2.3), width: 0.14, height: 0.14, paletteIndex: I.post)
        box(&mesh, SIMD3(-0.42, 0.72, -2.5), SIMD3(0.42, 0.98, 2.6), I.post)
        addStakes(&mesh, at: [-2.0, -0.4, 0.5, 2.0], y: 1.16)
        addLogs(&mesh, from: -2.6, to: 2.75, y: 1.16, seed: look + 10)
        for x: Float in [-0.85, 0.85] { box(&mesh, SIMD3(x - 0.13, 0.7, 2.6), SIMD3(x + 0.13, 0.84, 2.65), I.postRed) }
        return mesh
    }

    /// A coach: painted below, a band of dark glass with pillars, a light roof.
    public static func coach(look: Int) -> MeshData {
        var mesh = MeshData()
        let paint = [I.wallWhite, I.metal, I.wallBeige][look % looks], stripe = [I.flowerBlue, I.shutterRed, I.shutterGreen][look % looks], wide: Float = 1.2, front: Float = -5.3, back: Float = 5.35
        let floor: Float = 0.32, belt: Float = 1.5, eave: Float = 2.75, top: Float = 3.12, inside = SIMD3<Float>(0, 1.6, 0)
        func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ colour: Int) { mesh.addFlatQuad(a, b, c, d, uv: ObjectPalette.uv(colour), awayFrom: inside) }
        // Sides: sill, stripe, glass, edge of the roof; the front leans back a little.
        func nose(_ y: Float) -> Float { front + max(y - 0.9, 0) * 0.16 }
        let levels: [(y: Float, x: Float)] = [(floor, 0.98), (1.18, 1), (1.32, 1), (belt, 1), (eave, 0.97), (top, 0.8)], colours = [paint, stripe, paint, I.window, paint]
        for (k, (a, b)) in zip(levels, levels.dropFirst()).enumerated() {
            for x in [-wide, wide] { quad(SIMD3(x * a.x, a.y, nose(a.y)), SIMD3(x * a.x, a.y, back), SIMD3(x * b.x, b.y, back), SIMD3(x * b.x, b.y, nose(b.y)), colours[k]) }
            quad(SIMD3(-wide * a.x, a.y, nose(a.y)), SIMD3(wide * a.x, a.y, nose(a.y)), SIMD3(wide * b.x, b.y, nose(b.y)), SIMD3(-wide * b.x, b.y, nose(b.y)), k == 1 || k == 2 || k == 3 ? (k == 1 ? stripe : I.window) : paint)
            quad(SIMD3(-wide * a.x, a.y, back), SIMD3(wide * a.x, a.y, back), SIMD3(wide * b.x, b.y, back), SIMD3(-wide * b.x, b.y, back), k == 1 ? stripe : paint)
        }
        quad(SIMD3(-wide * 0.8, top, nose(top)), SIMD3(wide * 0.8, top, nose(top)), SIMD3(wide * 0.8, top, back), SIMD3(-wide * 0.8, top, back), paint)
        for x in [-wide, wide] {
            for z: Float in [nose(belt) + 0.1, -3.55, -1.85, -0.15, 1.55, 3.25, back - 0.12] {
                mesh.addBeam(from: SIMD3(x * 0.997, belt, z), to: SIMD3(x * 0.967, eave, z + (z < -4.9 ? 0.2 : 0)), width: 0.13, height: 0.05, paletteIndex: z < -4.9 || z > 5 ? paint : I.tyre)
            }
            // The door, and flaps of the luggage room.
            if x > 0 { quad(SIMD3(x + 0.006, 0.42, -4.75), SIMD3(x + 0.006, 0.42, -3.9), SIMD3(x + 0.006, belt, -3.9), SIMD3(x + 0.006, belt, -4.75), I.window) }
            for z: Float in [-1.9, -0.5, 0.9] { quad(SIMD3(x * 1.004, 0.45, z), SIMD3(x * 1.004, 0.45, z + 0.03), SIMD3(x * 1.004, 1.15, z + 0.03), SIMD3(x * 1.004, 1.15, z), I.tyre) }
        }
        quad(SIMD3(-0.95, 1.75, back + 0.01), SIMD3(0.95, 1.75, back + 0.01), SIMD3(0.9, 2.6, back + 0.01), SIMD3(-0.9, 2.6, back + 0.01), I.window)
        for z: Float in [-2.8, 2.8] { arch(&mesh, x: 1.206, z: z, radius: 0.58, y: 0.5) }
        box(&mesh, SIMD3(-1.18, 0.3, front - 0.05), SIMD3(1.18, 0.52, front + 0.15), I.post)
        plate(&mesh, SIMD2(-0.26, 0.35), SIMD2(0.26, 0.46), z: front - 0.062, I.postWhite)
        addLamps(&mesh, lamps(.coach))
        for x: Float in [-1.0, 1.0] {
            box(&mesh, SIMD3(x - 0.1, 0.8, back), SIMD3(x + 0.1, 1.12, back + 0.04), I.postRed)
            mesh.addBeam(from: SIMD3(x * 1.12, 2.7, front + 0.32), to: SIMD3(x * 1.28, 2.5, front - 0.12), width: 0.05, height: 0.05, paletteIndex: I.tyre)
            box(&mesh, SIMD3(x * 1.28 - 0.08, 2.05, front - 0.17), SIMD3(x * 1.28 + 0.08, 2.52, front - 0.07), I.tyre)
        }
        box(&mesh, SIMD3(-0.75, top, -1.2), SIMD3(0.75, top + 0.16, 0.9), paint)
        return mesh
    }
}
