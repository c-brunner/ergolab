// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// What is seen on the ground from close by: a pixel of the ground colours is 6.5 m wide, so this adds grain to grass, stones to scree and layers with
/// cracks to steep rock. It only makes the ground colour lighter and darker and is neutral on average, so the ground looks as before from afar.
public enum GroundDetail {
    /// How much of each kind there is at a place (0 ... 1).
    public struct Kinds: Sendable, Equatable {
        public var grass: Float = 0, rock: Float = 0, loose: Float = 0
        public init(grass: Float = 0, rock: Float = 0, loose: Float = 0) { self.grass = grass; self.rock = rock; self.loose = loose }
    }

    /// A pixel of the mask of a tile. Red: grass above the middle, loose stones below it. Green and blue: rock whose face looks east or west, and
    /// north or south (the layers are laid on such a face from that side). `clear`: what fog leaves of it.
    static func maskPixel(_ kinds: Kinds, normal: SIMD3<Float>, clear: Float) -> (UInt8, UInt8, UInt8) {
        let east = abs(normal.x), north = abs(normal.y), share = east + north > 1e-4 ? smoothstep(0.3, 0.7, east / (east + north)) : 0.5
        func byte(_ v: Float) -> UInt8 { UInt8(min(max(v, 0), 1) * 255 + 0.5) }
        return (byte(128.0 / 255 + (kinds.grass - kinds.loose) * clear * 0.498), byte(kinds.rock * share * clear), byte(kinds.rock * (1 - share) * clear))
    }

    // MARK: The pattern

    public static let size = 512
    /// Metres that the pattern covers on flat ground, and on a rock face.
    public static let flatLength = 5.0, faceLength = 24.0
    /// How often the pattern repeats across a tile: whole numbers, so that it goes on across the border of two tiles.
    public static func repeats(tileMeters: Double) -> (flat: Float, face: Float) {
        (Float(max((tileMeters / flatLength).rounded(), 1)), Float(max((tileMeters / faceLength).rounded(), 1)))
    }

    /// Smooth noise on a grid of cells that goes on over the edges of the pattern.
    struct Lattice {
        let across: Int, down: Int
        let values: [Float]
        init(_ across: Int, _ down: Int, seed: UInt64) {
            self.across = across
            self.down = down
            var random = DeterministicRandom(seed: DeterministicRandom.seed(across, down, seed))
            values = (0..<across * down).map { _ in Float(random.unit()) }
        }
        /// `u`, `v`: 0 ... 1 across the pattern (any other value wraps round).
        func callAsFunction(_ u: Float, _ v: Float) -> Float {
            let x = (u - u.rounded(.down)) * Float(across), y = (v - v.rounded(.down)) * Float(down)
            let i = min(Int(x), across - 1), j = min(Int(y), down - 1), i1 = (i + 1) % across, j1 = (j + 1) % down
            let a = x - Float(i), b = y - Float(j), tx = a * a * (3 - 2 * a), ty = b * b * (3 - 2 * b)
            let top = values[j * across + i] * (1 - tx) + values[j * across + i1] * tx, low = values[j1 * across + i] * (1 - tx) + values[j1 * across + i1] * tx
            return top * (1 - ty) + low * ty
        }
    }

    /// Stones side by side, one in each cell of a grid: the distance to the edge of the stone (in cells) and its tone.
    struct Stones {
        let cells: Int
        let points: [SIMD3<Float>]
        init(_ cells: Int, seed: UInt64) {
            self.cells = cells
            var random = DeterministicRandom(seed: seed)
            points = (0..<cells * cells).map { _ in SIMD3(0.12 + 0.76 * Float(random.unit()), 0.12 + 0.76 * Float(random.unit()), Float(random.unit())) }
        }
        func callAsFunction(_ u: Float, _ v: Float) -> (edge: Float, tone: Float) {
            let x = u * Float(cells), y = v * Float(cells), i = Int(x), j = Int(y)
            var nearest = Float.infinity, second = Float.infinity, tone: Float = 0
            for dy in -1...1 {
                for dx in -1...1 {
                    let p = points[((j + dy + cells) % cells) * cells + (i + dx + cells) % cells]
                    let distance = hypot(Float(i + dx) + p.x - x, Float(j + dy) + p.y - y)
                    if distance < nearest { second = nearest; nearest = distance; tone = p.z } else { second = min(second, distance) }
                }
            }
            return (second - nearest, tone)
        }
    }

