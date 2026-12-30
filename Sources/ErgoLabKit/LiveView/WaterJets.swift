// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Water that flies: the jets of the fountains of the map, and sprinklers that turn on dry fields in summer. A jet is a row of drops, all at the
/// nozzle in the mesh; the material (`WaterJetGraph`) lets them fly.
public enum WaterJets {
    public enum Kind: Sendable, Equatable, CaseIterable { case fountain, sprinkler }

    // MARK: Fountains

    /// Four spouts at the bowl and a small jet above it; drops of each.
    static let spouts = 4, dropsOfSpout = 14
    /// The basin and the bowl on its post: radius, height of the rim, of the water and of the bowl (m).
    static let basin: Float = 1.05, rim: Float = 0.55, water: Float = 0.45, bowl: Float = 1.35, bowlRadius: Float = 0.26
    public static func hasWater(season: LiveSeason) -> Bool { season != .winter }

    /// The stone of a fountain. In winter it is dry.
    static func addFountain(at base: SIMD3<Float>, isWinter: Bool, into mesh: inout MeshData) {
        typealias I = ObjectPalette.Index
        let sides = 12, stone = ObjectPalette.uv(I.wallStone), top = ObjectPalette.uv(I.wallConcrete), middle = base + SIMD3(0, rim / 2, 0)
        func ring(_ radius: Float, _ height: Float, _ i: Int) -> SIMD3<Float> {
            let a = 2 * .pi * Float(i % sides) / Float(sides)
            return base + SIMD3(cos(a) * radius, height, sin(a) * radius)
        }
        for i in 0..<sides {
            let j = i + 1, wall: Float = 0.16, outside = ring(basin * 3, rim / 2, i) - middle, level = isWinter ? 0.15 : water
            mesh.addFlatQuad(ring(basin, -0.3, i), ring(basin, -0.3, j), ring(basin, rim, j), ring(basin, rim, i), uv: stone, awayFrom: middle)
            mesh.addFlatQuad(ring(basin, rim, i), ring(basin, rim, j), ring(basin - wall, rim, j), ring(basin - wall, rim, i), uv: top, awayFrom: base)
            mesh.addFlatQuad(ring(basin - wall, rim, i), ring(basin - wall, rim, j), ring(basin - wall, level, j), ring(basin - wall, level, i), uv: stone, awayFrom: middle + outside)
            mesh.addFlatTriangle(ring(basin - wall, level, i), ring(basin - wall, level, j), base + SIMD3(0, level, 0), uv: ObjectPalette.uv(isWinter ? I.rockDark : I.water), awayFrom: base)
            // The bowl: wider at the top.
            mesh.addFlatQuad(ring(0.12, bowl - 0.22, i), ring(0.12, bowl - 0.22, j), ring(bowlRadius, bowl, j), ring(bowlRadius, bowl, i), uv: stone, awayFrom: base + SIMD3(0, bowl, 0))
            mesh.addFlatTriangle(ring(bowlRadius, bowl, i), ring(bowlRadius, bowl, j), base + SIMD3(0, bowl, 0), uv: ObjectPalette.uv(isWinter ? I.rockDark : I.water), awayFrom: base)
        }
        mesh.addPost(base: base + SIMD3(0, 0.1, 0), height: bowl - 0.3, halfWidth: 0.1, paletteIndex: I.wallStone)
    }

    // MARK: Sprinklers

    /// How far the water of a sprinkler goes (m), how high its nozzle is, and what has to be free around it.
    static let reach = 13.0, free = 15.0
    public static let nozzle: Float = 1.25
    static let dropsOfSprinkler = 110
    /// Of the free pieces of a field this share has one (`YardLife.scarecrows` takes some of the others).
    static let share = 0.6

    /// On dry summer days.
    public static func sprinkle(season: LiveSeason, sunElevation: Double, precipitation: PrecipitationKind) -> Bool {
        season == .summer && precipitation == .none && sunElevation > 3
    }

