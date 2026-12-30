// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Smoke from the chimneys of houses when it is cold: soft puffs that rise, drift with the wind, grow and fade. They are one mesh for a piece of the
/// course; the material (`SmokeGraph`) moves them and turns them to the eye.
public enum ChimneySmoke {
    static let puffs = 9
    /// Seconds from the chimney to nothing, how high a puff rises and how far the wind carries it (m), and its size at the start and the end.
    static let life: Float = 11, rise: Float = 11, drift: Float = 9, small: Float = 0.3, large: Float = 2.6
    /// At most this many chimneys of a piece smoke, the ones nearest to the way.
    static let limit = 60
    /// What the moved puffs need around the mesh so that they are not culled too early (m).
    public static let margin: Float = 22

    /// How much smoke there is: in winter, and on cold mornings, evenings and wet days of spring and autumn.
    public static func strength(season: LiveSeason, sunElevation: Double, precipitation: PrecipitationKind) -> Float {
        switch season {
        case .winter: return 1
        case .summer: return 0
        default: return precipitation != .none ? 0.8 : sunElevation < 14 ? 0.7 : 0
        }
    }

    /// Two of three chimneys. All corners of a puff lie at the top of the chimney; `uv` = corner (0 or 1) + 2 x a number of its own (0 ... `puffs` - 1;
    /// 0 ... 15 for the chimney).
    public static func mesh(chimneys: [SIMD3<Float>], near route: LocalRoute? = nil) -> MeshData {
        var mesh = MeshData()
        var chosen = chimneys.filter { Int(abs($0.x * 7 + $0.z * 13)) % 3 != 0 }
        if chosen.count > limit, let route {
            let far = Dictionary(chosen.map { ($0, route.nearest(east: Double($0.x), north: Double(-$0.z), limit: 600)?.distance ?? 600) }, uniquingKeysWith: { a, _ in a })
            chosen = Array(chosen.sorted { far[$0]! < far[$1]! }.prefix(limit))
        }
        for top in chosen {
            let own = Float(Int(abs(top.x * 3 + top.z * 5)) % 16)
            for puff in 0..<puffs {
                let base = UInt32(mesh.positions.count)
                for (x, y) in [(Float(0), Float(0)), (1, 0), (1, 1), (0, 1)] {
                    mesh.positions.append(top)
                    mesh.normals.append(SIMD3(0, 1, 0))
                    mesh.uvs.append(SIMD2(x + 2 * Float(puff), y + 2 * own))
                }
                mesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
            }
        }
        return mesh
    }
}

/// The material of the smoke. A graph of shader nodes as USD text, like `GrassGraph`.
public enum SmokeGraph {
    public static let materialPath = "/Root/Smoke"
    /// The values that the app sets: the colour of the smoke in the light of the hour, how thick it is, and the distance (m) over which fog hides it.
    public enum Input: String, CaseIterable, Sendable { case colour, strength, fogLength }

