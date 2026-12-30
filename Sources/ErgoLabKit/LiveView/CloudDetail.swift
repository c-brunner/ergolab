// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The clouds: a repeating pattern of round lobes, laid on a flat layer overhead and cut off at a limit that follows the cloud cover. The same rules
/// exist twice: here for the picture of the sky (`SkyBaker`, for the mirror in the water) and in `CloudGraph` for every pixel of the screen.
public enum CloudDetail {
    public static let size = 512
    /// How flat the layer lies: `scale / (height + lift)` is how far away the line of sight meets it.
    static let scale: Float = 2.6, lift: Float = 0.24
    /// Lengths of the pattern in the layer: big shapes, smaller ones (turned, so that no repeat lines up), and the lobes at the edges.
    static let large: Float = 10, middle: Float = 4.3, small: Float = 2.3
    static let largeShare: Float = 0.56, middleShare: Float = 0.27, smallShare: Float = 0.17
    static let place = SIMD2<Float>(0.3, 0.1), turn = SIMD2<Float>(0.8, 0.6)
    /// Width of the soft edge.
    static let edge: Float = 0.055
    /// Where the shade is looked up: this far towards the sun, and this much higher in the sky (what lies above a place on the picture shades it).
    static let towardSun: Float = 0.45, above: Float = 0.05
    static let sunShade: Float = 0.75, aboveShade: Float = 1.77, thickShade: Float = 0.62, lobeLight: Float = 1.1, brightness: Float = 0.75, darkest: Float = 0.1
    static let thickFrom: Float = 0.03, thickTo: Float = 0.26
    /// On the screen the sunny side is drawn brighter than white in the picture, which the tone mapping would turn grey.
    static let shine: Float = 1.16
    /// The clouds begin at the horizon and are complete at this height (sine of the elevation).
    static let horizon: Float = 0.12

    /// `size` x `size` RGBA pixels that repeat without a seam: big shapes in red, small round lobes in green.
    public static let pattern: [UInt8] = {
        typealias Lattice = GroundDetail.Lattice
        let broad = Lattice(5, 5, seed: 71), second = Lattice(9, 9, seed: 72), grain = Lattice(90, 90, seed: 79)
        let puffs = Lobes(12, seed: 73), fine = Lobes(24, seed: 74), lobes = Lobes(10, seed: 76), more = Lobes(21, seed: 77), tiny = Lobes(43, seed: 78)
        var values = [SIMD3<Float>](repeating: .zero, count: size * size)
        for row in 0..<size {
            let v = Float(row) / Float(size)
            for column in 0..<size {
                let u = Float(column) / Float(size)
                let shape = 0.52 * broad(u, v) + 0.28 * second(u, v) + 0.13 * puffs(u, v) + 0.07 * fine(u, v)
                let lobe = 0.45 * lobes(u, v) + 0.3 * more(u, v) + 0.17 * tiny(u, v) + 0.08 * grain(u, v)
                values[row * size + column] = SIMD3(shape, lobe, lobe)
            }
        }
        return GroundDetail.neutral(values, contrast: 0.2)
    }()

    /// Round bumps: 1 at scattered points, 0 far from all of them.
    private struct Lobes {
        let cells: Int, points: [SIMD2<Float>]
        init(_ cells: Int, seed: UInt64) {
            var random = DeterministicRandom(seed: seed)
            self.cells = cells
            points = (0..<cells * cells).map { _ in SIMD2(Float(random.unit()), Float(random.unit())) }
        }
        func callAsFunction(_ u: Float, _ v: Float) -> Float {
            let x = u * Float(cells), y = v * Float(cells), i = Int(x), j = Int(y)
            var nearest: Float = 1
            for dy in -1...1 {
                for dx in -1...1 {
                    let p = points[((j + dy + cells) % cells) * cells + (i + dx + cells) % cells]
                    nearest = min(nearest, simd_length(SIMD2(Float(i + dx) + p.x - x, Float(j + dy) + p.y - y)))
                }
            }
            return 1 - nearest
        }
    }