    /// The feet of the sprinklers between two distances. They stand where a field has no bales (`FieldLife`). `isFree`: farmland without rows of fruit or wine and without a house near.
    public static func sprinklers(route: LocalRoute, from start: Double, to end: Double, seed: UInt64, isFree: (_ place: SIMD2<Double>) -> Bool, heightAt: (_ east: Double, _ north: Double) -> Double?) -> [SIMD3<Float>] {
        var found: [SIMD3<Float>] = []
        for piece in Int((start / FieldLife.spacing).rounded(.up))..<max(Int((end / FieldLife.spacing).rounded(.up)), Int((start / FieldLife.spacing).rounded(.up))) {
            for side in 0...1 {
                var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, side, 7_411))
                guard random.unit() < share, FieldLife.kind(piece: piece, side: side, land: .farmland, season: .summer, seed: seed) == nil else { continue }
                // (The first of some places that is free.)
                for _ in 0..<6 {
                    let s = Double(piece) * FieldLife.spacing + random.range(5, 110)
                    guard s < route.totalMeters else { continue }
                    let t = route.tangent(at: s), p = route.point(at: s) + SIMD2(t.y, -t.x) * (side == 0 ? -1 : 1) * random.range(23, 55)
                    let around = (0..<12).map { let a = Double($0) * .pi / 6; return p + SIMD2(cos(a), sin(a)) * free }
                    guard isFree(p), around.allSatisfy(isFree), route.distanceToRoute(east: p.x, north: p.y, limit: 40) > free + 5, let ground = heightAt(p.x, p.y),
                          around.allSatisfy({ heightAt($0.x, $0.y).map { abs($0 - ground) < 1.8 } ?? false }) else { continue }
                    found.append(SIMD3(Float(p.x), Float(ground), Float(-p.y)))
                    break
                }
            }
        }
        return found
    }

    /// The stand: three legs, a pipe and the hose over the ground.
    public static func addStand(at foot: SIMD3<Float>, into mesh: inout MeshData) {
        typealias I = ObjectPalette.Index
        let top = foot + SIMD3(0, nozzle - 0.1, 0)
        for k in 0..<3 {
            let a = Float(k) * 2.094 + 0.4
            mesh.addBeam(from: top - SIMD3(0, 0.35, 0), to: foot + SIMD3(cos(a) * 0.6, -0.1, sin(a) * 0.6), width: 0.05, height: 0.05, paletteIndex: I.metal)
        }
        mesh.addPost(base: foot - SIMD3(0, 0.1, 0), height: nozzle, halfWidth: 0.045, paletteIndex: I.post)
        mesh.addBeam(from: top + SIMD3(0, 0.05, 0), to: top + SIMD3(0, 0.13, 0), width: 0.2, height: 0.2, paletteIndex: I.shutterRed)
    }

    // MARK: Drops

    /// The drops of all jets, whose nozzles or bowls are at `places`. All corners of a drop lie there; `uv` = corner (0 or 1) + 2 x its number in the jet; corner + 2 x the number of the spout (sprinkler).
    public static func mesh(_ kind: Kind, at places: [SIMD3<Float>]) -> MeshData {
        var mesh = MeshData()
        func add(_ place: SIMD3<Float>, drop: Int, jet: Int) {
            let base = UInt32(mesh.positions.count)
            for (x, y) in [(Float(0), Float(0)), (1, 0), (1, 1), (0, 1)] {
                mesh.positions.append(place)
                mesh.normals.append(SIMD3(0, 1, 0))
                mesh.uvs.append(SIMD2(x + 2 * Float(drop), y + 2 * Float(jet)))
            }
            mesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        for (n, place) in places.enumerated() {
            switch kind {
            case .fountain: for jet in 0...spouts { for drop in 0..<dropsOfSpout { add(place, drop: drop, jet: jet) } }
            case .sprinkler: for drop in 0..<dropsOfSprinkler { add(place, drop: drop, jet: n % 16) }
            }
        }
        return mesh
    }
    /// What the moved drops need around the mesh so that they are not culled too early (m).
    public static func margin(_ kind: Kind) -> Float { kind == .fountain ? 1.5 : 17 }
}

/// The material of `WaterJets`: a graph of shader nodes as USD text.
public enum WaterJetGraph {
    public static let materialPath = "/Root/Jet"
    /// How bright the water is.
    public enum Input: String, CaseIterable, Sendable { case light }
    /// Seconds that a drop flies.
    static let fall: Float = 0.47, up: Float = 0.62, flight: Float = 1.85

