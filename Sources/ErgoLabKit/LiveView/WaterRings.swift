// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Rings on the lakes near the rider: small ones of the rain, and now and then the wide ones of a fish that comes up in calm water. They stay at made-up
/// places of the lake; one mesh holds them, and its material moves them (`WaterRingGraph`).
public enum WaterRings {
    public enum Kind: Sendable, Equatable, CaseIterable { case rain, fish }
    /// Above the water: over the glitter (0.05 m), under the wake of the boats.
    static let lift = 0.07
    /// Metres between two places, how far away they are shown, the radius of a ring at its end, how far one goes from its place, all in metres.
    static func spacing(_ kind: Kind) -> Double { kind == .rain ? 1.3 : 13 }
    public static func reach(_ kind: Kind) -> Double { kind == .rain ? 45 : 150 }
    static func radius(_ kind: Kind) -> Float { kind == .rain ? 0.34 : 2.2 }
    static func roam(_ kind: Kind) -> Float { kind == .rain ? 0.6 : 3 }
    /// After how many metres of the ride the mesh is made again.
    public static func renew(_ kind: Kind) -> Double { kind == .rain ? 8 : 25 }
    /// Seconds from one ring of a place to its next, and how long a ring is seen.
    static func period(_ kind: Kind) -> Float { kind == .rain ? 1.1 : 23 }
    static func life(_ kind: Kind) -> Float { kind == .rain ? 1 : 4.5 }
    /// Numbers of the places, so that they do not all begin together.
    static let numbers = 128

    /// What is to be seen: not on a frozen lake, and no fish in rain or a storm.
    public static func kind(season: LiveSeason, precipitation: PrecipitationKind) -> Kind? {
        guard season != .winter else { return nil }
        switch precipitation {
        case .rain: return .rain
        case .none: return .fish
        case .snow: return nil
        }
    }

    public struct Spot: Sendable, Equatable {
        public var place: SIMD3<Float>
        public var own: Int
    }

    /// The part of an outline (with its holes) that decides about points between two heights on the map.
    struct Outline {
        var edges: [(a: SIMD2<Double>, b: SIMD2<Double>)] = []
        init(_ lake: LakeBoats.Lake, low: Double, high: Double) {
            for ring in [lake.ring] + lake.holes where ring.count >= 3 {
                var a = ring[ring.count - 1]
                for b in ring {
                    if max(a.y, b.y) > low, min(a.y, b.y) <= high { edges.append((a, b)) }
                    a = b
                }
            }
        }
        func contains(_ p: SIMD2<Double>) -> Bool {
            var inside = false
            for (a, b) in edges where (b.y > p.y) != (a.y > p.y) && p.x < (a.x - b.x) * (p.y - b.y) / (a.y - b.y) + b.x { inside.toggle() }
            return inside
        }
    }

    /// The places around the rider (east, north), always the same for a lake.
    public static func spots(_ kind: Kind, lakes: [LakeBoats.Lake], around rider: SIMD2<Double>) -> [Spot] {
        let spacing = spacing(kind), reach = reach(kind), margin = Double(radius(kind) + roam(kind))
        // (The same lake comes with more than one window of the map.)
        var seen = Set<LakeKey>()
        let outlines = lakes.filter { lake in lake.key.map { seen.insert($0).inserted } ?? true }.map { (outline: Outline($0, low: rider.y - reach - margin, high: rider.y + reach + margin), level: $0.level) }.filter { !$0.outline.edges.isEmpty }
        guard !outlines.isEmpty else { return [] }
        let low = ((rider - reach) / spacing).rounded(.down), high = ((rider + reach) / spacing).rounded(.up)
        var spots: [Spot] = []
        for row in Int(low.y)...Int(high.y) {
            for column in Int(low.x)...Int(high.x) {
                var random = DeterministicRandom(seed: DeterministicRandom.seed(column, row, kind == .rain ? 4401 : 4402))
                if kind == .fish, random.unit() > 0.4 { continue }
                let p = (SIMD2(Double(column), Double(row)) + SIMD2(random.unit(), random.unit())) * spacing
                guard simd_distance(p, rider) < reach else { continue }
                // (The whole ring lies on the water. In rain only the middle: a ring that reaches the shore runs under the ground.)
                let probes = kind == .rain ? [p] : [p, p + SIMD2(margin, 0), p - SIMD2(margin, 0), p + SIMD2(0, margin), p - SIMD2(0, margin)]
                guard let lake = outlines.first(where: { one in probes.allSatisfy(one.outline.contains) }) else { continue }
                spots.append(Spot(place: SIMD3(Float(p.x), Float(lake.level + lift), Float(-p.y)), own: Int(random.unit() * Double(numbers))))
            }
        }
        return spots
    }