    public static func usda() -> String {
        typealias C = ChimneySmoke
        var b = ReflectionGraph.Builder(root: materialPath)
        func path(_ i: Input) -> String { "\(materialPath).inputs:\(i.rawValue)" }
        func not(_ value: String) -> String { b.plus(b.times(value, -1), 1) }
        func floor(_ value: String) -> String { b.number("ND_floor_float", ["float in -> \(value)"]) }
        func step(_ value: String, _ low: Float, _ high: Float) -> String { b.number("ND_smoothstep_float", ["float in -> \(value)", "float low = \(low)", "float high = \(high)"]) }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        // (A corner is 0 or 1, and between puffs the numbers go up by 2: the half before the next number belongs to nobody, so rounding is safe.)
        let puff = floor(b.times(b.plus(uv + "outx", 0.5), 0.5)), own = floor(b.times(b.plus(uv + "outy", 0.5), 0.5))
        let x = b.minus(uv + "outx", b.times(puff, 2)), y = b.minus(uv + "outy", b.times(own, 2))
        let clock = b.plus(b.plus(b.times(b.number("ND_time_float", []), 1 / C.life), b.times(puff, 1 / Float(C.puffs))), b.times(own, 0.0617))
        let turn = floor(clock), age = b.minus(clock, turn)

        // Where a puff is, and its corner in the plane that faces the eye.
        let place = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""])), eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let dx = b.minus(eye.x, place.x), dz = b.minus(eye.z, place.z)
        let flat = b.number("ND_max_float", ["float in1 -> " + b.number("ND_sqrt_float", ["float in -> " + b.plus(b.times(dx, dx), b.times(dz, dz))]), "float in2 = 0.1"])
        func over(_ a: String, _ c: String) -> String { b.number("ND_divide_float", ["float in1 -> \(a)", "float in2 -> \(c)"]) }
        let size = b.plus(b.times(b.number("ND_sqrt_float", ["float in -> \(age)"]), C.large - C.small), C.small)
        let across = b.times(b.times(b.plus(x, -0.5), 2), size), upward = b.times(b.times(b.plus(y, -0.5), 2), size)
        // It rises fast at first; the wind takes it more and more, not every puff the same way.
        let rise = b.times(b.times(age, b.plus(b.times(age, -0.45), 1.45)), C.rise)
        let sway = b.times(b.number("ND_sin_float", ["float in -> " + b.plus(b.times(turn, 2.1), b.times(own, 1.3))]), 0.35)
        let blown = b.times(b.number("ND_power_float", ["float in1 -> \(age)", "float in2 = 1.5"]), C.drift)
        let east = b.plus(b.times(blown, 0.85), b.times(over(dz, flat), across)), south = b.plus(b.times(blown, sway), b.times(over(dx, flat), b.times(across, -1)))
        let offset = b.vector("ND_combine3_vector3", ["float in1 -> \(east)", "float in2 -> " + b.plus(rise, upward), "float in3 -> \(south)"])
        let vertex = b.add("ND_realitykit_geometrymodifier_2_0_vertexshader", [("token", "out")], ["float3 modelPositionOffset -> \(offset)"]) + "out"

        // Round, with a ragged edge that changes as it rises.
        let px = b.times(b.plus(x, -0.5), 2), py = b.times(b.plus(y, -0.5), 2)
        let far = b.number("ND_sqrt_float", ["float in -> " + b.plus(b.times(px, px), b.times(py, py))])
        let noise = b.number("ND_noise3d_float", ["float3 position -> " + b.vector("ND_combine3_vector3", [
            "float in1 -> " + b.plus(b.times(px, 1.7), b.times(puff, 3.7)), "float in2 -> " + b.plus(b.times(py, 1.7), b.times(own, 5.3)), "float in3 -> " + b.times(clock, 2)])])
        let body = not(step(b.plus(far, b.times(noise, 0.45)), 0.15, 0.95)), rim = not(step(far, 0.7, 1))
        let fade = b.times(step(age, 0, 0.06), b.times(not(age), not(age)))
        let away = b.number("ND_magnitude_vector3", ["float3 in -> " + b.vector("ND_combine3_vector3", ["float in1 -> \(dx)", "float in2 -> " + b.minus(eye.y, place.y), "float in3 -> \(dz)"])])
        let clear = b.number("ND_exp_float", ["float in -> " + b.times(over(away, path(.fogLength)), -1)])
        let opacity = b.clamp(b.times(b.times(b.times(body, rim), b.times(fade, clear)), b.times(path(.strength), 1.0)), 0, 0.85)
        let surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")],
                            ["color3f color -> \(path(.colour))", "float opacity -> \(opacity)", "bool applyPostProcessToneMap = 1"]) + "out"
        return """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "Smoke"
            {
                color3f inputs:colour = (0.8, 0.8, 0.8)
                float inputs:strength = 1
                float inputs:fogLength = 4000
                token outputs:mtlx:surface.connect = <\(surface)>
                token outputs:realitykit:vertex.connect = <\(vertex)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
