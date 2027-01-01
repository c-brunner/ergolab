// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// What a road shows from close by: the chippings in the asphalt, cracks and mended patches, the stones of a gravel road, and in rain the rings
/// that drops leave on the wet surface.
public enum RoadDetail {
    public static let size = 512
    /// Metres that the grain and the cracks cover.
    static let grainLength: Float = 1.9, crackLength: Float = 14

    /// `size` x `size` RGBA pixels that repeat without a seam, neutral on average (`GroundDetail.neutral`). Red: chippings, green: cracks and patches,
    /// blue: loose stones.
    public static func pattern() -> [UInt8] { layers().pattern }

    /// The pattern, and how high the same chippings, the plates between the cracks and the stones stand (m), for the relief (`SurfaceRelief`).
    static func layers() -> (pattern: [UInt8], heights: [SIMD3<Float>]) {
        typealias Lattice = GroundDetail.Lattice
        let chips = GroundDetail.Stones(64, seed: 81), sand = Lattice(240, 240, seed: 82), blotch = Lattice(12, 12, seed: 83)
        let plates = GroundDetail.Stones(5, seed: 84), pieces = GroundDetail.Stones(17, seed: 85), bend = Lattice(23, 23, seed: 86), bend2 = Lattice(70, 70, seed: 87)
        let gap = Lattice(9, 9, seed: 88), crazed = Lattice(6, 6, seed: 89), mended = Lattice(4, 7, seed: 90), stones = GroundDetail.Stones(34, seed: 91), wear = Lattice(3, 3, seed: 92)
        func wrap(_ x: Float) -> Float { min(max(x - x.rounded(.down), 0), 0.99999) }
        var values = [SIMD3<Float>](repeating: .zero, count: size * size), heights = values
        for row in 0..<size {
            let v = Float(row) / Float(size)
            for column in 0..<size {
                let u = Float(column) / Float(size), fine = sand(u, v)
                // Chippings of two centimetres, a few of them pale, in dark binder.
                let chip = chips(u, v), pale: Float = chip.tone > 0.86 ? 0.55 : 0
                let grain = (0.3 + 0.5 * chip.tone + pale) * (0.45 + 0.55 * smoothstep(0.03, 0.2, chip.edge)) + 0.25 * fine + 0.12 * blotch(u, v)
                // Long cracks that come and go, a net of fine ones in places, and patches of newer asphalt.
                let x = wrap(u + 0.05 * (bend(u, v) - 0.5) + 0.012 * (bend2(u, v) - 0.5)), y = wrap(v + 0.05 * (bend(v, u) - 0.5) + 0.012 * (bend2(v, u) - 0.5))
                let long = smoothstep(0.022, 0.006, plates(x, y).edge) * smoothstep(0.42, 0.6, gap(u, v))
                let net = smoothstep(0.05, 0.015, pieces(x, y).edge) * smoothstep(0.66, 0.8, crazed(u, v)) * 0.7
                let patch = smoothstep(0.7, 0.73, mended(u, v)) * 0.22
                let cracks = 0.8 - max(long, net) * 0.75 - patch + 0.3 * wear(u, v) + 0.04 * fine
                let stone = stones(u, v), loose = (0.3 + 0.6 * stone.tone) * (0.4 + 0.6 * smoothstep(0.02, 0.2, stone.edge)) + 0.15 * fine
                values[row * size + column] = SIMD3(grain, cracks, loose)
                heights[row * size + column] = SIMD3((0.0015 + 0.0025 * chip.tone) * smoothstep(0, 0.35, chip.edge) + 0.0005 * fine, -0.015 * (patch + max(long, net)),
                                                     (0.003 + 0.006 * stone.tone) * smoothstep(0, 0.45, stone.edge))
            }
        }
        return (GroundDetail.neutral(values, contrast: 0.19), heights)
    }

    /// How much of the chippings and stones still shows through trodden snow (cracks do not): with all of them it looks like cobbles.
    static let throughSnow = SIMD3<Float>(0.15, 0, 0.15)

    /// How strongly a surface shows the chippings, the cracks and the stones.
    public static func shares(_ surface: RoadSurface, snowy: Bool = false) -> SIMD3<Float> {
        if snowy { return shares(surface) * throughSnow }
        switch surface {
        case .asphalt: return SIMD3(0.8, 0.5, 0)
        case .pavedPath: return SIMD3(0.7, 0.6, 0)
        case .gravel, .gravelPath: return SIMD3(0.2, 0, 0.85)
        default: return .zero
        }
    }

