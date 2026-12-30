// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Bats that hunt low beside the way at dusk and dawn. Made-up places, always the same for a course.
public enum Bats {
    /// The way is cut into pieces of this length (m); some of them have two to four bats. How far ahead of and behind the rider they are made.
    public static let spacing = 170.0, ahead = 170.0, behind = 40.0
    /// The widest way of a bat from the middle of its flight (m).
    static let widest: Float = 8.5

    public struct Bat: Sendable, Equatable {
        public var centre: SIMD3<Float>
        var reach: SIMD3<Float>, start: Float, speed: Float
    }

    /// While the light fades and before it comes back; not in the cold, in rain and in fog.
    public static func fly(season: LiveSeason, sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Bool {
        season != .winter && precipitation == .none && !sky.hasObjectHaze && sunElevation < 0 && sunElevation > -11
    }

    public static func pieces(at distance: Double, total: Double) -> [Int] {
        let first = max(Int(((distance - behind) / spacing).rounded(.down)), 0), last = Int((min(distance + ahead, total) / spacing).rounded(.down))
        return first <= last ? Array(first...last) : []
    }

    /// The bats of a piece; `nil` when the ground is not known yet. `isFree`: no wood and no house within some metres.
    public static func bats(piece: Int, route: LocalRoute, isFree: (_ east: Double, _ north: Double, _ within: Double) -> Bool, heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Bat]? {
        var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 5, 5107))
        guard random.unit() < 0.6 else { return [] }
        let s = min((Double(piece) + random.unit()) * spacing, route.totalMeters), p = route.point(at: s), t = route.tangent(at: s)
        let middle = p + SIMD2(t.y, -t.x) * (random.range(9, 20) * (random.unit() < 0.5 ? -1 : 1))
        guard let ground = heightAt(middle.x, middle.y), let road = heightAt(p.x, p.y) else { return nil }
        guard isFree(middle.x, middle.y, Double(widest) + 1.5), ground < 1700, abs(ground - road) < 5 else { return [] }
        return (0..<2 + Int(random.unit() * 3)).map { _ in
            Bat(centre: SIMD3(Float(middle.x), Float(max(ground, road) + random.range(6, 9)), Float(-middle.y)),
                reach: SIMD3(Float(random.range(4.5, 8)), Float(random.range(0.8, 1.8)), Float(random.range(4.5, 8))), start: Float(random.unit()) * 40, speed: Float(random.range(0.85, 1.15)))
        }
    }

    /// Crooked loops with sudden turns; the wings beat fast and never glide long.
    public static func pose(_ bat: Bat, time: Double) -> (position: SIMD3<Float>, orientation: simd_quatf, wings: Float) {
        func place(_ t: Float) -> SIMD3<Float> {
            bat.centre + bat.reach * SIMD3(0.75 * sin(t * 1.05) + 0.25 * sin(t * 2.9 + 1), 0.7 * sin(t * 1.7 + 2) + 0.3 * sin(t * 4.3), 0.75 * sin(t * 1.31 + 0.7) + 0.25 * sin(t * 2.3 + 3))
        }
        let t = Float(time.truncatingRemainder(dividingBy: 36_000)) * bat.speed + bat.start, here = place(t), way = place(t + 0.03) - here
        let level = max((way.x * way.x + way.z * way.z).squareRoot(), 0.0001), climb = min(max(atan2(way.y, level), -0.5), 0.5)
        return (here, simd_quatf(angle: atan2(-way.x, -way.z), axis: [0, 1, 0]) * simd_quatf(angle: climb, axis: [1, 0, 0]), sin(t * 46) + 0.15)
    }
    public static func clear(away: Float) -> Float { smoothstep(130, 95, away) }

    /// A bat of 0.6 m from tip to tip (twice as large as a real one, or it could not be seen) that flies along -z, its wings held up.
    public static func mesh() -> MeshData {
        var mesh = MeshData()
        let dark = ObjectPalette.uv(ObjectPalette.Index.tyre), below = SIMD3<Float>(0, -5, 0)
        for x in [Float(-1), 1] {
            let neck = SIMD3<Float>(0.025 * x, 0, -0.05), tail = SIMD3<Float>(0.02 * x, 0, 0.09), wrist = SIMD3<Float>(0.15 * x, 0.07, -0.09), finger = SIMD3<Float>(0.14 * x, 0.06, 0.08), tip = SIMD3<Float>(0.31 * x, 0.1, 0.02)
            mesh.addFlatQuad(neck, wrist, finger, tail, uv: dark, awayFrom: below)
            mesh.addFlatTriangle(wrist, tip, finger, uv: dark, awayFrom: below)
            // Ears.
            mesh.addFlatTriangle(SIMD3(0.008 * x, 0.01, -0.09), SIMD3(0.035 * x, 0.01, -0.085), SIMD3(0.028 * x, 0.055, -0.085), uv: dark, awayFrom: SIMD3(0, 0, 5))
        }
        mesh.addEllipsoid(center: SIMD3(0, 0, -0.01), radii: SIMD3(0.032, 0.1, 0.032), axisX: SIMD3(1, 0, 0), axisY: SIMD3(0, 0, -1), axisZ: SIMD3(0, 1, 0), sides: 8, rings: 5, paletteIndex: ObjectPalette.Index.tyre)
        return mesh
    }
}

