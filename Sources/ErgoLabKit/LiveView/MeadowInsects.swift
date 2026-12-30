// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Small life beside the way in summer: butterflies over the meadows by day, fireflies by night. They hover around fixed places, so the rider passes them;
/// a mesh holds those near the rider, and the vertices move them (`MeadowInsectGraph`). They are drawn larger than real ones, or they could not be seen.
public enum MeadowInsects {
    public enum Kind: Sendable, Equatable { case butterflies, fireflies }
    /// The way is cut into pieces of this length (m); how far ahead of and behind the rider there are some, and after how many metres the mesh is made again.
    static let spacing = 12.0, ahead = 110.0, behind = 16.0
    public static let renew = 24.0
    /// How far they go from their place (m), the length of a wing, and the radius of a glow.
    static let roam: Float = 1.3, wing: Float = 0.19, glow: Float = 0.3

    /// What flies at this hour, if anything: only in summer, dry and without fog.
    public static func kind(season: LiveSeason, sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Kind? {
        guard season == .summer, precipitation == .none, !sky.hasObjectHaze else { return nil }
        if sunElevation > 8, sky.sunVisibility > 0.5 { return .butterflies }
        return sunElevation < -5 ? .fireflies : nil
    }

    public struct Spot: Sendable, Equatable {
        public var place: SIMD3<Float>
        /// A number of its own, 0 ..< 64.
        public var own: Int
    }

    /// The places around the rider. `isFree`: whether the land there is one where they live.
    public static func spots(_ kind: Kind, route: LocalRoute, at distance: Double, halfWidth: (Double) -> Double, isFree: (_ east: Double, _ north: Double) -> Bool,
                             heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Spot] {
        let first = max(Int(((distance - behind) / spacing).rounded(.down)), 0), last = Int((min(distance + ahead, route.totalMeters) / spacing).rounded(.down))
        guard first <= last else { return [] }
        let isDay = kind == .butterflies
        return (first...last).flatMap { piece -> [Spot] in
            (0..<2).flatMap { side -> [Spot] in
                var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, side, isDay ? 3301 : 3302))
                // Butterflies come in ones and twos, fireflies in swarms.
                let count = isDay ? (random.unit() < 0.65 ? 1 + Int(random.unit() * 2.8) : 0) : (random.unit() < 0.6 ? 3 + Int(random.unit() * 6) : 0)
                return (0..<count).compactMap { _ in
                    let s = min((Double(piece) + random.unit()) * spacing, route.totalMeters), t = route.tangent(at: s), away = random.range(1, isDay ? 5.5 : 11), above = random.range(0.55, isDay ? 1.3 : 1.7)
                    let own = Int(random.unit() * 64), p = route.point(at: s) + SIMD2(t.y, -t.x) * ((side == 0 ? -1 : 1) * (halfWidth(s) + away))
                    guard isFree(p.x, p.y), route.distanceToRoute(east: p.x, north: p.y) > halfWidth(s) + 0.8, let ground = heightAt(p.x, p.y), ground < (isDay ? 2300 : 1300) else { return nil }
                    return Spot(place: SIMD3(Float(p.x), Float(ground + above), Float(-p.y)), own: own)
                }
            }
        }
    }

    /// Two wings for each butterfly, one square for each firefly. All corners lie at the place itself; uv says which corner it is (the part under 2)
    /// and, in steps of 2, which wing and which number.
    public static func mesh(_ kind: Kind, _ spots: [Spot]) -> MeshData {
        var mesh = MeshData()
        for spot in spots {
            for part in 0..<(kind == .butterflies ? 2 : 1) {
                let base = UInt32(mesh.positions.count)
                for (x, y) in [(Float(0), Float(0)), (1, 0), (1, 1), (0, 1)] {
                    mesh.positions.append(spot.place)
                    mesh.normals.append(SIMD3(0, 1, 0))
                    mesh.uvs.append(SIMD2(x + 2 * Float(part), y + 2 * Float(spot.own)))
                }
                mesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
            }
        }
        return mesh
    }
}

/// The material of `MeadowInsects`: a graph of shader nodes as USD text, like `SmokeGraph`. It moves the corners and draws the wings or the glow.
public enum MeadowInsectGraph {
    public static let materialPath = "/Root/Insect"
    /// The value that the app sets: how bright they are.
    public enum Input: String, CaseIterable, Sendable { case light }

