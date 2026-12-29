// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// The material that shows the sky in lakes, rivers and wet roads: a graph of shader nodes, written as a USD text that RealityKit loads at run time
/// (no file of Reality Composer Pro and no Metal compiler needed). For every pixel it mirrors the line of sight at the surface, looks up what the sky
/// and the clouds (the textures of the two domes, `SkyDomeMesh`) have there, and mixes it with the colour of the surface: little when looking
/// down, nearly everything along the surface.
///
/// Mountains, trees and houses are not in the mirror: only the sky is.
public enum ReflectionGraph {
    public static let materialPath = "/Root/Mirror"

    /// Names of the values that the app sets.
    public enum Input: String, CaseIterable, Sendable {
        /// Textures: the colour of the surface, the sky, the clouds (with alpha).
        case base, sky, clouds
        /// Brightness of `base`; how much of the sky is shown at most; height of the ripples (slope); size of the ripples (1/m).
        case tint, strength, ripple, rippleScale
        /// Share of the surface that is only half wet (0 = the same everywhere, 1 = puddles).
        case puddles
        /// How much of a turn the clouds have drifted; 0 without clouds, else 1.
        case cloudTurn, cloudShare
        /// Fog of the distance band.
        case haze, hazeColour

        var type: String {
            switch self {
            case .base, .sky, .clouds: return "asset"
            case .hazeColour: return "color3f"
            default: return "float"
            }
        }
    }

    /// How the sky is reflected: water has moving ripples, a wet road has puddles and hardly any ripples.
    public struct Look: Sendable, Equatable {
        public var tint: Float, strength: Float, ripple: Float, rippleScale: Float, puddles: Float
        /// The palette colour of water already holds some sky; without it the bed is darker.
        public static let water = Look(tint: 0.6, strength: 0.9, ripple: 0.09, rippleScale: 0.7, puddles: 0)
        public static let wetRoad = Look(tint: 0.85, strength: 0.38, ripple: 0.015, rippleScale: 3, puddles: 0.6)
    }

    /// Where the texture of the sky dome shows a direction (x east, y up, z south): the same place as in `SkyDomeMesh` with `flipV`.
    public static func skyCoordinate(_ d: SIMD3<Float>) -> SIMD2<Float> {
        let turn = atan2(d.x, -d.z) / (2 * .pi)
        return SIMD2(turn < 0 ? turn + 1 : turn, (asin(min(max(d.y, -1), 1)) * 180 / .pi + 10) / 100)
    }

    /// Writes the nodes of a material.
    struct Builder {
        /// The path of the material.
        var root = ReflectionGraph.materialPath
        var nodes: [String] = []

        init(root: String = ReflectionGraph.materialPath) { self.root = root }

        /// Adds a node; every input is "type name = value" or "type name -> output". Gives back the path of its (first) output.
        mutating func add(_ id: String, _ outputs: [(type: String, name: String)], _ inputs: [String]) -> String {
            let name = "N\(nodes.count)"
            var lines = ["        def Shader \"\(name)\"", "        {", "            uniform token info:id = \"\(id)\""]
            for input in inputs {
                if let arrow = input.range(of: " -> ") {
                    let left = input[..<arrow.lowerBound].split(separator: " ")
                    lines.append("            \(left[0]) inputs:\(left[1]).connect = <\(input[arrow.upperBound...])>")
                } else {
                    let left = input.split(separator: " ", maxSplits: 1)
                    lines.append("            \(left[0]) inputs:\(left[1])")
                }
            }
            for output in outputs { lines.append("            \(output.type) outputs:\(output.name)") }
            lines.append("        }")
            nodes.append(lines.joined(separator: "\n"))
            return "\(root)/\(name).outputs:"
        }