    /// Whether the material with the detail suits a surface: it has no soft edges, so natural paths keep theirs.
    public static func suits(_ surface: RoadSurface) -> Bool { !surface.isNatural }
}

/// The material of roads with `RoadDetail`: a graph of shader nodes as USD text, like `ReflectionGraph`.
public enum RoadGraph {
    public static let materialPath = "/Root/Road"
    /// The values that the app sets: the picture of the road, its brightness, the pattern and how much of each channel shows, the rings of the
    /// rain (0 or 1), and (only in the lit form) how much of the colour glows. Last the shadows of the clouds (`CloudShade`).
    public enum Input: String, CaseIterable, Sendable { case base, light, pattern, chips, cracks, stones, rain, glow, clouds, shade }

    /// Metres from the eye at which the grain and the cracks begin to fade and are gone; the rings are gone at `ringEnd`.
    static let grainStart: Float = 5, grainEnd: Float = 40, crackStart: Float = 25, crackEnd: Float = 160, ringEnd: Float = 26
    /// Metres between two drops of a layer, and how many rings a place has in a second.
    static let drops: [(cell: Float, rate: Float, shift: Float)] = [(0.42, 1.7, 0), (0.31, 2.1, 17.3), (0.55, 1.4, 41.9)]

    /// `ragged`: for natural paths, whose edges are cut out by the alpha of the picture. `mirrors`: a wet road with the sky in it (`ReflectionGraph.wetRoad`)
    public static func usda(lit: Bool = false, ragged: Bool = false, finish: SurfaceFinish = [], mirrors: Bool = false, soft: Bool = false) -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        func path(_ i: Input) -> String { "\(materialPath).inputs:\(i.rawValue)" }
        func pair(_ x: String, _ y: String) -> String { b.add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> \(x)", "float in2 -> \(y)"]) + "out" }
        func texture(_ i: Input, at coordinate: String, across: String) -> String {
            b.add("ND_RealityKitTexture2D_color4", [("color4f", "out")], ["asset file -> \(path(i))", "string u_wrap_mode = \"\(across)\"", "string v_wrap_mode = \"repeat\"",
                                                                       "string mip_filter = \"linear\"", "int max_anisotropy = 8", "float2 texcoord -> \(coordinate)"]) + "out"
        }
        func channels(_ colour: String) -> (r: String, g: String, b: String) {
            let node = b.add("ND_separate4_color4", [("float", "outr"), ("float", "outg"), ("float", "outb"), ("float", "outa")], ["color4f in -> \(colour)"])
            return (node + "outr", node + "outg", node + "outb")
        }
        func fade(_ away: String, _ start: Float, _ end: Float) -> String {
            b.plus(b.times(b.number("ND_smoothstep_float", ["float in -> \(away)", "float low = \(start)", "float high = \(end)"]), -1), 1)
        }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")],
                       ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        // (The nodes count the rows of a picture from the other end than the materials without a graph.)
        let picture = texture(.base, at: pair(uv + "outx", b.plus(b.times(uv + "outy", -1), 1)), across: "clamp_to_edge")
        let place = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""])), eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let away = b.number("ND_magnitude_vector3", ["float3 in -> " + b.vector("ND_combine3_vector3", [
            "float in1 -> " + b.minus(place.x, eye.x), "float in2 -> " + b.minus(place.y, eye.y), "float in3 -> " + b.minus(place.z, eye.z)])])
        let near = channels(texture(.pattern, at: pair(b.times(place.x, 1 / RoadDetail.grainLength), b.times(place.z, 1 / RoadDetail.grainLength)), across: "repeat"))
        let wide = channels(texture(.pattern, at: pair(b.times(place.x, 1 / RoadDetail.crackLength), b.times(place.z, 1 / RoadDetail.crackLength)), across: "repeat"))
        func change(_ value: String, _ share: Input) -> String { b.times(b.times(b.plus(value, -128.0 / 255), 2), path(share)) }
        let sum = b.plus(b.times(b.plus(change(near.r, .chips), change(near.b, .stones)), fade(away, grainStart, grainEnd)), b.times(change(wide.g, .cracks), fade(away, crackStart, crackEnd)))
        let lightness = b.times(b.clamp(b.plus(sum, 1), 0.2, 2), path(.light)), open = b.cloudShade(x: place.x, z: place.z, clouds: path(.clouds), shade: path(.shade))
        let factor = b.times(lightness, open)
        var colour = b.colour("ND_multiply_color3FA", ["color3f in1 -> " + b.colour("ND_convert_color4_color3", ["color4f in -> \(picture)"]), "float in2 -> \(factor)"])

        let before = colour, spot = SurfaceFinish.Place(kind: .road, world: place, eye: eye, away: away, open: open, grain: near.r, across: uv + "outx", root: materialPath)
        colour = finish.apply(&b, colour: colour, at: spot)

        if mirrors { colour = ReflectionGraph.wetRoad(&b, over: colour, place: place) }

        // Rings of the rain: in every cell of a grid one drop falls again and again, each time at another place, and its ring widens and fades.
        let time = b.number("ND_time_float", [])
        var rings = ""
        for layer in drops {
            let x = b.plus(b.times(place.x, 1 / layer.cell), layer.shift), y = b.plus(b.times(place.z, 1 / layer.cell), layer.shift)
            let i = b.number("ND_floor_float", ["float in -> \(x)"]), j = b.number("ND_floor_float", ["float in -> \(y)"])
            func random(_ k: String, _ shift: Float) -> String {
                b.number("ND_cellnoise3d_float", ["float3 position -> " + b.vector("ND_combine3_vector3", [
                    "float in1 -> " + b.plus(i, shift), "float in2 -> " + b.plus(j, 0.5), "float in3 -> " + k])])
            }
            let clock = b.plus(b.times(time, layer.rate), b.times(random(b.times(time, 0), 0.5), 9)), turn = b.number("ND_floor_float", ["float in -> \(clock)"])
            let age = b.minus(clock, turn), step = b.plus(turn, 0.5)
            let dx = b.minus(b.minus(x, i), b.plus(b.times(random(step, 40.5), 0.5), 0.25)), dy = b.minus(b.minus(y, j), b.plus(b.times(random(step, 90.5), 0.5), 0.25))
            let distance = b.number("ND_sqrt_float", ["float in -> " + b.plus(b.times(dx, dx), b.times(dy, dy))])
            let off = b.number("ND_absval_float", ["float in -> " + b.minus(distance, b.times(age, 0.24))])
            let ring = b.times(b.plus(b.times(b.number("ND_smoothstep_float", ["float in -> \(off)", "float low = 0.012", "float high = 0.05"]), -1), 1), b.plus(b.times(age, -1), 1))
            rings = rings.isEmpty ? ring : b.plus(rings, ring)
        }
        let shine = b.times(b.times(rings, b.times(path(.rain), path(.light))), b.times(fade(away, 8, ringEnd), 0.16))
        let wet = b.colour("ND_add_color3", ["color3f in1 -> \(colour)", "color3f in2 -> " + b.colour("ND_combine3_color3", ["float in1 -> \(shine)", "float in2 -> \(shine)", "float in3 -> \(shine)"])])
        var cut: [String] = []
        if ragged {
            let alpha = b.add("ND_separate4_color4", [("float", "outr"), ("float", "outg"), ("float", "outb"), ("float", "outa")], ["color4f in -> \(picture)"]) + "outa"
            cut = ["float opacity -> \(alpha)", "float opacityThreshold = 0.5"]
        }
        let surface: String
        if lit {
            let snow = { (b: inout ReflectionGraph.Builder, plain: String) in SnowGlow.split(&b, plain, before: before, glow: path(.glow), at: spot) }
            var (base, glow) = SurfaceLight.split(&b, wet, glow: path(.glow), snow: finish.contains(.snowGlow) ? snow : nil)
            if soft { base = b.colour("ND_multiply_color3FA", ["color3f in1 -> \(base)", "float in2 -> " + b.softShade(place, away: away, root: materialPath, on: .ground)]) }
            surface = b.add("ND_realitykit_pbr_surfaceshader", [("token", "out")], ["color3f baseColor -> \(base)", "color3f emissiveColor -> \(glow)", "float roughness = 1",
                                                                                "float metallic = 0", "float specular = 0"] + cut) + "out"
        } else {
            surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")], ["color3f color -> \(wet)", "bool applyPostProcessToneMap = 1"] + cut) + "out"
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
            def Material "Road"
            {
                asset inputs:base
                float inputs:light = 1
                asset inputs:pattern
                float inputs:chips = 0
                float inputs:cracks = 0
                float inputs:stones = 0
                float inputs:rain = 0
                float inputs:glow = 1
                asset inputs:clouds
                float inputs:shade = 0
        \(SurfaceFinish.declarations(finish))\(mirrors ? ReflectionGraph.wetRoadDeclarations : "")\(ShadowRules.declarations(soft))        token outputs:mtlx:surface.connect = <\(surface)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