    public static func usda(_ kind: WaterJets.Kind) -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        let light = "\(materialPath).inputs:\(Input.light.rawValue)", isFountain = kind == .fountain
        func not(_ value: String) -> String { b.plus(b.times(value, -1), 1) }
        func floor(_ value: String) -> String { b.number("ND_floor_float", ["float in -> \(value)"]) }
        func sine(_ value: String) -> String { b.number("ND_sin_float", ["float in -> \(value)"]) }
        func over(_ x: String, _ y: String) -> String { b.number("ND_divide_float", ["float in1 -> \(x)", "float in2 -> \(y)"]) }
        func length(_ x: String, _ y: String) -> String { b.number("ND_sqrt_float", ["float in -> " + b.plus(b.times(x, x), b.times(y, y))]) }
        func step(_ value: String, _ low: Float, _ high: Float) -> String { b.number("ND_smoothstep_float", ["float in -> \(value)", "float low = \(low)", "float high = \(high)"]) }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let drop = floor(b.times(b.plus(uv + "outx", 0.5), 0.5)), jet = floor(b.times(b.plus(uv + "outy", 0.5), 0.5))
        let x = b.times(b.plus(b.minus(uv + "outx", b.times(drop, 2)), -0.5), 2), y = b.times(b.plus(b.minus(uv + "outy", b.times(jet, 2)), -0.5), 2), time = b.number("ND_time_float", [])
        let place = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""])), eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let dx = b.minus(eye.x, place.x), dz = b.minus(eye.z, place.z), flat = b.number("ND_max_float", ["float in1 -> " + length(dx, dz), "float in2 = 0.1"])

        let out: String, rise: String, turn: String, wide: String, high: String, strength: String
        if isFountain {
            // Which one is the small jet in the middle (1), and the flight: seconds, metres out, metres up.
            let isUp = step(jet, 3.4, 3.6), life = b.plus(b.times(isUp, up - fall), fall)
            let turns = b.plus(b.plus(over(time, life), b.times(drop, 1 / Float(WaterJets.dropsOfSpout))), b.times(jet, 0.37)), age = b.minus(turns, floor(turns)), t = b.times(age, life)
            out = b.plus(b.times(not(isUp), b.plus(b.times(age, 0.42), WaterJets.bowlRadius - 0.02)), b.times(b.times(isUp, age), b.times(sine(b.times(drop, 2.4)), 0.1)))
            rise = b.plus(b.times(t, b.plus(b.times(isUp, 2.55), 0.35)), b.times(b.times(t, t), -4.9))
            turn = b.plus(b.times(jet, .pi / 2), 0.4)
            wide = b.plus(b.times(age, 0.012), 0.014)
            high = b.plus(b.times(age, 0.09), 0.05)
            strength = b.plus(b.times(age, -0.3), 0.85)
        } else {
            // The head turns while the drops fly: each one keeps the direction in which it left, so the jet bends.
            let turns = b.plus(b.plus(b.times(time, 1 / flight), b.times(drop, 1 / Float(WaterJets.dropsOfSprinkler))), b.times(jet, 0.37)), age = b.minus(turns, floor(turns)), t = b.times(age, flight)
            out = b.times(t, b.plus(b.times(age, -0.7), Float(WaterJets.reach) / flight + 0.7))
            rise = b.plus(b.times(t, 8.4), b.times(b.times(t, t), -4.9))
            turn = b.plus(b.plus(b.times(b.minus(time, t), 0.24), b.times(jet, 2.1)), b.times(b.times(sine(b.times(drop, 2.4)), age), 0.035))
            wide = b.plus(b.times(b.times(age, age), 0.6), 0.09)
            high = wide
            strength = b.times(b.plus(b.times(b.number("ND_sqrt_float", ["float in -> \(age)"]), -0.62), 0.72), b.times(not(step(age, 0.92, 1)), step(age, 0, 0.03)))
        }
        let east = b.times(out, sine(b.plus(turn, .pi / 2))), south = b.times(out, sine(turn)), across = b.times(x, wide), upward = b.times(y, high)
        let offset = b.vector("ND_combine3_vector3", ["float in1 -> " + b.plus(east, b.times(over(dz, flat), across)), "float in2 -> " + b.plus(rise, upward),
                                                      "float in3 -> " + b.plus(south, b.times(over(dx, flat), b.times(across, -1)))])
        let far = length(x, y), dot = not(step(far, isFountain ? 0.35 : 0.0, 1))
        let opacity = b.clamp(b.times(b.times(dot, strength), not(step(flat, isFountain ? 70 : 260, isFountain ? 110 : 420))), 0, 1)
        let colour = b.colour("ND_combine3_color3", ["float in1 -> " + b.times(light, 0.9), "float in2 -> " + b.times(light, 0.95), "float in3 -> \(light)"])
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
            def Material "Jet"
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