        mutating func number(_ id: String, _ inputs: [String]) -> String { add(id, [("float", "out")], inputs) + "out" }
        mutating func vector(_ id: String, _ inputs: [String]) -> String { add(id, [("float3", "out")], inputs) + "out" }
        mutating func colour(_ id: String, _ inputs: [String]) -> String { add(id, [("color3f", "out")], inputs) + "out" }
        mutating func times(_ a: String, _ factor: Float) -> String { number("ND_multiply_float", ["float in1 -> \(a)", "float in2 = \(factor)"]) }
        mutating func times(_ a: String, _ b: String) -> String { number("ND_multiply_float", ["float in1 -> \(a)", "float in2 -> \(b)"]) }
        mutating func plus(_ a: String, _ value: Float) -> String { number("ND_add_float", ["float in1 -> \(a)", "float in2 = \(value)"]) }
        mutating func plus(_ a: String, _ b: String) -> String { number("ND_add_float", ["float in1 -> \(a)", "float in2 -> \(b)"]) }
        mutating func minus(_ a: String, _ b: String) -> String { number("ND_subtract_float", ["float in1 -> \(a)", "float in2 -> \(b)"]) }
        mutating func clamp(_ a: String, _ low: Float, _ high: Float) -> String {
            number("ND_clamp_float", ["float in -> \(a)", "float low = \(low)", "float high = \(high)"])
        }
        mutating func parts(_ a: String) -> (x: String, y: String, z: String) {
            let node = add("ND_separate3_vector3", [("float", "outx"), ("float", "outy"), ("float", "outz")], ["float3 in -> \(a)"])
            return (node + "outx", node + "outy", node + "outz")
        }
        mutating func texture(_ input: Input, at coordinate: String?, wraps: Bool, mipmaps: Bool) -> String {
            var inputs = ["asset file -> \(ReflectionGraph.path(input))", "string u_wrap_mode = \"\(wraps ? "repeat" : "clamp_to_edge")\"",
                          "string v_wrap_mode = \"\(input == .base ? "repeat" : "clamp_to_edge")\"", "string mip_filter = \"\(mipmaps ? "linear" : "none")\""]
            if input == .base { inputs.append("int max_anisotropy = 8") }
            if let coordinate { inputs.append("float2 texcoord -> \(coordinate)") }
            return add("ND_RealityKitTexture2D_color4", [("color4f", "out")], inputs) + "out"
        }
    }

    private static func path(_ input: Input) -> String { "\(materialPath).inputs:\(input.rawValue)" }

