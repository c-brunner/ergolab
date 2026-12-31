// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// What the ground and the road have on top of their colours: `SurfaceNoise`, `SurfaceRelief`, `SurfaceRoughness` and `SnowGlow`, each in a file of its own,
/// put together here as shader nodes. The normals of the ground and the road point at the sun when there are shadows, because the pictures hold the light of the
/// relief already (`PlaygroundScene.groundMaterial`). So real normals would shade them twice: the fine relief changes the colour here instead, by how much
/// more or less it looks towards the sun than the ground under it, and the shine of the sun is added. That works with and without shadows, and the
/// shadows cover it.
public struct SurfaceFinish: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let noise = SurfaceFinish(rawValue: 1), relief = SurfaceFinish(rawValue: 2), roughness = SurfaceFinish(rawValue: 4), snowGlow = SurfaceFinish(rawValue: 8)

    public init(_ features: Set<RenderFeature>) {
        self = []
        if features.contains(.noise) { insert(.noise) }
        if features.contains(.normals) { insert(.relief) }
        if features.contains(.roughness) { insert(.roughness) }
        if features.contains(.snowglow) { insert(.snowGlow) }
    }

    /// The values that the app sets on every material with a finish: the direction to the sun, the colour of its light (linear, black = no sun), how wet it is, how much
    /// snow there is (winter), both 0 ... 1, and what kind of surface it is (`RoadSurface.finishCode`; ground: 0).
    public enum Input: String, CaseIterable, Sendable { case finishSun, finishLight, finishWet, finishSnow, finishKind
        /// For `SnowGlow`: the colours of snow in shade and what the sun adds (sRGB numbers), and the height from which there can be snow (m).
        case finishSnowShade, finishSnowSun, finishSnowFrom
    }

    static func declarations(_ finish: SurfaceFinish) -> String {
        finish.isEmpty ? "" : """
                float3 inputs:finishSun = (0, 1, 0)
                color3f inputs:finishLight = (0, 0, 0)
                float inputs:finishWet = 0
                float inputs:finishSnow = 0
                float inputs:finishKind = 0
                float3 inputs:finishSnowShade = (1, 1, 1)
                float3 inputs:finishSnowSun = (0, 0, 0)
                float inputs:finishSnowFrom = \(SnowGlow.never)

        """ + (finish.contains(.relief) ? SurfaceRelief.declarations : "") + (finish.contains(.roughness) ? SurfaceRoughness.declarations : "")
    }

    /// What the parts know about the place that is drawn: names of node outputs.
    struct Place {
        enum Kind { case ground, road }
        var kind: Kind
        /// The place in the world (m; y up, z south), the eye, and the metres between them.
        var world: (x: String, y: String, z: String), eye: (x: String, y: String, z: String), away: String
        /// Ground only, 0 ... 1: grass, loose stones, rock whose face looks east or west, rock that looks north or south.
        var grass = "", loose = "", rockEast = "", rockNorth = ""
        /// What the shadows of clouds leave of the light (0 ... 1). Road only: the chippings (0 ... 1, 0.5 on average) and the place across its picture (0 ... 1).
        var open = "", grain = "", across = ""
        /// The path of the material, for the inputs.
        var root: String
        func input(_ i: Input) -> String { "\(root).inputs:\(i.rawValue)" }
    }

    /// The colour with everything of this finish on it. `colour`: a linear `color3f`.
    func apply(_ b: inout ReflectionGraph.Builder, colour: String, at place: Place) -> String {
        guard !isEmpty else { return colour }
        var colour = colour
        if contains(.noise) { colour = SurfaceNoise.colour(&b, colour, at: place) }
        let normal = contains(.relief) ? SurfaceRelief.normal(&b, at: place) : nil, rough = contains(.roughness) ? SurfaceRoughness.value(&b, at: place) : nil
        if normal != nil || rough != nil { colour = SurfaceLight.colour(&b, colour, normal: normal, roughness: rough, at: place) }
        if contains(.snowGlow) { colour = SnowGlow.colour(&b, colour, normal: normal, at: place) }
        return colour
    }
}