    /// The pattern at a place (1 = its whole length), read like the graphics chip does.
    private static func read(_ channel: Int, _ at: SIMD2<Float>) -> Float {
        let x = at * Float(size) - 0.5, low = x.rounded(.down), f = x - low, mask = size - 1
        let i = Int(low.x) & mask, j = Int(low.y) & mask, k = (i + 1) & mask, l = (j + 1) & mask
        return pattern.withUnsafeBufferPointer { p in
            func pixel(_ x: Int, _ y: Int) -> Float { Float(p[(y * size + x) * 4 + channel]) }
            let top = pixel(i, j) * (1 - f.x) + pixel(k, j) * f.x, bottom = pixel(i, l) * (1 - f.x) + pixel(k, l) * f.x
            return (top * (1 - f.y) + bottom * f.y) / 255
        }
    }

    /// Where a line of sight meets the layer.
    static func layer(_ direction: SIMD3<Float>, higher: Float = 0) -> SIMD2<Float> {
        SIMD2(direction.x, direction.z) * (scale / (max(direction.y, 0) + higher + lift))
    }
    static func big(_ at: SIMD2<Float>) -> Float { read(0, at / large + place) }
    static func lobe(_ at: SIMD2<Float>) -> Float { read(1, at / small) }
    /// How much cloud there is at a place, before the limit (0 ... 1).
    static func value(_ at: SIMD2<Float>) -> Float {
        let turned = SIMD2(at.x * turn.x + at.y * turn.y, at.y * turn.x - at.x * turn.y)
        return big(at) * largeShare + read(0, turned / middle) * middleShare + lobe(at) * smallShare
    }

    /// The values that the pattern gives, in order.
    private static let distribution: [Float] = (0..<20_000).map { value(SIMD2(Float($0 % 141), Float($0 / 141)) * 0.443) }.sorted()
    /// The value below which this share of the sky lies.
    static func quantile(_ share: Double) -> Float { distribution[min(max(Int(share * Double(distribution.count)), 0), distribution.count - 1)] }

    /// The limit above which there is cloud. A closed cover has no gap at all.
    static func limit(cover: Double) -> Float {
        cover >= 0.999 ? distribution[0] - edge : quantile(1 - pow(min(max(cover, 0), 1), 1.5)) - edge / 2
    }
}

/// Colours and light of the clouds for a sky. Colours are sRGB numbers and are mixed as such.
public struct CloudLook: Sendable, Equatable {
    /// Where cloud begins, and where it begins to be thick (see `CloudDetail`).
    public var limit: Float, thick: Float
    /// In the sun, in the shade, and the shine around the sun.
    public var lit: SIMD3<Float>, shade: SIMD3<Float>, rim: SIMD3<Float>
    public var sun: SIMD3<Float>

    public init(environment env: LiveEnvironment) {
        let sky = env.sky, colours = SkyBaker.colours(sunElevation: env.sunElevation, sky: sky), glow = SunLight.color(elevation: env.sunElevation)
        limit = CloudDetail.limit(cover: sky.cloudCover)
        thick = max(limit, CloudDetail.quantile(0.6))
        // Lit by the sun (white at midday, orange low down), the shade bluish grey; dark at night and under a closed cover.
        let day = smoothstep(-8, 12, Float(env.sunElevation)), dimmed = 1 - 0.3 * sky.greyness
        let grey: Float = env.season == .winter ? 0.12 : 0
        func finished(_ c: SIMD3<Float>) -> SIMD3<Float> { mix(c, SIMD3(repeating: (c.x + c.y + c.z) / 3), grey) }
        // (Long after sunset only the moon is on them: no trace of orange.)
        let night = smoothstep(4, 11, Float(-env.sunElevation))
        lit = finished(mix(mix(glow, SIMD3(repeating: 1), 0.35) * (0.22 + 0.78 * day), SIMD3(0.17, 0.19, 0.25), night) * dimmed)
        // (Hardly any of the blue of the sky: blue shade looks like a hole in the cloud.)
        let around = mix(colours.zenith, colours.horizon, 0.5), even = SIMD3<Float>(repeating: (around.x + around.y + around.z) / 3)
        shade = finished((mix(around, even, 0.65) * 0.8 + SIMD3(repeating: 0.05 * day)) * dimmed)
        // (A closed cover lets the light through everywhere: little contrast.)
        shade = mix(shade, lit, 0.8 * sky.greyness)
        rim = env.sunElevation > -6 ? finished(glow * (0.5 * (1 - 0.7 * Float(sky.fog)) * SunLight.strength(elevation: env.sunElevation + 6))) : .zero
        sun = env.sunDirection
    }