    public static func usda(_ kind: MeadowInsects.Kind) -> String {
        typealias M = MeadowInsects
        var b = ReflectionGraph.Builder(root: materialPath)
        let light = "\(materialPath).inputs:\(Input.light.rawValue)"
        func not(_ value: String) -> String { b.plus(b.times(value, -1), 1) }
        func floor(_ value: String) -> String { b.number("ND_floor_float", ["float in -> \(value)"]) }
        func sine(_ value: String) -> String { b.number("ND_sin_float", ["float in -> \(value)"]) }
        func over(_ x: String, _ y: String) -> String { b.number("ND_divide_float", ["float in1 -> \(x)", "float in2 -> \(y)"]) }
        func step(_ value: String, _ low: Float, _ high: Float) -> String { b.number("ND_smoothstep_float", ["float in -> \(value)", "float low = \(low)", "float high = \(high)"]) }
        func vector(_ x: String, _ y: String, _ z: String) -> String { b.vector("ND_combine3_vector3", ["float in1 -> \(x)", "float in2 -> \(y)", "float in3 -> \(z)"]) }
        func colour(_ c: SIMD3<Float>) -> String { b.colour("ND_combine3_color3", ["float in1 = \(c.x)", "float in2 = \(c.y)", "float in3 = \(c.z)"]) }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let part = floor(b.times(b.plus(uv + "outx", 0.5), 0.5)), own = floor(b.times(b.plus(uv + "outy", 0.5), 0.5))
        let x = b.minus(uv + "outx", b.times(part, 2)), y = b.minus(uv + "outy", b.times(own, 2)), time = b.number("ND_time_float", [])
        let isDay = kind == .butterflies, slow: Float = isDay ? 0.62 : 0.3
        func clock(_ speed: Float, _ shift: Float) -> String { b.plus(b.times(time, speed), b.times(own, shift)) }

        // A path around the place that closes after a long time only, and which way it leads.
        func turned(_ value: String) -> String { b.plus(value, .pi / 2) }
        let a = clock(slow, 2.4), c = clock(slow * 1.37, 1.7)
        let east = b.times(sine(a), M.roam), south = b.times(sine(c), M.roam)
        let bounce = isDay ? b.plus(b.times(sine(clock(2.3, 3.1)), 0.16), b.times(sine(clock(7.1, 1.3)), 0.05)) : b.times(sine(clock(0.5, 3.1)), 0.35)
        let offset: String, colourOut: String, opacity: String
        if isDay {
            let vx = sine(turned(a)), vz = b.times(sine(turned(c)), 1.37), length = b.plus(b.number("ND_sqrt_float", ["float in -> " + b.plus(b.times(vx, vx), b.times(vz, vz))]), 0.05)
            let fx = over(vx, length), fz = over(vz, length), side = b.plus(b.times(part, 2), -1)
            // The wings go up and down together, and are held open for a moment now and then.
            let glide = step(sine(clock(0.9, 5.3)), 0.55, 0.8), beat = b.plus(b.times(b.times(sine(clock(38, 1.9)), not(glide)), 0.95), 0.35)
            let out = b.times(b.times(x, side), b.times(sine(turned(beat)), M.wing)), upward = b.times(b.times(x, sine(beat)), M.wing), forward = b.times(b.plus(y, -0.5), M.wing * 1.5)
            offset = vector(b.plus(east, b.plus(b.times(fx, forward), b.times(fz, b.times(out, -1)))), b.plus(bounce, upward), b.plus(south, b.plus(b.times(fz, forward), b.times(fx, out))))
            // Two round lobes on each side with a dark rim; four colours.
            func lobe(_ cx: Float, _ cy: Float, _ radius: Float) -> String {
                let px = b.plus(x, -cx), py = b.plus(y, -cy)
                return b.times(b.number("ND_sqrt_float", ["float in -> " + b.plus(b.times(px, px), b.times(py, py))]), 1 / radius)
            }
            let far = b.number("ND_min_float", ["float in1 -> " + lobe(0.5, 0.68, 0.44), "float in2 -> " + lobe(0.38, 0.27, 0.32)])
            opacity = not(step(far, 0.92, 1))
            let four = b.minus(b.times(own, 0.25), floor(b.times(own, 0.25)))
            func choose(_ limit: Float, _ yes: String, _ no: String) -> String { b.colour("ND_ifgreater_color3", ["float value1 -> \(four)", "float value2 = \(limit)", "color3f in1 -> \(yes)", "color3f in2 -> \(no)"]) }
            let wings = choose(0.6, colour(SIMD3(0.82, 0.8, 0.74)), choose(0.4, colour(SIMD3(0.86, 0.62, 0.06)), choose(0.1, colour(SIMD3(0.8, 0.22, 0.03)), colour(SIMD3(0.12, 0.25, 0.75)))))
            let rim = b.colour("ND_mix_color3", ["color3f fg -> " + colour(SIMD3(0.03, 0.02, 0.02)), "color3f bg -> \(wings)", "float mix -> " + step(far, 0.68, 0.84)])
            colourOut = b.colour("ND_multiply_color3FA", ["color3f in1 -> \(rim)", "float in2 -> \(light)"])
        } else {
            // A square that faces the eye.
            let place = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""])), eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
            let dx = b.minus(eye.x, place.x), dz = b.minus(eye.z, place.z)
            let flat = b.number("ND_max_float", ["float in1 -> " + b.number("ND_sqrt_float", ["float in -> " + b.plus(b.times(dx, dx), b.times(dz, dz))]), "float in2 = 0.1"])
            let across = b.times(b.plus(x, -0.5), 2 * M.glow), upward = b.times(b.plus(y, -0.5), 2 * M.glow)
            offset = vector(b.plus(east, b.times(over(dz, flat), across)), b.plus(bounce, upward), b.plus(south, b.times(over(dx, flat), b.times(across, -1))))
            // It lights up slowly every few seconds and goes out again: a bright point in a soft glow.
            let px = b.times(b.plus(x, -0.5), 2), py = b.times(b.plus(y, -0.5), 2), far = b.number("ND_sqrt_float", ["float in -> " + b.plus(b.times(px, px), b.times(py, py))])
            let shines = step(sine(clock(1.5, 2.7)), -0.25, 0.7), core = not(step(far, 0.08, 0.26)), halo = b.times(b.times(not(step(far, 0.1, 1)), not(step(far, 0, 1))), 0.4)
            opacity = b.clamp(b.times(b.times(b.plus(core, halo), shines), light), 0, 1)
            colourOut = b.colour("ND_mix_color3", ["color3f fg -> " + colour(SIMD3(0.93, 1, 0.5)), "color3f bg -> " + colour(SIMD3(0.5, 0.85, 0.08)), "float mix -> \(core)"])
        }
        let vertex = b.add("ND_realitykit_geometrymodifier_2_0_vertexshader", [("token", "out")], ["float3 modelPositionOffset -> \(offset)"]) + "out"
        let surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")], ["color3f color -> \(colourOut)", "float opacity -> \(opacity)", "bool applyPostProcessToneMap = 1"]) + "out"
        return """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "Insect"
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