/// The light of the sun on a surface with a fine relief and a roughness of its own.
enum SurfaceLight {
    /// `normal`: of the fine relief, relative to the ground under it as if that were level (`nil`: smooth; its length is not 1, see `SurfaceRelief`); `roughness`: 0 ... 1 (`nil`: no shine).
    static func colour(_ b: inout ReflectionGraph.Builder, _ colour: String, normal: String?, roughness: String?, at place: SurfaceFinish.Place) -> String {
        let sunVector = place.input(.finishSun), sun = b.parts(sunVector)
        let up = normal.map { b.vector("ND_normalize_vector3", ["float3 in -> \($0)"]) } ?? b.vector("ND_constant_vector3", ["float3 value = (0, 1, 0)"])
        func dot(_ p: String, _ q: String) -> String { b.number("ND_dotproduct_vector3", ["float3 in1 -> \(p)", "float3 in2 -> \(q)"]) }
        var lit = colour
        if let normal {
            // (Under a low sun every bump would be black or white: as if it stood 20 degrees high at least.)
            let level = b.clamp(sun.y, 0.34, 1), change = b.number("ND_divide_float", ["float in1 -> " + b.minus(dot(normal, sunVector), sun.y), "float in2 -> \(level)"])
            lit = b.colour("ND_multiply_color3FA", ["color3f in1 -> \(colour)", "float in2 -> " + b.clamp(b.plus(change, 1), 0.35, 1.6)])
        }
        guard let roughness else { return lit }
        // GGX: spread D, visibility V (Smith; dull surfaces hide their own bumps along the surface, or every road would be white under a low sun), Fresnel share F
        // (Schlick, 4 % straight on). The same as `shine` below, in nodes.
        // (The ground counts as level: a road that climbs in front of the eye is seen a little from above all the same.)
        let sight = b.parts(b.vector("ND_normalize_vector3", ["float3 in -> " + b.vector("ND_combine3_vector3", [
            "float in1 -> " + b.minus(place.eye.x, place.world.x), "float in2 -> " + b.minus(place.eye.y, place.world.y), "float in3 -> " + b.minus(place.eye.z, place.world.z)])]))
        let view = b.vector("ND_normalize_vector3", ["float3 in -> " + b.vector("ND_combine3_vector3", ["float in1 -> \(sight.x)", "float in2 -> " + b.clamp(sight.y, lowestView, 1), "float in3 -> \(sight.z)"])])
        let half = b.vector("ND_normalize_vector3", ["float3 in -> " + b.vector("ND_add_vector3", ["float3 in1 -> \(view)", "float3 in2 -> \(sunVector)"])])
        let nh = b.clamp(dot(up, half), 0, 1), lh = b.clamp(dot(sunVector, half), 0, 1), nl = b.clamp(dot(up, sunVector), 0, 1), nv = b.clamp(dot(up, view), 0.01, 1)
        let r = b.clamp(roughness, 0.08, 1), a = b.times(r, r), aa = b.times(a, a), rest = b.plus(b.times(aa, -1), 1)
        func root(_ x: String) -> String { b.number("ND_sqrt_float", ["float in -> " + b.plus(b.times(b.times(x, x), rest), aa)]) }
        let d = b.plus(b.times(b.times(nh, nh), b.times(rest, -1)), 1)
        let spread = b.number("ND_divide_float", ["float in1 -> \(aa)", "float in2 -> " + b.times(b.times(d, d), .pi)])
        let visible = b.number("ND_divide_float", ["float in1 = 0.5", "float in2 -> " + b.plus(b.times(nl, root(nv)), b.times(nv, root(nl)))])
        func grazing(_ cosine: String) -> String { b.number("ND_power_float", ["float in1 -> " + b.plus(b.times(cosine, -1), 1), "float in2 = 5"]) }
        let fresnel = b.plus(b.times(grazing(lh), 0.96), 0.04)
        let isOpen = SurfaceRoughness.open(&b, at: place)
        var strength = b.times(b.clamp(b.times(b.times(b.times(spread, visible), fresnel), nl), 0, brightest), b.times(isOpen.sun, SurfaceRoughness.path(.finishShine, place)))
        if !place.open.isEmpty { strength = b.times(strength, place.open) }
        // (Slopes seen from below or along are no level ground.)
        var seen: String?
        if place.kind == .ground { seen = b.number("ND_smoothstep_float", ["float in -> \(sight.y)", "float low = 0.01", "float high = 0.07"]) }
        if let seen { strength = b.times(strength, seen) }
        // What is wet and smooth shows the sky, the more the flatter it is seen (Schlick again, weaker on rough surfaces).
        // (Less than that: a part of the sky stands behind trees and houses, and the road stays darker than the sky.)
        let gloss = b.number("ND_smoothstep_float", ["float in -> " + b.plus(b.times(r, -1), 1), "float low = 0.25", "float high = 0.65"])
        var share = b.times(b.times(b.plus(b.times(b.times(grazing(nv), b.plus(b.times(r, -1), 0.96)), 1), 0.04), b.times(gloss, skyShare)), isOpen.sky)
        if let seen { share = b.times(share, seen) }
        lit = b.colour("ND_mix_color3", ["color3f fg -> \(SurfaceRoughness.path(.finishSky, place))", "color3f bg -> \(lit)", "float mix -> " + b.clamp(share, 0, 1)])
        // (Half of the colour of a low sun: with all of it dark asphalt looks like copper.)
        let light = place.input(.finishLight), grey = b.parts(b.vector("ND_convert_color3_vector3", ["color3f in -> \(light)"])).y
        let pale = b.colour("ND_mix_color3", ["color3f fg -> " + b.colour("ND_combine3_color3", ["float in1 -> \(grey)", "float in2 -> \(grey)", "float in3 -> \(grey)"]), "color3f bg -> \(light)", "float mix = 0.5"])
        let shine = b.colour("ND_multiply_color3FA", ["color3f in1 -> \(pale)", "float in2 -> \(strength)"])
        b.shine = shine
        return b.colour("ND_add_color3", ["color3f in1 -> \(lit)", "color3f in2 -> \(shine)"])
    }