    /// `size` x `size` RGBA pixels that repeat without a seam. Red: grass, green: a rock face (rows are height), blue: loose stones. 128 changes nothing;
    /// every channel has that average. The numbers are plain factors, not colours.
    public static func pattern() -> [UInt8] { layers().pattern }

    /// The pattern, and how high the same grass, rock and stones stand (m), for the relief (`SurfaceRelief`).
    static func layers() -> (pattern: [UInt8], heights: [SIMD3<Float>]) {
        let blotch = Lattice(9, 9, seed: 1), clump = Lattice(34, 34, seed: 2), blade = Lattice(170, 110, seed: 3)
        let sway = Lattice(4, 3, seed: 4), sway2 = Lattice(13, 9, seed: 5), chip = Lattice(60, 90, seed: 6), grain = Lattice(230, 230, seed: 7), stain = Lattice(7, 3, seed: 8)
        let stones = Stones(38, seed: 9), boulders = Stones(11, seed: 10)
        let gap = Lattice(9, 7, seed: 12), faces = Stones(8, seed: 13), splinters = Stones(21, seed: 14)
        // Layers of very different thickness: where each one begins (0 ... 1), and its tone.
        var random = DeterministicRandom(seed: 11)
        let thickness = (0..<11).map { _ in 0.25 + 1.5 * Float(pow(random.unit(), 1.5)) }, all = thickness.reduce(0, +)
        var begins: [Float] = [0]
        for t in thickness { begins.append(begins[begins.count - 1] + t / all) }
        let tones = thickness.map { _ in Float(random.unit()) }
        var values = [SIMD3<Float>](repeating: .zero, count: size * size), heights = values
        for row in 0..<size {
            let v = Float(row) / Float(size)
            for column in 0..<size {
                let u = Float(column) / Float(size), fine = grain(u, v)
                // Tufts with dark gaps between them.
                let tuft = clump(u, v) * 0.55 + blade(u, v) * 0.45
                let grass = 0.25 * blotch(u, v) + 0.6 * smoothstep(0.2, 0.75, tuft) + 0.15 * fine
                // Bent layers with a crack under some of them that comes and goes; the rock between is broken into slanted faces.
                let bend = 0.11 * (sway(u, v) - 0.5) + 0.05 * (sway2(u, v) - 0.5) + 0.008 * (chip(u, v) - 0.5)
                let depth = (v + bend) - (v + bend).rounded(.down), layer = max((begins.firstIndex { $0 > depth } ?? tones.count) - 1, 0)
                let rim = min(depth - begins[layer], begins[layer + 1] - depth)
                let crack = smoothstep(0.35, 0.7, gap(u, v)) * smoothstep(0.012, 0.001, rim)
                func wrap(_ x: Float) -> Float { min(max(x - x.rounded(.down), 0), 0.99999) }
                let face = faces(wrap(u + 0.12 * (sway2(u, v) - 0.5)), wrap(v + 1.6 * bend)), splinter = splinters(wrap(u + 0.5 * bend), wrap(v + bend))
                let broken = 0.55 * face.tone + 0.45 * splinter.tone, edge = smoothstep(0.09, 0, face.edge) * 0.5 * gap(v, u)
                let rock = (0.34 * tones[layer] + 0.3 * broken + 0.16 * chip(u, v) + 0.1 * fine + 0.2 * stain(u, v)) * (1 - 0.6 * max(crack, edge))
                // Stones of a hand's width and some big ones, dark between them.
                let small = stones(u, v), big = boulders(u, v), isBig = big.tone > 0.72 && big.edge > 0.1
                let stone = isBig ? (0.6 + 0.4 * (big.tone - 0.72) / 0.28) * (0.55 + 0.45 * smoothstep(0.1, 0.2, big.edge))
                    : (0.35 + 0.5 * small.tone) * (0.4 + 0.6 * smoothstep(0.02, 0.18, small.edge))
                values[row * size + column] = SIMD3(grass, rock, stone + 0.15 * fine)
                // (Every layer and every broken piece sticks out by its own length; the edges are rounded, cracks are deep.)
                let ledges = 0.24 * tones[layer] * smoothstep(0, 0.012, rim) + 0.13 * face.tone * smoothstep(0, 0.2, face.edge) + 0.03 * splinter.tone * smoothstep(0, 0.2, splinter.edge)
                heights[row * size + column] = SIMD3(0.011 * smoothstep(0.2, 0.75, tuft), ledges + 0.05 * chip(u, v) - 0.16 * max(crack, edge),
                                                     isBig ? 0.02 + 0.075 * smoothstep(0.1, 0.5, big.edge) : (0.01 + 0.02 * small.tone) * smoothstep(0, 0.4, small.edge))
            }
        }
        return (neutral(values, contrast: 0.19), heights)
    }