/// Things so small that a soft dot is enough: seeds of dandelions that drift over the meadows on fair days, and moths around the street lamps in summer
/// nights. They have fixed places; the material moves them (`FloaterGraph`).
public enum Floaters {
    public enum Kind: Sendable, Equatable, CaseIterable { case seeds, moths }
    public struct Spot: Sendable, Equatable {
        public var place: SIMD3<Float>
        public var own: Int
    }
    static let numbers = 128
    /// Half the size of a dot (m), and how far away they are still seen.
    static func size(_ kind: Kind) -> Float { kind == .seeds ? 0.09 : 0.045 }
    static func reach(_ kind: Kind) -> Float { kind == .seeds ? 45 : 60 }

    public static func seedsFly(season: LiveSeason, sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Bool {
        (season == .spring || season == .summer) && precipitation == .none && !sky.hasObjectHaze && sunElevation > 6
    }
    public static func mothsFly(season: LiveSeason, sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Bool {
        season == .summer && precipitation == .none && !sky.hasObjectHaze && sunElevation < -3
    }

    static let spacing = 9.0, ahead = 48.0, behind = 9.0
    /// After how many metres of the ride the seeds are looked up again.
    public static let renew = 9.0
    /// `isMeadow`: whether the seeds have somewhere to come from there.
    public static func seeds(route: LocalRoute, at distance: Double, isMeadow: (_ east: Double, _ north: Double) -> Bool, heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Spot] {
        let first = max(Int(((distance - behind) / spacing).rounded(.down)), 0), last = Int((min(distance + ahead, route.totalMeters) / spacing).rounded(.down))
        guard first <= last else { return [] }
        return (first...last).flatMap { piece -> [Spot] in
            var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 1, 6203))
            // (They come in clouds: some pieces have many, some none.)
            let count = random.unit() < 0.7 ? 8 + Int(random.unit() * 18) : 0
            return (0..<count).compactMap { _ in
                let s = min((Double(piece) + random.unit()) * spacing, route.totalMeters), t = route.tangent(at: s), across = random.range(-15, 15), above = random.range(0.7, 3.6), own = Int(random.unit() * Double(numbers))
                let p = route.point(at: s) + SIMD2(t.y, -t.x) * across, side = SIMD2(t.y, -t.x) * (across < 0 ? -7.0 : 7)
                guard isMeadow((p + side).x, (p + side).y), let ground = heightAt(p.x, p.y), ground < 1900 else { return nil }
                return Spot(place: SIMD3(Float(p.x), Float(ground + above), Float(-p.y)), own: own)
            }
        }
    }

    /// Some moths for each lamp, all at its head.
    public static func moths(lamps: [LampLight.Lamp]) -> [Spot] {
        lamps.flatMap { lamp -> [Spot] in
            var random = DeterministicRandom(seed: DeterministicRandom.seed(Int(lamp.head.x * 10), Int(lamp.head.z * 10), 6301))
            return (0..<3 + Int(random.unit() * 5)).map { _ in Spot(place: lamp.head, own: Int(random.unit() * Double(numbers))) }
        }
    }

    /// One square for each. All corners lie at the place itself; uv says which corner it is, and in steps of 2 the number.
    public static func mesh(_ spots: [Spot]) -> MeshData { WaterRings.mesh(spots.map { .init(place: $0.place, own: $0.own) }) }
}

/// The material of `Floaters`: a graph of shader nodes as USD text. It moves the dots, turns them to the eye and draws them.
public enum FloaterGraph {
    public static let materialPath = "/Root/Floater"
    /// The value that the app sets: how bright they are.
    public enum Input: String, CaseIterable, Sendable { case light }