    /// One square for each place. All corners lie at the place itself; uv says which corner it is, and in steps of 2 the number.
    public static func mesh(_ spots: [Spot]) -> MeshData {
        var mesh = MeshData()
        for spot in spots {
            let base = UInt32(mesh.positions.count)
            for (x, y) in [(Float(0), Float(0)), (0, 1), (1, 1), (1, 0)] {
                mesh.positions.append(spot.place)
                mesh.normals.append(SIMD3(0, 1, 0))
                mesh.uvs.append(SIMD2(x, y + 2 * Float(spot.own)))
            }
            mesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        return mesh
    }
}

/// The material of `WaterRings`: a graph of shader nodes as USD text. Each place has a ring again and again, every time a little beside the last one.
public enum WaterRingGraph {
    public static let materialPath = "/Root/Ring"
    /// The value that the app sets: how bright the rings are.
    public enum Input: String, CaseIterable, Sendable { case light }

    public static func usda(_ kind: WaterRings.Kind) -> String {
        typealias W = WaterRings
        var b = ReflectionGraph.Builder(root: materialPath)
        let light = "\(materialPath).inputs:\(Input.light.rawValue)", radius = W.radius(kind), roam = W.roam(kind), reach = Float(W.reach(kind))
        func not(_ value: String) -> String { b.plus(b.times(value, -1), 1) }
        func floor(_ value: String) -> String { b.number("ND_floor_float", ["float in -> \(value)"]) }
        func sine(_ value: String) -> String { b.number("ND_sin_float", ["float in -> \(value)"]) }
        func root(_ x: String, _ y: String) -> String { b.number("ND_sqrt_float", ["float in -> " + b.plus(b.times(x, x), b.times(y, y))]) }
        func step(_ value: String, _ low: Float, _ high: Float) -> String { b.number("ND_smoothstep_float", ["float in -> \(value)", "float low = \(low)", "float high = \(high)"]) }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let own = floor(b.times(b.plus(uv + "outy", 0.5), 0.5)), x = uv + "outx", y = b.minus(uv + "outy", b.times(own, 2)), time = b.number("ND_time_float", [])
        // Which ring of the place it is, and how old it is (0 ... 1 while it is seen).
        let turns = b.plus(b.times(time, 1 / W.period(kind)), b.times(own, 0.618)), turn = floor(turns), age = b.times(b.minus(turns, turn), W.period(kind) / W.life(kind))
        let east = b.times(sine(b.plus(b.times(turn, 2.4), b.times(own, 1.3))), roam), south = b.times(sine(b.plus(b.times(turn, 1.7), b.times(own, 3.1))), roam)
        let offset = b.vector("ND_combine3_vector3", ["float in1 -> " + b.plus(east, b.times(b.plus(x, -0.5), 2 * radius)), "float in2 = 0", "float in3 -> " + b.plus(south, b.times(b.plus(y, -0.5), 2 * radius))])
        // It widens and fades; a fish leaves three of them, one in the other.
        let far = root(b.times(b.plus(x, -0.5), 2), b.times(b.plus(y, -0.5), 2)), front = b.times(age, 0.9), line: Float = kind == .rain ? 0.17 : 0.06
        func ring(_ behind: Float) -> String {
            let d = b.plus(b.minus(far, front), behind), size = b.number("ND_max_float", ["float in1 -> \(d)", "float in2 -> " + b.times(d, -1)])
            return b.times(not(step(size, 0, line)), step(b.plus(front, -behind), 0, 0.08))
        }
        let rings = kind == .rain ? ring(0) : b.plus(ring(0), b.plus(b.times(ring(0.2), 0.7), b.times(ring(0.4), 0.45)))
        let place = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""])), eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let away = root(b.minus(eye.x, place.x), b.minus(eye.z, place.z))
        let shown = b.times(not(step(age, 0.35, 1)), not(step(away, reach * 0.55, reach * 0.92)))
        let opacity = b.clamp(b.times(b.times(rings, shown), kind == .rain ? 0.5 : 0.42), 0, 1)
        let colour = b.colour("ND_combine3_color3", ["float in1 -> " + b.times(light, 0.86), "float in2 -> " + b.times(light, 0.93), "float in3 -> \(light)"])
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
            def Material "Ring"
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