    /// Numbers as pixels: 128 on average in every channel, `contrast` is how far they usually lie from it (1 = the whole range).
    static func neutral(_ values: [SIMD3<Float>], contrast: Float) -> [UInt8] {
        let mean = values.reduce(.zero, +) / Float(values.count)
        let spread = (values.reduce(SIMD3<Float>.zero) { $0 + ($1 - mean) * ($1 - mean) } / Float(values.count)).squareRoot()
        var pixels = [UInt8](repeating: 255, count: values.count * 4)
        for (index, value) in values.enumerated() {
            let even = simd_clamp((value - mean) / spread * contrast, SIMD3(repeating: -0.49), SIMD3(repeating: 0.49)) * 255 + 128.5
            pixels[index * 4] = UInt8(even.x); pixels[index * 4 + 1] = UInt8(even.y); pixels[index * 4 + 2] = UInt8(even.z)
        }
        return pixels
    }
}

/// The material of the finest terrain with `GroundDetail`: a graph of shader nodes as USD text, like `ReflectionGraph`.
public enum GroundGraph {
    public static let materialPath = "/Root/Ground"
    /// The values that the app sets: the ground colours of the tile, its mask, the pattern, how often that repeats, how strong it is, and (only in the
    /// lit form) how much of the colour glows. Then the fog: how thick it is, the metres in which it closes, how much of it the picture of the
    /// tile already has, and its colour (sRGB numbers). Last the fresh snow (`SettlingSnow`): how much, and its colour (sRGB numbers);
    /// and the shadows of the clouds (`CloudShade`).
    public enum Input: String, CaseIterable, Sendable { case base, mask, pattern, flatRepeats, faceRepeats, strength, glow, fog, fogLength, fogBaked, fogColour, snow, snowColour, clouds, shade }

    /// How much lighter or darker than the ground each kind gets at most.
    static let grass: Float = 0.75, rock: Float = 1.15, loose: Float = 0.95

    /// Metres from the eye at which the detail begins to fade, and where it is gone.
    static let fadeStart: Float = 60, fadeEnd: Float = 650