    /// The direction in which the shade is looked up in the cloud layer.
    static func offset(sun: SIMD3<Float>) -> SIMD2<Float> {
        SIMD2(sun.x, sun.z) / max((sun.x * sun.x + sun.z * sun.z).squareRoot(), 1e-3) * CloudDetail.towardSun
    }

    /// Colour and thickness (0 ... 1) of the cloud in a direction.
    public func cloud(_ direction: SIMD3<Float>) -> (colour: SIMD3<Float>, alpha: Float) {
        typealias D = CloudDetail
        guard direction.y > 0 else { return (mix(shade, lit, 0.6), 0) }
        let at = D.layer(direction), value = D.value(at), alpha = smoothstep(limit, limit + D.edge, value) * smoothstep(0, D.horizon, direction.y)
        // (Where there is none the colour stays that of a cloud, so that smoothing at the edges does not darken.)
        guard alpha > 0.004 else { return (mix(shade, lit, 0.6), 0) }
        let own = D.big(at), sunward = D.big(at + Self.offset(sun: sun)) - own, over = D.big(D.layer(direction, higher: D.above)) - own
        let light = D.brightness - D.sunShade * sunward - D.aboveShade * over - D.thickShade * smoothstep(thick + D.thickFrom, thick + D.thickTo, value)
            + D.lobeLight * (D.lobe(at) - 0.5)
        let away = 2 * (1 - simd_dot(direction, sun)), glow = 0.55 * exp(-away / 0.2025) + 0.25 * exp(-away / 1.21)
        let colour = mix(shade, lit, min(max(light, D.darkest), 1)) + rim * (glow * (1 - alpha * 0.5))
        return (simd_clamp(colour, .zero, SIMD3(repeating: 1)), alpha)
    }
}

/// The material of the cloud dome: `CloudLook.cloud` as a graph of shader nodes, written as USD text like `ReflectionGraph`.
public enum CloudGraph {
    public static let materialPath = "/Root/Clouds"
    /// The values that the app sets: the pattern, the numbers of `CloudLook` (the sun as seen from the dome, which turns) and how much lightning
    /// there is on the clouds.
    public enum Input: String, CaseIterable, Sendable {
        case pattern, limit, thick, lit, shade, rim, sun, flash
        var type: String {
            switch self {
            case .pattern: return "asset"
            case .lit, .shade, .rim, .sun: return "float3"
            default: return "float"
            }
        }
    }
    static let flashColour = SIMD3<Float>(0.9, 0.94, 1)

