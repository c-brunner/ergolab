// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// The material that shows the sky in lakes, rivers and wet roads: a graph of shader nodes, written as a USD text that RealityKit loads at run time
/// (no file of Reality Composer Pro and no Metal compiler needed). For every pixel it mirrors the line of sight at the surface, looks up what the sky
/// and the clouds (the textures of the two domes, `SkyDomeMesh`) have there, and mixes it with the colour of the surface: little when looking
/// down, nearly everything along the surface.
///
/// Mountains, trees and houses come from a second picture (`WaterMirror`, only on the lake whose level is `landLevel`); everywhere else only the sky is in the mirror.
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
        /// The land above the lake (`WaterMirror.View`): its picture (with the sky behind it), whether there is one, the level of the lake, the mirrored eye, and the
        /// rows that turn a direction from there into a place of the picture.
        case land, landShare, landLevel, landEye, landX, landY, landW

        var type: String {
            switch self {
            case .base, .sky, .clouds, .land: return "asset"
            case .hazeColour: return "color3f"
            case .landEye, .landX, .landY, .landW: return "float3"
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
        /// Before the names of the inputs of the mirror, in a material that has others of these names.
        var prefix = ""
        /// The light of the sun that `SurfaceLight` has added to the colour (`SurfaceLight.split`).
        var shine: String?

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
            var inputs = ["asset file -> \(root).inputs:\(prefix)\(input.rawValue)", "string u_wrap_mode = \"\(wraps ? "repeat" : "clamp_to_edge")\"",
                          "string v_wrap_mode = \"\(input == .base ? "repeat" : "clamp_to_edge")\"", "string mip_filter = \"\(mipmaps ? "linear" : "none")\""]
            if input == .base { inputs.append("int max_anisotropy = 8") }
            if let coordinate { inputs.append("float2 texcoord -> \(coordinate)") }
            return add("ND_RealityKitTexture2D_color4", [("color4f", "out")], inputs) + "out"
        }
    }

    private static func path(_ input: Input) -> String { "\(materialPath).inputs:\(input.rawValue)" }

    /// The land with the sky behind it. The mirrored line of sight (with its ripples) is followed for a while and the place it reaches is looked up in the picture of the mirrored
    /// camera: without ripples that is the same place of the picture however far it is followed, so the foot of a tree stays at the shore.
    /// Far away the ripples are smaller than a pixel. There only their mean is left: the picture is drawn out upwards (one sees the sides of the waves that
    /// face the eye), by four looks one above the other.
    private static func land(_ b: inout Builder, over sky: String, place: (x: String, y: String, z: String), ray: (x: String, y: String, z: String)) -> String {
        func vector(_ x: String, _ y: String, _ z: String) -> String { b.vector("ND_combine3_vector3", ["float in1 -> \(x)", "float in2 -> \(y)", "float in3 -> \(z)"]) }
        func dot(_ p: String, _ row: Input) -> String { b.number("ND_dotproduct_vector3", ["float3 in1 -> \(p)", "float3 in2 -> \(path(row))"]) }
        let eye = b.parts(path(.landEye))
        let fromEye = vector(b.minus(place.x, eye.x), b.minus(place.y, eye.y), b.minus(place.z, eye.z))
        let away = b.number("ND_magnitude_vector3", ["float3 in -> \(fromEye)"]), on = b.clamp(b.times(away, 0.5), 2, 200)
        let reached = b.vector("ND_add_vector3", ["float3 in1 -> \(fromEye)", "float3 in2 -> " + vector(b.times(ray.x, on), b.times(ray.y, on), b.times(ray.z, on))])
        // One look stands for this much of the ripples' slope; near the eye they are seen one by one.
        let far = b.number("ND_smoothstep_float", ["float in -> \(away)", "float low = 15", "float high = 150"])
        let rise = b.times(b.times(b.times(path(.ripple), far), 0.55), on)
        var sum = ""
        for (n, weight) in [Float(0.4), 0.3, 0.2, 0.1].enumerated() {
            let q = n == 0 ? reached : b.vector("ND_add_vector3", ["float3 in1 -> \(reached)", "float3 in2 -> " + b.vector("ND_combine3_vector3", ["float in1 = 0", "float in2 -> " + b.times(rise, Float(n)), "float in3 = 0"])])
            let w = b.number("ND_max_float", ["float in1 -> " + dot(q, .landW), "float in2 = 0.001"])
            // (The nodes count the rows of a picture from the top, the projection from the bottom.)
            func half(_ row: Input, _ sign: Float) -> String { b.plus(b.times(b.number("ND_divide_float", ["float in1 -> " + dot(q, row), "float in2 -> \(w)"]), sign / 2), 0.5) }
            let at = b.add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> " + half(.landX, 1), "float in2 -> " + half(.landY, -1)]) + "out"
            let look = b.add("ND_RealityKitTexture2D_color4", [("color4f", "out")], ["asset file -> \(path(.land))", "string mip_filter = \"none\"", "float2 texcoord -> \(at)"]) + "out"
            let part = b.add("ND_multiply_color4FA", [("color4f", "out")], ["color4f in1 -> \(look)", "float in2 = \(weight)"]) + "out"
            sum = n == 0 ? part : b.add("ND_add_color4", [("color4f", "out")], ["color4f in1 -> \(sum)", "color4f in2 -> \(part)"]) + "out"
        }
        // Only on the lake that the picture was made for.
        let isLevel = b.number("ND_ifgreater_float", ["float value1 -> " + b.number("ND_absval_float", ["float in -> " + b.minus(place.y, path(.landLevel))]), "float value2 = 0.02",
                                                      "float in1 = 0", "float in2 -> \(path(.landShare))"])
        return b.colour("ND_mix_color3", ["color3f fg -> " + b.colour("ND_convert_color4_color3", ["color4f in -> \(sum)"]), "color3f bg -> \(sky)", "float mix -> \(isLevel)"])
    }

    /// The sky as a flat wet surface at `place` shows it, how much of it (0 ... 1), and the mirrored line of sight. The material of the builder has the inputs for it.
    private static func mirroredSky(_ b: inout Builder, place: (x: String, y: String, z: String)) -> (sky: String, share: String, ray: (x: String, y: String, z: String)) {
        let root = "\(b.root).inputs:\(b.prefix)"
        func input(_ i: Input) -> String { root + i.rawValue }
        // The line of sight, from the surface to the eye (turned that way round whatever the node gives: the surfaces are seen from above).
        let sight = b.parts(b.vector("ND_normalize_vector3", ["float3 in -> " + b.vector("ND_realitykit_viewdirection_vector3", ["string space = \"world\""])]))
        let up = b.number("ND_sign_float", ["float in -> \(sight.y)"])
        let vx = b.times(sight.x, up), vz = b.times(sight.z, up)
        let vy = b.number("ND_max_float", ["float in1 -> " + b.times(sight.y, up), "float in2 = 0.002"])

        // Ripples: a noise in the plane that changes with time. Far away, seen flat, they average out (and would flicker).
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
        return (above, share, (rx, ry, rz))
    }

    /// The sky on a wet road, over the colour that the road has (`RoadGraph`). `wetRoadDeclarations`: the values it needs; the app sets the pictures of the sky.
    static func wetRoad(_ b: inout Builder, over colour: String, place: (x: String, y: String, z: String)) -> String {
        b.prefix = wetRoadPrefix
        defer { b.prefix = "" }
        let mirror = mirroredSky(&b, place: place)
        return b.colour("ND_mix_color3", ["color3f fg -> \(mirror.sky)", "color3f bg -> \(colour)", "float mix -> \(mirror.share)"])
    }

    public static let wetRoadPrefix = "wet_"
    static let wetRoadDeclarations = """
                asset inputs:\(wetRoadPrefix)sky
                asset inputs:\(wetRoadPrefix)clouds
                float inputs:\(wetRoadPrefix)cloudTurn = 0
                float inputs:\(wetRoadPrefix)cloudShare = 0
                float inputs:\(wetRoadPrefix)strength = \(Look.wetRoad.strength)
                float inputs:\(wetRoadPrefix)ripple = \(Look.wetRoad.ripple)
                float inputs:\(wetRoadPrefix)rippleScale = \(Look.wetRoad.rippleScale)
                float inputs:\(wetRoadPrefix)puddles = \(Look.wetRoad.puddles)

        """

    /// The USD text (`.usda`) of the material at `materialPath`.
    public static func usda() -> String {
        var b = Builder()
        func input(_ i: Input) -> String { path(i) }
        let place = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""]))
        let seen = mirroredSky(&b, place: place)
        let mirror = land(&b, over: seen.sky, place: place, ray: seen.ray)
        let base = b.colour("ND_multiply_color3FA", ["color3f in1 -> " + b.colour("ND_convert_color4_color3", ["color4f in -> " + b.texture(.base, at: nil, wraps: true, mipmaps: true)]),
                                                     "float in2 -> \(input(.tint))"])
        let surface = b.colour("ND_mix_color3", ["color3f fg -> \(mirror)", "color3f bg -> \(base)", "float mix -> \(seen.share)"])
        let hazy = b.colour("ND_mix_color3", ["color3f fg -> \(input(.hazeColour))", "color3f bg -> \(surface)", "float mix -> \(input(.haze))"])
        let out = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")], ["color3f color -> \(hazy)", "bool applyPostProcessToneMap = 1"]) + "out"

        let inputs = Input.allCases.map { input -> String in
            switch input.type {
            case "asset": return "        asset inputs:\(input.rawValue)"
            case "color3f": return "        color3f inputs:\(input.rawValue) = (0, 0, 0)"
            case "float3": return "        float3 inputs:\(input.rawValue) = (0, 0, 1)"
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
