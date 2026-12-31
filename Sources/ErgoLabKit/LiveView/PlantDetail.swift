// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Leaves, needles and bark on the plants from close by, and trees that move in the wind. The plants stay the simple shapes they are; a texture coordinate
/// tells the material which way a face looks and how high it is above the foot of its tree.
public enum PlantDetail {
    /// The vertices of one tree in a plant mesh, and the height of its foot.
    public struct Tree: Sendable, Equatable {
        public var vertices: Range<Int>
        public var foot: Float
        public init(vertices: Range<Int>, foot: Float) { self.vertices = vertices; self.foot = foot }
    }

    /// The tallest tree that the coordinate can hold (m).
    static let tallest: Float = 45

    /// The texture coordinates of a plant mesh for `PlantGraph`. Across: the colour, as before. Along: the axis that the face looks along (0 east,
    /// 1 south, 2 up) plus the height above the foot (0 ... 0.9; 0 for everything that is not a tree, which therefore stands still).
    public static func coordinates(_ mesh: MeshData, trees: [Tree]) -> [SIMD2<Float>] {
        var result = mesh.uvs
        for index in result.indices {
            let n = simd_abs(mesh.normals[index])
            result[index].y = n.y > max(n.x, n.z) ? 2 : (n.z > n.x ? 1 : 0)
        }
        for tree in trees {
            for index in tree.vertices where index < result.count {
                result[index].y += min(max((mesh.positions[index].y - tree.foot) / tallest, 0), 1) * 0.9
            }
        }
        return result
    }

    /// What each colour of `ObjectPalette` is made of, one pixel each. Red: leaves, green: needles, blue: bark and stone; black: smooth.
    public static func kinds() -> [UInt8] {
        typealias Index = ObjectPalette.Index
        var pixels = [UInt8](repeating: 0, count: ObjectPalette.count * 4)
        for index in 0..<ObjectPalette.count { pixels[index * 4 + 3] = 255 }
        for index in [Index.leaf, Index.leafLight, Index.bush] { pixels[index * 4] = 255 }
        // (Blossom hides most of the dark between the leaves.)
        for index in [Index.blossomWhite, Index.blossomCream, Index.blossomPink, Index.blossomRose] { pixels[index * 4] = 95 }
        for index in [Index.coniferDark, Index.coniferMid, Index.coniferLight, Index.larch] { pixels[index * 4 + 1] = 255 }
        for index in [Index.trunk, Index.birch, Index.bare, Index.rock, Index.rockDark, Index.tunnelWall] { pixels[index * 4 + 2] = 255 }
        return pixels
    }

    public static let size = 512
    /// Metres that the pattern covers.
    static let length: Float = 3.6

    /// Thousands of small leaves painted over each other in all directions, the first ones dark (deep in the crown), the last ones light, each with a
    /// lighter half and going on over the edges of the pattern.
    private static func scatteredLeaves() -> [Float] {
        var picture = [Float](repeating: 0.1, count: size * size), random = DeterministicRandom(seed: 32)
        let count = 5200
        for index in 0..<count {
            let depth = Float(index) / Float(count)
            let x = Float(random.unit()) * Float(size), y = Float(random.unit()) * Float(size), angle = Float(random.unit()) * 2 * .pi
            let long = 8 + 6 * Float(random.unit()), wide = long * 0.42, tone = 0.12 + 0.6 * depth + 0.28 * Float(random.unit())
            let c = cos(angle), s = sin(angle), reach = Int(long.rounded(.up))
            for dy in -reach...reach {
                for dx in -reach...reach {
                    let along = (Float(dx) * c + Float(dy) * s) / long, across = (Float(dy) * c - Float(dx) * s) / wide
                    // Pointed at both ends.
                    guard abs(across) < 1 - along * along, abs(along) < 1 else { continue }
                    let px = (Int(x) + dx + size) % size, py = (Int(y) + dy + size) % size
                    picture[py * size + px] = tone * (across > 0 ? 1 : 0.8)
                }
            }
        }
        return picture
    }