    /// The flattest view that counts (the sine of its angle), and the most that the sun is thrown back.
    static let lowestView: Float = 0.03, brightest: Float = 1.5
    /// How much of the sky a wet surface shows of what a free one would.
    static let skyShare: Float = 0.42

    /// The share of the sun that a level surface throws into the eye. `sun`, `view`: towards the sun and the eye, unit vectors.
    static func shine(sun: SIMD3<Float>, view sight: SIMD3<Float>, roughness: Float) -> Float {
        let view = simd_normalize(SIMD3(sight.x, max(sight.y, lowestView), sight.z)), half = simd_normalize(view + sun)
        let nh = max(half.y, 0), lh = max(simd_dot(sun, half), 0), nl = max(sun.y, 0), nv = max(view.y, 0.01), r = min(max(roughness, 0.08), 1), aa = r * r * r * r
        let d = nh * nh * (aa - 1) + 1, spread = aa / (.pi * d * d)
        let visible = 0.5 / (nl * (nv * nv * (1 - aa) + aa).squareRoot() + nv * (nl * nl * (1 - aa) + aa).squareRoot())
        return min(spread * visible * (0.04 + 0.96 * pow(1 - lh, 5)) * nl, brightest)
    }

    /// The colours of a lit material: `base` for the sun and what glows by itself (`glow`: its share). A shadow takes only the sun away, so the shine belongs to that
    /// part alone, or it would show in the shade. `snow`: how the rest is shared where there may be snow (`SnowGlow.split`; else evenly).
    static func split(_ b: inout ReflectionGraph.Builder, _ colour: String, glow: String,
                      snow: ((inout ReflectionGraph.Builder, String) -> (sun: String, glow: String))? = nil) -> (base: String, glow: String) {
        func times(_ c: String, _ f: String) -> String { b.colour("ND_multiply_color3FA", ["color3f in1 -> \(c)", "float in2 -> \(f)"]) }
        guard let shine = b.shine else {
            if let snow { let parts = snow(&b, colour); return (parts.sun, parts.glow) }
            return (colour, times(colour, glow))
        }
        let plain = b.colour("ND_max_color3FA", ["color3f in1 -> " + b.colour("ND_subtract_color3", ["color3f in1 -> \(colour)", "color3f in2 -> \(shine)"]), "float in2 = 0"])
        // (The sun lights only a part of the brightness: the shine is made larger by as much.)
        let more = b.clamp(b.number("ND_divide_float", ["float in1 = 1", "float in2 -> " + b.clamp(b.plus(b.times(glow, -1), 1), 0.05, 1)]), 1, 5), strong = times(shine, more)
        let parts = snow?(&b, plain) ?? (sun: plain, glow: times(plain, glow))
        return (b.colour("ND_add_color3", ["color3f in1 -> \(parts.sun)", "color3f in2 -> \(strong)"]), parts.glow)
    }
}

extension RoadSurface {
    /// The surface as a number for the shader nodes (`SurfaceFinish.Input.finishKind`): 1 for the first one of the list, 0 is the ground beside it.
    public var finishCode: Float { Float((Self.allCases.firstIndex(of: self) ?? 0) + 1) }
}