    public static func usda(lit: Bool = false, finish: SurfaceFinish = [], soft: Bool = false) -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        func path(_ i: Input) -> String { "\(materialPath).inputs:\(i.rawValue)" }
        func texture(_ i: Input, at coordinate: String?, wraps: Bool, anisotropy: Int) -> String {
            let mode = wraps ? "repeat" : "clamp_to_edge"
            var inputs = ["asset file -> \(path(i))", "string u_wrap_mode = \"\(mode)\"", "string v_wrap_mode = \"\(mode)\"", "string mip_filter = \"linear\"",
                          "int max_anisotropy = \(anisotropy)"]
            if let coordinate { inputs.append("float2 texcoord -> \(coordinate)") }
            return b.add("ND_RealityKitTexture2D_color4", [("color4f", "out")], inputs) + "out"
        }
        var alpha = ""
        func channels(_ colour: String) -> (r: String, g: String, b: String) {
            let node = b.add("ND_separate4_color4", [("float", "outr"), ("float", "outg"), ("float", "outb"), ("float", "outa")], ["color4f in -> \(colour)"])
            alpha = node + "outa"
            return (node + "outr", node + "outg", node + "outb")
        }
        func pair(_ x: String, _ y: String) -> String { b.add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> \(x)", "float in2 -> \(y)"]) + "out" }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")],
                       ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let u = uv + "outx", v = uv + "outy"
        let position = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""])), height = b.times(position.y, 1 / Float(GroundDetail.faceLength))
        // Whole mountainsides would show how the pattern repeats: it fades with the distance (the tiles lie where they are in the world).
        let eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let away = b.number("ND_magnitude_vector3", ["float3 in -> " + b.vector("ND_combine3_vector3", [
            "float in1 -> " + b.minus(position.x, eye.x), "float in2 -> " + b.minus(position.y, eye.y), "float in3 -> " + b.minus(position.z, eye.z)])])
        let near = b.number("ND_smoothstep_float", ["float in -> \(away)", "float low = \(fadeStart)", "float high = \(fadeEnd)"])
        let strength = b.times(path(.strength), b.plus(b.times(near, -1), 1))

        // (The nodes count the rows of a picture from the other end than the materials without a graph.)
        let place = pair(u, b.plus(b.times(v, -1), 1))
        let mask = channels(texture(.mask, at: place, wraps: false, anisotropy: 1)), sunny = alpha
        // On flat ground the pattern is seen from above, on rock from the side that its face looks at.
        let flat = channels(texture(.pattern, at: pair(b.times(u, path(.flatRepeats)), b.times(v, path(.flatRepeats))), wraps: true, anisotropy: 8))
        let east = channels(texture(.pattern, at: pair(b.times(v, path(.faceRepeats)), height), wraps: true, anisotropy: 4)).g
        let north = channels(texture(.pattern, at: pair(b.times(u, path(.faceRepeats)), height), wraps: true, anisotropy: 4)).g
        let middle: Float = -128.0 / 255
        func change(_ value: String, _ factor: Float) -> String { b.times(b.plus(value, middle), 2 * factor) }
        let kind = b.times(b.plus(mask.r, middle), 2)
        var sum = b.times(b.clamp(kind, 0, 1), change(flat.r, grass))
        sum = b.plus(sum, b.times(b.clamp(b.times(kind, -1), 0, 1), change(flat.b, loose)))
        sum = b.plus(sum, b.times(mask.g, change(east, rock)))
        sum = b.plus(sum, b.times(mask.b, change(north, rock)))
        let light = b.cloudShade(x: position.x, z: position.z, clouds: path(.clouds), shade: path(.shade))
        let factor = b.times(b.clamp(b.plus(b.times(sum, strength), 1), 0.15, 2), light)
        var clear = b.colour("ND_multiply_color3FA", ["color3f in1 -> " + b.colour("ND_convert_color4_color3", ["color4f in -> " + texture(.base, at: place, wraps: false, anisotropy: 8)]),
                                                       "float in2 -> \(factor)"])
        // Ground in the baked shade of a mountain, or turned away from the sun, has little light of the sun that a soft shadow could take (`sunny`).
        let left = lit && soft ? b.plus(b.times(b.times(b.plus(b.times(path(.glow), -1), 1), sunny), -1), 1) : path(.glow)
        var split: (base: String, glow: String)?
        if !finish.isEmpty {
            let grass = b.clamp(kind, 0, 1), loose = b.clamp(b.times(kind, -1), 0, 1)
            let place = SurfaceFinish.Place(kind: .ground, world: position, eye: eye, away: away, grass: grass, loose: loose, rockEast: mask.g, rockNorth: mask.b, open: light, root: materialPath), before = clear
            clear = finish.apply(&b, colour: clear, at: place)
            // (There is no fog and no fresh snow in the lit form, so nothing comes after this.)
            if lit, finish.contains(.snowGlow) { split = SurfaceLight.split(&b, clear, glow: left) { SnowGlow.split(&$0, $1, before: before, glow: left, sunny: soft ? sunny : nil, at: place) } }
        }
        // Fog like on the things that stand on the ground (`SkyConditions.objectHaze`), mixed as sRGB numbers like there. A part of it is in the picture.
        let closed = b.number("ND_exp_float", ["float in -> " + b.times(b.number("ND_divide_float", ["float in1 -> \(away)", "float in2 -> \(path(.fogLength))"]), -1)])
        let wanted = b.clamp(b.times(b.plus(b.times(closed, -1), 1), path(.fog)), 0, 0.95)
        let missing = b.clamp(b.plus(b.times(b.number("ND_divide_float", ["float in1 -> " + b.plus(b.times(wanted, -1), 1), "float in2 -> " + b.plus(b.times(path(.fogBaked), -1), 1)]), -1), 1), 0, 1)
        func power(_ v: String, _ e: Float) -> String { b.vector("ND_power_vector3FA", ["float3 in1 -> \(v)", "float in2 = \(e)"]) }
        let bare = power(b.vector("ND_convert_color3_vector3", ["color3f in -> \(clear)"]), 1 / 2.2)
        // Snow comes in patches that grow together; rock faces keep less of it. The light and shade of the picture stays visible in it.
        func noise(_ scale: Float) -> String {
            b.number("ND_noise3d_float", ["float3 position -> " + b.vector("ND_combine3_vector3", [
                "float in1 -> " + b.times(position.x, scale), "float in2 -> " + b.times(position.y, scale), "float in3 -> " + b.times(position.z, scale)])])
        }
        let patch = b.clamp(b.plus(b.plus(b.times(noise(0.8), 0.3), b.times(noise(0.06), 0.4)), 0.4), 0.05, 0.8)
        let lying = b.minus(b.times(path(.snow), 1.3), b.times(b.plus(mask.g, mask.b), 0.5))
        let cover = b.times(b.number("ND_smoothstep_float", ["float in -> \(lying)", "float low -> \(patch)", "float high -> " + b.plus(patch, 0.4)]), 0.94)
        let relief = b.plus(b.times(b.number("ND_smoothstep_float", ["float in -> " + b.parts(bare).y, "float low = 0.12", "float high = 0.45"]), 0.3), 0.7)
        let snow = b.vector("ND_multiply_vector3FA", ["float3 in1 -> \(path(.snowColour))", "float in2 -> \(relief)"])
        let numbers = b.vector("ND_mix_vector3", ["float3 fg -> \(snow)", "float3 bg -> \(bare)", "float mix -> \(cover)"])
        let foggy = power(b.vector("ND_mix_vector3", ["float3 fg -> \(path(.fogColour))", "float3 bg -> \(numbers)", "float mix -> \(missing)"]), 2.2)
        let colour = b.colour("ND_convert_vector3_color3", ["float3 in -> \(foggy)"])
        let surface: String
        if lit {
            var (base, glow) = split ?? SurfaceLight.split(&b, colour, glow: left)
            // (All that is not `left` is light of the sun: the lamp shines everywhere alike, so what the ground has of it is in the colour.)
            if soft { base = b.colour("ND_multiply_color3FA", ["color3f in1 -> \(base)", "float in2 -> " + b.times(sunny, b.softShade(position, away: away, root: materialPath, on: .ground))]) }
            surface = b.add("ND_realitykit_pbr_surfaceshader", [("token", "out")], ["color3f baseColor -> \(base)", "color3f emissiveColor -> \(glow)", "float roughness = 1",
                                                                                "float metallic = 0", "float specular = 0"]) + "out"
        } else {
            surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")], ["color3f color -> \(colour)", "bool applyPostProcessToneMap = 1"]) + "out"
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
            def Material "Ground"
            {
                asset inputs:base
                asset inputs:mask
                asset inputs:pattern
                float inputs:flatRepeats = 330
                float inputs:faceRepeats = 130
                float inputs:strength = 1
                float inputs:glow = 1
                float inputs:fog = 0
                float inputs:fogLength = 900
                float inputs:fogBaked = 0
                float3 inputs:fogColour = (1, 1, 1)
                float inputs:snow = 0
                float3 inputs:snowColour = (1, 1, 1)
                asset inputs:clouds
                float inputs:shade = 0
        \(SurfaceFinish.declarations(finish))\(ShadowRules.declarations(soft))        token outputs:mtlx:surface.connect = <\(surface)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