    /// `size` x `size` RGBA pixels that repeat without a seam, neutral on average like `GroundDetail.pattern()`; rows are height. Red: leaves, green:
    /// needles on drooping twigs, blue: bark and stone.
    public static func pattern() -> [UInt8] {
        typealias Lattice = GroundDetail.Lattice
        let foliage = scatteredLeaves(), clumps = Lattice(8, 8, seed: 31), bend = Lattice(11, 11, seed: 34), patch = Lattice(5, 5, seed: 35), needle = Lattice(150, 34, seed: 36), twig = Lattice(22, 13, seed: 37)
        let grain = Lattice(200, 200, seed: 38), bark = Lattice(64, 9, seed: 39), chip = Lattice(24, 24, seed: 40)
        var values = [SIMD3<Float>](repeating: .zero, count: size * size)
        for row in 0..<size {
            let v = Float(row) / Float(size)
            for column in 0..<size {
                let u = Float(column) / Float(size), fine = grain(u, v), du = 0.05 * (bend(u, v) - 0.5)
                // Clumps of leaves with shade between them.
                let leaf = foliage[row * size + column], shade = 0.45 + 0.55 * smoothstep(0.2, 0.7, clumps(u, v))
                // Needles hang from the twigs: fine strokes, dark gaps between the twigs.
                let stroke = needle(u + du, v), hang = twig(u + du, v + 0.03 * (stroke - 0.5))
                let needles = (0.35 + 0.65 * stroke) * (0.3 + 0.7 * smoothstep(0.25, 0.6, hang)) + 0.15 * patch(u, v)
                let rough = 0.5 * bark(u + 0.3 * du, v) + 0.3 * chip(u, v) + 0.2 * fine
                values[row * size + column] = SIMD3(leaf * shade + 0.05 * fine, needles, rough)
            }
        }
        return GroundDetail.neutral(values, contrast: 0.2)
    }
}

/// The material of the plants with `PlantDetail`: a graph of shader nodes as USD text, like `ReflectionGraph`.
public enum PlantGraph {
    public static let materialPath = "/Root/Plant"
    /// The values that the app sets: the colour table (in the lit form the colours that take the light, and `glow`, those that shine by themselves),
    /// the row of it (counted from the top, 0 ... 1), what the colours are made of, the pattern, how strong it is, how far the wind moves things, and the shadows of
    /// the clouds (`CloudShade`).
    public enum Input: String, CaseIterable, Sendable { case colours, glow, row, kinds, pattern, strength, wind, clouds, shade }

    static let leaf: Float = 1.0, needle: Float = 0.95, bark: Float = 0.7
    /// Metres from the eye at which the pattern begins to fade, and where it is gone.
    static let fadeStart: Float = 60, fadeEnd: Float = 330

