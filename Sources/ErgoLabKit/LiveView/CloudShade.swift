// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The shadows of single clouds that drift over the land: a picture that repeats every `period` metres, laid over the ground, the road, the grass and the
/// plants from above, by their materials (`ReflectionGraph.Builder.cloudShade`). The clouds in the sky are not those that throw them: only their
/// number fits.
public enum CloudShade {
    public static let size = 256
    /// Metres after which the shadows repeat; how fast they drift (m/s, east and south).
    public static let period: Float = 3400, drift = SIMD2<Float>(8, 3)
    /// Metres from the eye at which they begin to fade in the haze and are gone.
    static let fadeStart: Float = 6000, fadeEnd: Float = 45_000

    /// How much darker the middle of a shadow is (a share of the light, linear): only with a sun that is up and clouds with gaps between them.
    public static func amount(sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Float {
        guard sky.cloudCover > 0.05, sky.cloudCover < 0.85, !sky.hasObjectHaze, precipitation == .none else { return 0 }
        return 0.5 * smoothstep(2, 10, Float(sunElevation))
    }

    /// `size` x `size` RGBA pixels that go on over the edges: 255 in the middle of a shadow, 0 in the sun.
    public static func pattern(cover: Double) -> [UInt8] {
        let layers = [(GroundDetail.Lattice(4, 4, seed: 61), Float(0.5)), (GroundDetail.Lattice(9, 9, seed: 62), 0.28), (GroundDetail.Lattice(19, 19, seed: 63), 0.14), (GroundDetail.Lattice(41, 41, seed: 64), 0.08)]
        var values = [Float](repeating: 0, count: size * size)
        for row in 0..<size {
            for column in 0..<size {
                let u = Float(column) / Float(size), v = Float(row) / Float(size)
                values[row * size + column] = layers.reduce(0) { $0 + $1.0(u, v) * $1.1 }
            }
        }
        // The limit is where as much of the land lies in the shade as the sky has clouds.
        let share = min(max(cover, 0), 1) * 0.8, limit = values.sorted()[min(Int(Double(values.count) * (1 - share)), values.count - 1)]
        return values.flatMap { value -> [UInt8] in
            let byte = UInt8(255 * smoothstep(limit - 0.035, limit + 0.05, value))
            return [byte, byte, byte, 255]
        }
    }
}

extension ReflectionGraph.Builder {
    /// What the shadows of the clouds leave of the light at a place of the world. `clouds`, `shade`: the inputs with the picture and its strength;
    /// `away`: the distance to the eye, when the shadows shall fade with it.
    mutating func cloudShade(x: String, z: String, clouds: String, shade: String, away: String? = nil) -> String {
        let time = number("ND_time_float", []), scale = 1 / CloudShade.period
        let u = plus(times(x, scale), times(time, -CloudShade.drift.x * scale)), v = plus(times(z, scale), times(time, -CloudShade.drift.y * scale))
        let place = add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> \(u)", "float in2 -> \(v)"]) + "out"
        let pixel = add("ND_RealityKitTexture2D_color4", [("color4f", "out")], ["asset file -> \(clouds)", "string u_wrap_mode = \"repeat\"", "string v_wrap_mode = \"repeat\"",
                                                                             "string mip_filter = \"linear\"", "float2 texcoord -> \(place)"]) + "out"
        var dark = times(add("ND_separate4_color4", [("float", "outr"), ("float", "outg"), ("float", "outb"), ("float", "outa")], ["color4f in -> \(pixel)"]) + "outr", shade)
        if let away {
            let far = number("ND_smoothstep_float", ["float in -> \(away)", "float low = \(CloudShade.fadeStart)", "float high = \(CloudShade.fadeEnd)"])
            dark = times(dark, plus(times(far, -1), 1))
        }
        return plus(times(dark, -1), 1)
    }
}

/// The material of the far terrain with the shadows of the clouds: its picture and nothing else.
public enum FarGroundGraph {
    public static let materialPath = "/Root/FarGround"
    public enum Input: String, CaseIterable, Sendable { case base, clouds, shade }

    public static func usda() -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        func path(_ i: Input) -> String { "\(materialPath).inputs:\(i.rawValue)" }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        // (The nodes count the rows of a picture from the other end than the materials without a graph.)
        let place = b.add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> \(uv)outx", "float in2 -> " + b.plus(b.times(uv + "outy", -1), 1)]) + "out"
        let picture = b.add("ND_RealityKitTexture2D_color4", [("color4f", "out")], ["asset file -> \(path(.base))", "string u_wrap_mode = \"clamp_to_edge\"", "string v_wrap_mode = \"clamp_to_edge\"",
                                                                                 "string mip_filter = \"linear\"", "int max_anisotropy = 8", "float2 texcoord -> \(place)"]) + "out"
        let position = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""])), eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let away = b.number("ND_magnitude_vector3", ["float3 in -> " + b.vector("ND_combine3_vector3", [
            "float in1 -> " + b.minus(position.x, eye.x), "float in2 -> " + b.minus(position.y, eye.y), "float in3 -> " + b.minus(position.z, eye.z)])])
        let light = b.cloudShade(x: position.x, z: position.z, clouds: path(.clouds), shade: path(.shade), away: away)
        let colour = b.colour("ND_multiply_color3FA", ["color3f in1 -> " + b.colour("ND_convert_color4_color3", ["color4f in -> \(picture)"]), "float in2 -> \(light)"])
        let surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")], ["color3f color -> \(colour)", "bool applyPostProcessToneMap = 1"]) + "out"
        return """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "FarGround"
            {
                asset inputs:base
                asset inputs:clouds
                float inputs:shade = 0
                token outputs:mtlx:surface.connect = <\(surface)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
