// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Light that goes into the snow and comes out again (subsurface scattering), as a rule for its colour, not as a calculation of the ways of the light:
/// shade is blue, the border between light and shade is lifted a little and warm, soft drifts are warm where they look towards the sun and blue behind, and against a
/// low sun the light comes through their crests. Only as strong as the sun shines: under a closed cloud cover, in fog and at night the snow stays as it is.
///
/// Nothing tells the shader how the ground lies towards the sun (the relief is baked into its picture). But the colours of snow in shade and in the sun are known
/// (`levels`), so the brightness says how much sun there is, and the colour at that brightness whether it is snow at all: rock and scree are warmer.
public enum SnowGlow {
    /// Snow in the ground picture (sRGB numbers): what it has in full shade, and what the sun adds where it falls straight on it. The same light as in `GroundBaker`.
    public static func levels(_ environment: LiveEnvironment) -> (shade: SIMD3<Float>, sun: SIMD3<Float>) {
        let elevation = environment.sunElevation, visible = environment.sky.sunVisibility, white = rgb(240, 244, 250)
        let shade = SIMD3<Float>(0.84, 0.92, 1) * (SunLight.ambient(elevation: elevation) * (1 + 0.25 * (1 - visible)))
        let sun = SunLight.color(elevation: elevation) * (SunLight.strength(elevation: elevation) * visible * 0.85), floor = SunLight.shadeFloor(elevation: elevation)
        let inShade = SunLight.lifted(white * shade, floor: floor)
        return (inShade, SunLight.lifted(white * (shade + sun), floor: floor) - inShade)
    }

    /// The height (m) from which there can be snow: some lies on ledges well below the snow line.
    public static func lowest(_ environment: LiveEnvironment) -> Float { Float(environment.snowLine) - 650 }
    /// That height in a material that nobody has told: no snow anywhere.
    static let never: Float = 100_000

    /// Whether it does anything at all: without the sun the materials are made without it, so that it costs nothing then.
    public static func shows(_ environment: LiveEnvironment) -> Bool {
        SunLight.linear(SunLight.strength(elevation: environment.sunElevation) * environment.sky.sunVisibility) > shining.0
    }
    /// The red of the light of the sun (linear) from which it begins and is all there. A closed cloud cover leaves 0.03.
    static let shining: (Float, Float) = (0.035, 0.3)

    /// The drifts are waves across the ground: metres from crest to crest, the way they run (east, south), and how steep they are. Waves and not a noise, because
    /// noises are dear for every pixel. No two lengths fit together, and a wide slow wave bends them, so no pattern shows.
    static let drifts: [(length: Float, way: SIMD2<Float>, slope: Float)] = [(17.3, SIMD2(0.8, 0.6), 0.09), (11.9, SIMD2(-0.38, 0.925), 0.09), (6.7, SIMD2(0.99, -0.14), 0.065),
                                                                            (4.1, SIMD2(0.55, 0.835), 0.045)]
    /// Metres from the eye at which the drifts and all the rest begin to fade and are gone (the coarse terrain far away has none of it).
    static let driftFade: (Float, Float) = (40, 260), fade: (Float, Float) = (200, 1100)
    /// What shade does to the colour (linear): bluer, and a little lighter than before.
    static let shade = SIMD3<Float>(0.92, 1.02, 1.15)
    /// The same for the shadows of things, which the sun draws: as light as before.
    static let castShade = SIMD3<Float>(0.93, 1.01, 1.12)

    private static func driftSlope(_ b: inout ReflectionGraph.Builder, at place: SurfaceFinish.Place) -> (x: String, z: String) {
        func wave(_ length: Float, _ way: SIMD2<Float>) -> String { b.times(b.plus(b.times(place.world.x, way.x), b.times(place.world.z, way.y)), 2 * .pi / length) }
        func sine(_ v: String) -> String { b.number("ND_sin_float", ["float in -> \(v)"]) }
        let bend = b.plus(b.times(sine(wave(61, SIMD2(0.6, -0.8))), 2.1), b.times(sine(wave(43, SIMD2(0.97, 0.24))), 1.7))
        var x = "", z = ""
        for (n, drift) in drifts.enumerated() {
            let slope = sine(b.plus(wave(drift.length, drift.way), n % 2 == 0 ? bend : b.times(bend, -0.7)))
            let east = b.times(slope, drift.way.x * drift.slope), south = b.times(slope, drift.way.y * drift.slope)
            (x, z) = x.isEmpty ? (east, south) : (b.plus(x, east), b.plus(z, south))
        }
        return (x, z)
    }