    /// The USD text (`.usda`) of the material at `materialPath`.
    public static func usda() -> String {
        var b = Builder()
        func input(_ i: Input) -> String { path(i) }
        // The line of sight, from the surface to the eye (turned that way round whatever the node gives: the surfaces are seen from above).
        let sight = b.parts(b.vector("ND_normalize_vector3", ["float3 in -> " + b.vector("ND_realitykit_viewdirection_vector3", ["string space = \"world\""])]))
        let up = b.number("ND_sign_float", ["float in -> \(sight.y)"])
        let vx = b.times(sight.x, up), vz = b.times(sight.z, up)
        let vy = b.number("ND_max_float", ["float in1 -> " + b.times(sight.y, up), "float in2 = 0.002"])

        // Ripples: a noise in the plane that changes with time. Far away, seen flat, they average out (and would flicker).
        let place = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""]))
        let time = b.times(b.number("ND_time_float", []), 0.8)
        let wave = b.parts(b.vector("ND_noise3d_vector3", ["float3 position -> " + b.vector("ND_combine3_vector3", [
            "float in1 -> " + b.times(place.x, input(.rippleScale)), "float in2 -> \(time)", "float in3 -> " + b.times(place.z, input(.rippleScale))])]))
        let height = b.times(input(.ripple), b.clamp(b.times(vy, 5), 0.05, 1))
        let normal = b.parts(b.vector("ND_normalize_vector3", ["float3 in -> " + b.vector("ND_combine3_vector3", [
            "float in1 -> " + b.times(wave.x, height), "float in2 = 1", "float in3 -> " + b.times(wave.z, height)])]))

        // The mirrored line: 2 (n v) n - v. It never points below the horizon.
        let facing = b.plus(b.plus(b.times(normal.x, vx), b.times(normal.y, vy)), b.times(normal.z, vz))
        let cosine = b.clamp(facing, 0.001, 1), twice = b.times(facing, 2)
        let rx = b.minus(b.times(twice, normal.x), vx), rz = b.minus(b.times(twice, normal.z), vz)
        let ry = b.clamp(b.minus(b.times(twice, normal.y), vy), 0.015, 1)

        // Its place in the pictures of the sky (`skyCoordinate`).
        let turn = b.times(b.number("ND_atan2_float", ["float iny -> \(rx)", "float inx -> " + b.times(rz, -1)]), 1 / (2 * .pi))
        let rise = b.plus(b.times(b.number("ND_asin_float", ["float in -> \(ry)"]), 1.8 / .pi), 0.1)
        // (The nodes count the rows of a picture from the top, the coordinate of the dome from the bottom.)
        let row = b.plus(b.times(rise, -1), 1)
        func coordinate(_ u: String) -> String { b.add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> \(u)", "float in2 -> \(row)"]) + "out" }
        let sky = b.colour("ND_convert_color4_color3", ["color4f in -> " + b.texture(.sky, at: coordinate(turn), wraps: true, mipmaps: false)])
        let clouds = b.texture(.clouds, at: coordinate(b.plus(turn, input(.cloudTurn))), wraps: true, mipmaps: false)
        let cloudAlpha = b.add("ND_separate4_color4", [("float", "outr"), ("float", "outg"), ("float", "outb"), ("float", "outa")], ["color4f in -> \(clouds)"]) + "outa"
        let above = b.colour("ND_mix_color3", ["color3f fg -> " + b.colour("ND_convert_color4_color3", ["color4f in -> \(clouds)"]), "color3f bg -> \(sky)",
                                               "float mix -> " + b.times(cloudAlpha, input(.cloudShare))])

        // How much is mirrored: 2 % looking straight down, all of it along the surface (Schlick).
        let grazing = b.number("ND_power_float", ["float in1 -> " + b.plus(b.times(cosine, -1), 1), "float in2 = 5"])
        let mirrored = b.times(b.plus(b.times(grazing, 0.98), 0.02), input(.strength))
        let spots = b.number("ND_noise3d_float", ["float3 position -> " + b.vector("ND_combine3_vector3", [
            "float in1 -> " + b.times(place.x, 0.8), "float in2 = 0.5", "float in3 -> " + b.times(place.z, 0.8)])])
        let puddle = b.number("ND_smoothstep_float", ["float in -> \(spots)", "float low = -0.1", "float high = 0.25"])
        let dry = b.times(b.plus(b.times(puddle, -1), 1), input(.puddles))
        let share = b.times(mirrored, b.plus(b.times(dry, -1), 1))

        let base = b.colour("ND_multiply_color3FA", ["color3f in1 -> " + b.colour("ND_convert_color4_color3", ["color4f in -> " + b.texture(.base, at: nil, wraps: true, mipmaps: true)]),
                                                     "float in2 -> \(input(.tint))"])
        let surface = b.colour("ND_mix_color3", ["color3f fg -> \(above)", "color3f bg -> \(base)", "float mix -> \(share)"])
        let hazy = b.colour("ND_mix_color3", ["color3f fg -> \(input(.hazeColour))", "color3f bg -> \(surface)", "float mix -> \(input(.haze))"])
        let out = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")], ["color3f color -> \(hazy)", "bool applyPostProcessToneMap = 1"]) + "out"

        let inputs = Input.allCases.map { input -> String in
            switch input.type {
            case "asset": return "        asset inputs:\(input.rawValue)"
            case "color3f": return "        color3f inputs:\(input.rawValue) = (0, 0, 0)"
            default: return "        float inputs:\(input.rawValue) = 0"
            }
        }
        return """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "Mirror"
            {
        \(inputs.joined(separator: "\n"))
                token outputs:mtlx:surface.connect = <\(out)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