    public static func usda(_ kind: Floaters.Kind) -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        let light = "\(materialPath).inputs:\(Input.light.rawValue)", size = Floaters.size(kind), reach = Floaters.reach(kind)
        func not(_ value: String) -> String { b.plus(b.times(value, -1), 1) }
        func floor(_ value: String) -> String { b.number("ND_floor_float", ["float in -> \(value)"]) }
        func sine(_ value: String) -> String { b.number("ND_sin_float", ["float in -> \(value)"]) }
        func over(_ x: String, _ y: String) -> String { b.number("ND_divide_float", ["float in1 -> \(x)", "float in2 -> \(y)"]) }
        func length(_ x: String, _ y: String) -> String { b.number("ND_sqrt_float", ["float in -> " + b.plus(b.times(x, x), b.times(y, y))]) }
        func step(_ value: String, _ low: Float, _ high: Float) -> String { b.number("ND_smoothstep_float", ["float in -> \(value)", "float low = \(low)", "float high = \(high)"]) }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let own = floor(b.times(b.plus(uv + "outy", 0.5), 0.5)), x = uv + "outx", y = b.minus(uv + "outy", b.times(own, 2)), time = b.number("ND_time_float", [])
        func wave(_ speed: Float, _ shift: Float) -> String { sine(b.plus(b.times(time, speed), b.times(own, shift))) }
        let east: String, up: String, south: String, shown: String
        switch kind {
        case .seeds:
            // It drifts 9 m with the light wind while it sinks a little, sways, and begins again out of sight.
            let turns = b.plus(b.times(time, 1 / 14), b.times(own, 0.618)), age = b.minus(turns, floor(turns)), way = b.times(b.plus(age, -0.5), 9)
            east = b.plus(way, b.times(wave(0.9, 2.1), 0.35))
            south = b.plus(b.times(way, 0.35), b.times(wave(0.7, 1.3), 0.4))
            up = b.plus(b.times(age, -0.5), b.times(wave(1.3, 3.7), 0.22))
            shown = b.times(step(age, 0, 0.12), not(step(age, 0.85, 1)))
        case .moths:
            // Fast, crooked circles around the lamp.
            east = b.plus(b.times(wave(3.1, 2.1), 0.5), b.times(wave(7.7, 1.1), 0.16))
            south = b.plus(b.times(wave(3.7, 1.3), 0.5), b.times(wave(8.9, 0.7), 0.16))
            up = b.plus(b.times(wave(2.3, 3.7), 0.4), b.plus(b.times(wave(9.7, 2.9), 0.1), -0.25))
            shown = b.plus(b.times(wave(31, 1.9), 0.25), 0.75)
        }
        // A square that faces the eye.
        let place = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""])), eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let dx = b.minus(eye.x, place.x), dz = b.minus(eye.z, place.z), flat = b.number("ND_max_float", ["float in1 -> " + length(dx, dz), "float in2 = 0.1"])
        // (Seeds look equally small near and far: a real one could not be seen after some metres, a large one near the eye would be a ball.)
        let half = kind == .seeds ? b.clamp(b.times(flat, 0.0045), 0.02, size) : b.plus(b.times(flat, 0), size)
        let across = b.times(b.times(b.plus(x, -0.5), 2), half), upward = b.times(b.times(b.plus(y, -0.5), 2), half)
        let offset = b.vector("ND_combine3_vector3", ["float in1 -> " + b.plus(east, b.times(over(dz, flat), across)), "float in2 -> " + b.plus(up, upward),
                                                      "float in3 -> " + b.plus(south, b.times(over(dx, flat), b.times(across, -1)))])
        let far = length(b.times(b.plus(x, -0.5), 2), b.times(b.plus(y, -0.5), 2)), dot = not(step(far, kind == .seeds ? 0.1 : 0.25, 1))
        // (None right before the eye, where a dot would be a disc.)
        let distance = b.times(step(flat, kind == .seeds ? 3 : 1.2, kind == .seeds ? 7 : 2.5), not(step(flat, reach * 0.6, reach)))
        let opacity = b.clamp(b.times(b.times(b.times(dot, shown), distance), 0.9), 0, 1)
        let colour = b.colour("ND_combine3_color3", ["float in1 -> \(light)", "float in2 -> " + b.times(light, kind == .seeds ? 0.98 : 0.86), "float in3 -> " + b.times(light, kind == .seeds ? 0.93 : 0.62)])
        let vertex = b.add("ND_realitykit_geometrymodifier_2_0_vertexshader", [("token", "out")], ["float3 modelPositionOffset -> \(offset)"]) + "out"
        let surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")], ["color3f color -> \(colour)", "float opacity -> \(opacity)", "bool applyPostProcessToneMap = 1"]) + "out"
        return """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "Floater"
            {
                float inputs:light = 1
                token outputs:mtlx:surface.connect = <\(surface)>
                token outputs:realitykit:vertex.connect = <\(vertex)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