    static func colour(_ b: inout ReflectionGraph.Builder, _ colour: String, normal: String?, at place: SurfaceFinish.Place) -> String {
        let snow = amount(&b, colour, at: place), sun = b.parts(place.input(.finishSun))
        let share = b.times(snow.amount, not(&b, step(&b, place.away, fade.0, fade.1)))
        // How much of the sun that level ground gets falls on this place: 0 shade, 1 full sun.
        let full = b.number("ND_max_float", ["float in1 -> " + b.times(sun.y, 0.6), "float in2 = 0.1"])
        let lit = b.number("ND_smoothstep_float", ["float in -> \(snow.sunny)", "float low = 0.03", "float high -> \(full)"]), dark = not(&b, lit)

        // Drifts: lighter towards the sun, darker behind, nothing on average; as in `SurfaceLight` the sun stands 20 degrees high at least.
        let (x, z) = driftSlope(&b, at: place)
        let level = b.clamp(sun.y, 0.34, 1)
        func towards(_ x: String, _ z: String) -> String { b.number("ND_divide_float", ["float in1 -> " + b.plus(b.times(x, sun.x), b.times(z, sun.z)), "float in2 -> \(level)"]) }
        let near = not(&b, step(&b, place.away, driftFade.0, driftFade.1))
        let drift = b.clamp(b.times(towards(x, z), near), -0.6, 0.6)
        // (The fine relief has changed the brightness already: it only takes part in the colour.)
        var facing = drift
        if let normal { let n = b.parts(normal); facing = b.clamp(b.plus(drift, b.times(towards(n.x, n.z), b.times(near, 0.5))), -0.6, 0.6) }
        let sunnyDrift = b.times(facing, b.plus(b.times(lit, 0.8), 0.2)), bright = b.times(drift, b.plus(b.times(lit, 0.24), 0.06))

        // The border of a shadow: lighter and warmer.
        let border = b.times(b.times(lit, dark), 4)
        let light = b.plus(b.plus(bright, b.times(border, 0.12)), 1)
        func channel(_ inShade: Float, _ inDrift: Float, _ atBorder: Float) -> String {
            b.times(light, b.plus(b.plus(b.plus(b.times(dark, inShade - 1), b.times(sunnyDrift, inDrift)), b.times(border, atBorder)), 1))
        }
        let factor = b.vector("ND_combine3_vector3", ["float in1 -> " + channel(shade.x, 0.1, 0.03), "float in2 -> " + channel(shade.y, 0, 0), "float in3 -> " + channel(shade.z, -0.16, -0.03)])
        var soft = b.vector("ND_multiply_vector3", ["float3 in1 -> " + b.vector("ND_convert_color3_vector3", ["color3f in -> \(colour)"]), "float3 in2 -> \(factor)"])

        // Against a low sun: light that goes on in its direction, most of all through the crests that turn their backs to it.
        let ray = b.vector("ND_normalize_vector3", ["float3 in -> " + b.vector("ND_combine3_vector3", [
            "float in1 -> " + b.minus(place.world.x, place.eye.x), "float in2 -> " + b.minus(place.world.y, place.eye.y), "float in3 -> " + b.minus(place.world.z, place.eye.z)])])
        let along = b.clamp(b.number("ND_dotproduct_vector3", ["float3 in1 -> \(ray)", "float3 in2 -> \(place.input(.finishSun))"]), 0, 1)
        let against = b.times(b.number("ND_power_float", ["float in1 -> \(along)", "float in2 = 6"]), not(&b, step(&b, sun.y, 0.25, 0.65)))
        // (Seen against the sun, snow turns its darker side to the eye: a little sun on it is enough, but in full shade there is none.)
        let through = b.times(b.times(against, b.clamp(b.times(lit, 2.5), 0, 1)), b.plus(b.times(b.clamp(b.times(facing, -1), 0, 0.6), 0.9), 0.14))
        soft = b.vector("ND_add_vector3", ["float3 in1 -> \(soft)", "float3 in2 -> " + b.vector("ND_multiply_vector3FA", [
            "float3 in1 -> " + b.vector("ND_convert_color3_vector3", ["color3f in -> \(place.input(.finishLight))"]), "float in2 -> \(through)"])])
        return b.colour("ND_mix_color3", ["color3f fg -> " + b.colour("ND_convert_vector3_color3", ["float3 in -> \(soft)"]), "color3f bg -> \(colour)", "float mix -> \(share)"])
    }