    public static func usda() -> String {
        typealias D = CloudDetail
        var b = ReflectionGraph.Builder(root: materialPath)
        func path(_ i: Input) -> String { "\(materialPath).inputs:\(i.rawValue)" }
        /// Red and green of the pattern at a place in the layer.
        func read(_ x: String, _ y: String) -> (String, String) {
            let texture = b.add("ND_RealityKitTexture2D_color4", [("color4f", "out")], [
                "asset file -> \(path(.pattern))", "string u_wrap_mode = \"repeat\"", "string v_wrap_mode = \"repeat\"", "string mip_filter = \"linear\"", "int max_anisotropy = 4",
                "float2 texcoord -> " + b.add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> \(x)", "float in2 -> \(y)"]) + "out"]) + "out"
            let parts = b.add("ND_separate4_color4", [("float", "outr"), ("float", "outg"), ("float", "outb"), ("float", "outa")], ["color4f in -> \(texture)"])
            return (parts + "outr", parts + "outg")
        }
        func big(_ x: String, _ y: String) -> String { read(b.plus(b.times(x, 1 / D.large), D.place.x), b.plus(b.times(y, 1 / D.large), D.place.y)).0 }
        func step(_ value: String, _ low: String, _ high: String) -> String { b.number("ND_smoothstep_float", ["float in -> \(value)", "float low -> \(low)", "float high -> \(high)"]) }
        func mixed(_ from: String, _ to: String, _ share: String) -> String { b.vector("ND_mix_vector3", ["float3 fg -> \(to)", "float3 bg -> \(from)", "float mix -> \(share)"]) }

        let direction = b.vector("ND_normalize_vector3", ["float3 in -> " + b.vector("ND_position_vector3", ["string space = \"object\""])])
        let d = b.parts(direction), height = b.clamp(d.y, 0, 1)
        func layer(_ higher: Float) -> (x: String, y: String) {
            let far = b.number("ND_divide_float", ["float in1 = \(D.scale)", "float in2 -> " + b.plus(height, higher + D.lift)])
            return (b.times(d.x, far), b.times(d.z, far))
        }
        let at = layer(0), own = big(at.x, at.y)
        let turnedX = b.plus(b.times(at.x, D.turn.x / D.middle), b.times(at.y, D.turn.y / D.middle)), turnedY = b.plus(b.times(at.y, D.turn.x / D.middle), b.times(at.x, -D.turn.y / D.middle))
        let lobe = read(b.times(at.x, 1 / D.small), b.times(at.y, 1 / D.small)).1
        let value = b.plus(b.plus(b.times(own, D.largeShare), b.times(read(turnedX, turnedY).0, D.middleShare)), b.times(lobe, D.smallShare))
        let alpha = b.times(step(value, path(.limit), b.plus(path(.limit), D.edge)),
                            b.number("ND_smoothstep_float", ["float in -> \(height)", "float low = 0", "float high = \(D.horizon)"]))

        let sun = b.parts(path(.sun))
        let flat = b.number("ND_sqrt_float", ["float in -> " + b.plus(b.plus(b.times(sun.x, sun.x), b.times(sun.z, sun.z)), 1e-6)])
        let reach = b.number("ND_divide_float", ["float in1 = \(D.towardSun)", "float in2 -> \(flat)"])
        let sunward = b.minus(big(b.plus(at.x, b.times(sun.x, reach)), b.plus(at.y, b.times(sun.z, reach))), own)
        let higher = layer(D.above), over = b.minus(big(higher.x, higher.y), own)
        let deep = step(value, b.plus(path(.thick), D.thickFrom), b.plus(path(.thick), D.thickTo))
        let light = b.clamp(b.plus(b.plus(b.plus(b.times(sunward, -D.sunShade), b.times(over, -D.aboveShade)), b.plus(b.times(deep, -D.thickShade), b.times(lobe, D.lobeLight))),
                                   D.brightness - D.lobeLight * 0.5), D.darkest, 1)
        let facing = b.plus(b.plus(b.times(d.x, sun.x), b.times(d.y, sun.y)), b.times(d.z, sun.z)), away = b.plus(b.times(facing, -2), 2)
        func falloff(_ width: Float) -> String { b.number("ND_exp_float", ["float in -> " + b.times(away, -1 / width)]) }
        let glow = b.times(b.plus(b.times(falloff(0.2025), 0.55), b.times(falloff(1.21), 0.25)), b.plus(b.times(alpha, -0.5), 1))
        let shining = b.vector("ND_add_vector3", ["float3 in1 -> " + mixed(path(.shade), b.vector("ND_multiply_vector3FA", ["float3 in1 -> \(path(.lit))", "float in2 = \(D.shine)"]), light),
                                                  "float3 in2 -> " + b.vector("ND_multiply_vector3FA", ["float3 in1 -> \(path(.rim))", "float in2 -> \(glow)"])])
        let bright = b.vector("ND_constant_vector3", ["float3 value = (\(flashColour.x), \(flashColour.y), \(flashColour.z))"])
        let whole = b.vector("ND_clamp_vector3FA", ["float3 in -> " + mixed(shining, bright, path(.flash)), "float low = 0", "float high = \(D.shine)"])
        // The colours are mixed as sRGB numbers; the material wants amounts of light.
        let parts = b.parts(whole)
        func linear(_ x: String) -> String { b.number("ND_power_float", ["float in1 -> \(x)", "float in2 = 2.2"]) }
        let colour = b.colour("ND_combine3_color3", ["float in1 -> " + linear(parts.x), "float in2 -> " + linear(parts.y), "float in3 -> " + linear(parts.z)])
        let surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")], ["color3f color -> \(colour)", "float opacity -> \(alpha)", "bool applyPostProcessToneMap = 1"]) + "out"
        let inputs = Input.allCases.map { input in
            "        \(input.type) inputs:\(input.rawValue)" + (input.type == "asset" ? "" : input.type == "float" ? " = 0" : " = (0, 1, 0)")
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
            def Material "Clouds"
            {
        \(inputs.joined(separator: "\n"))
                token outputs:mtlx:surface.connect = <\(surface)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