    public static func usda(lit: Bool = false, soft: Bool = false) -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        func path(_ i: Input) -> String { "\(materialPath).inputs:\(i.rawValue)" }
        func texture(_ i: Input, at coordinate: String, wraps: Bool) -> String {
            let mode = wraps ? "repeat" : "clamp_to_edge"
            return b.add("ND_RealityKitTexture2D_color4", [("color4f", "out")],
                         ["asset file -> \(path(i))", "string u_wrap_mode = \"\(mode)\"", "string v_wrap_mode = \"\(mode)\"", "string mip_filter = \"\(wraps ? "linear" : "none")\"",
                          "int max_anisotropy = \(wraps ? 4 : 1)", "float2 texcoord -> \(coordinate)"]) + "out"
        }
        func channels(_ colour: String) -> (r: String, g: String, b: String) {
            let node = b.add("ND_separate4_color4", [("float", "outr"), ("float", "outg"), ("float", "outb"), ("float", "outa")], ["color4f in -> \(colour)"])
            return (node + "outr", node + "outg", node + "outb")
        }
        func pair(_ x: String, _ y: String) -> String { b.add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> \(x)", "float in2 -> \(y)"]) + "out" }
        func choose(_ value: String, above limit: Float, _ yes: String, _ no: String) -> String {
            b.number("ND_ifgreater_float", ["float value1 -> \(value)", "float value2 = \(limit)", "float in1 -> \(yes)", "float in2 -> \(no)"])
        }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")],
                       ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let colour = uv + "outx", code = uv + "outy"
        let axis = b.number("ND_floor_float", ["float in -> \(code)"])
        let position = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""]))

        // The pattern lies on a face from the side that the face looks at.
        let across = choose(axis, above: 0.5, position.x, position.z), along = choose(axis, above: 1.5, position.z, b.times(position.y, -1))
        let pattern = channels(texture(.pattern, at: pair(b.times(across, 1 / PlantDetail.length), b.times(along, 1 / PlantDetail.length)), wraps: true))
        let kinds = channels(texture(.kinds, at: b.add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> \(colour)", "float in2 = 0.5"]) + "out", wraps: false))
        func change(_ kind: String, _ value: String, _ factor: Float) -> String { b.times(kind, b.times(b.plus(value, -128.0 / 255), 2 * factor)) }
        let sum = b.plus(b.plus(change(kinds.r, pattern.r, leaf), change(kinds.g, pattern.g, needle)), change(kinds.b, pattern.b, bark))
        let eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let away = b.number("ND_magnitude_vector3", ["float3 in -> " + b.vector("ND_combine3_vector3", [
            "float in1 -> " + b.minus(position.x, eye.x), "float in2 -> " + b.minus(position.y, eye.y), "float in3 -> " + b.minus(position.z, eye.z)])])
        let fade = b.number("ND_smoothstep_float", ["float in -> \(away)", "float low = \(fadeStart)", "float high = \(fadeEnd)"])
        let light = b.cloudShade(x: position.x, z: position.z, clouds: path(.clouds), shade: path(.shade))
        let factor = b.times(b.clamp(b.plus(b.times(sum, b.times(path(.strength), b.plus(b.times(fade, -1), 1))), 1), 0.15, 2), light)
        func look(_ table: Input) -> String {
            let picked = b.colour("ND_convert_color4_color3", ["color4f in -> " + texture(table, at: pair(colour, path(.row)), wraps: false)])
            return b.colour("ND_multiply_color3FA", ["color3f in1 -> \(picked)", "float in2 -> \(factor)"])
        }
        let surface: String
        if lit {
            var sunny = look(.colours)
            if soft { sunny = b.colour("ND_multiply_color3FA", ["color3f in1 -> \(sunny)", "float in2 -> " + b.softShade(position, away: away, root: materialPath, on: .thing)]) }
            surface = b.add("ND_realitykit_pbr_surfaceshader", [("token", "out")], ["color3f baseColor -> \(sunny)", "color3f emissiveColor -> \(look(.glow))",
                                                                                "float roughness = 1", "float metallic = 0", "float specular = 0"]) + "out"
        } else {
            surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")], ["color3f color -> \(look(.colours))", "bool applyPostProcessToneMap = 1"]) + "out"
        }

        // Wind: the whole tree leans in slow gusts that run over the land, the more the higher; the branches tremble a little.
        let height = b.times(b.minus(code, axis), PlantDetail.tallest / 0.9), time = b.number("ND_time_float", [])
        func wave(_ x: Float, _ y: Float, _ z: Float, _ speed: Float) -> String {
            let phase = b.plus(b.plus(b.times(position.x, x), b.times(position.y, y)), b.plus(b.times(position.z, z), b.times(time, speed)))
            return b.number("ND_sin_float", ["float in -> \(phase)"])
        }
        let gust = b.plus(b.plus(b.times(wave(0.045, 0, 0.03, -0.9), 0.6), b.times(wave(-0.02, 0, 0.07, -0.55), 0.4)), 0.4)
        let lean = b.times(b.times(b.times(height, height), 0.013), path(.wind))
        let tremble = b.times(b.times(b.clamp(b.times(height, 0.15), 0, 1), 0.45), path(.wind))
        let east = b.plus(b.times(lean, gust), b.times(tremble, wave(1.1, 0.7, 0.4, 2.6)))
        let up = b.times(tremble, wave(0.5, 0.3, -1.2, 2.1)), south = b.plus(b.times(b.times(lean, gust), 0.4), b.times(tremble, wave(-0.6, 0.9, 1.0, 2.9)))
        let offset = b.vector("ND_combine3_vector3", ["float in1 -> \(east)", "float in2 -> \(up)", "float in3 -> \(south)"])
        let vertex = b.add("ND_realitykit_geometrymodifier_2_0_vertexshader", [("token", "out")], ["float3 modelPositionOffset -> \(offset)"]) + "out"
        return """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "Plant"
            {
                asset inputs:colours
                asset inputs:glow
                asset inputs:kinds
                asset inputs:pattern
                float inputs:row = 0.5
                float inputs:strength = 1
                float inputs:wind = 0
                asset inputs:clouds
                float inputs:shade = 0
        \(ShadowRules.declarations(soft))        token outputs:mtlx:surface.connect = <\(surface)>
                token outputs:realitykit:vertex.connect = <\(vertex)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