    /// With shadows of the sun: the colour that the sun lights and the one that glows by itself (by the share `glow`), so that both together are `colour` as before,
    /// and what is left in a shadow is blue on snow. `before`: the colour before the finish, which says where the snow is. `sunny`: how much sun the place has at all
    /// (ground with soft shadows): where a mountain has taken it already, nothing is left for a shadow to colour.
    static func split(_ b: inout ReflectionGraph.Builder, _ colour: String, before: String, glow: String, sunny: String? = nil, at place: SurfaceFinish.Place) -> (sun: String, glow: String) {
        var share = b.times(amount(&b, before, at: place).amount, not(&b, step(&b, place.away, fade.0, fade.1)))
        if let sunny { share = b.times(share, sunny) }
        func tinted(_ factors: [String]) -> String {
            b.colour("ND_multiply_color3", ["color3f in1 -> \(colour)", "color3f in2 -> " + b.colour("ND_combine3_color3", zip(1..., factors).map { "float in\($0) -> \($1)" })])
        }
        let left = (0..<3).map { b.times(glow, b.plus(b.times(share, castShade[$0] - 1), 1)) }, sun = b.clamp(b.plus(b.times(glow, -1), 1), 0.05, 1)
        return (tinted(left.map { b.clamp(b.number("ND_divide_float", ["float in1 -> " + b.plus(b.times($0, -1), 1), "float in2 -> \(sun)"]), 0, 2) }), tinted(left))
    }

    /// How much of the light rule a place gets (snow, and the sun shines), and how much sun falls on it (1: straight on).
    private static func amount(_ b: inout ReflectionGraph.Builder, _ colour: String, at place: SurfaceFinish.Place) -> (amount: String, sunny: String) {
        func numbers(_ colour: String) -> (x: String, y: String, z: String) {
            b.parts(b.vector("ND_power_vector3FA", ["float3 in1 -> " + b.vector("ND_convert_color3_vector3", ["color3f in -> \(colour)"]), "float in2 = \(Float(1 / 2.2))"]))
        }
        func quotient(_ p: String, _ q: String) -> String { b.number("ND_divide_float", ["float in1 -> \(p)", "float in2 -> " + b.number("ND_max_float", ["float in1 -> \(q)", "float in2 = 0.001"])]) }
        let here = numbers(colour), height = step(&b, place.world.y, place.input(.finishSnowFrom), 200)
        // (The strength of the sun is the red of its light.)
        let light = b.parts(b.vector("ND_convert_color3_vector3", ["color3f in -> \(place.input(.finishLight))"])).x
        let shines = b.times(step(&b, light, shining.0, shining.1), height)
        switch place.kind {
        case .ground:
            let shade = b.parts(place.input(.finishSnowShade)), sun = b.parts(place.input(.finishSnowSun))
            let sunny = b.clamp(quotient(b.minus(here.y, shade.y), sun.y), 0, 1)
            // Warmer than snow is at this brightness: rock 1.19 times, scree 1.18, winter grass 1.4. Lakes are far bluer.
            let warm = quotient(b.times(here.x, b.plus(shade.z, b.times(sun.z, sunny))), b.times(here.z, b.plus(shade.x, b.times(sun.x, sunny))))
            let white = b.times(b.times(not(&b, step(&b, warm, 1.08, 1.15)), step(&b, warm, 0.75, 0.88)), step(&b, quotient(here.y, shade.y), 0.72, 0.9))
            // The mask of the detail knows grass, stones and rock, and hardly any of them where snow lies.
            let bare = b.plus(b.plus(place.grass, place.loose), b.plus(place.rockEast, place.rockNorth))
            return (b.times(b.times(white, not(&b, step(&b, bare, 0.15, 0.5))), shines), sunny)
        case .road:
            // The picture of a road has no light and shade, only the brightness of the hour. Its snow is bluish, its white lines are not.
            let light = b.number("ND_power_float", ["float in1 -> " + b.number("ND_max_float", ["float in1 -> \(place.root).inputs:\(RoadGraph.Input.light.rawValue)", "float in2 = 0.001"]), "float in2 = \(Float(1 / 2.2))"])
            let white = b.times(step(&b, quotient(here.z, here.x), 1.0, 1.05), step(&b, quotient(here.y, light), 0.55, 0.85))
            return (b.times(white, shines), b.number("ND_constant_float", ["float value = 1"]))
        }
    }

    private static func step(_ b: inout ReflectionGraph.Builder, _ v: String, _ low: Float, _ high: Float) -> String {
        b.number("ND_smoothstep_float", ["float in -> \(v)", "float low = \(low)", "float high = \(high)"])
    }
    /// 0 at the height `low`, 1 `wide` above it.
    private static func step(_ b: inout ReflectionGraph.Builder, _ v: String, _ low: String, _ wide: Float) -> String { b.clamp(b.times(b.minus(v, low), 1 / wide), 0, 1) }
    private static func not(_ b: inout ReflectionGraph.Builder, _ v: String) -> String { b.plus(b.times(v, -1), 1) }
}
