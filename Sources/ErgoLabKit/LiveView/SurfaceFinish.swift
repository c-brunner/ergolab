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

        """ + (finish.contains(.relief) ? SurfaceRelief.declarations : "")
    }

    /// What the parts know about the place that is drawn: names of node outputs.
    struct Place {
        enum Kind { case ground, road }
        var kind: Kind
        /// The place in the world (m; y up, z south), the eye, and the metres between them.
        var world: (x: String, y: String, z: String), eye: (x: String, y: String, z: String), away: String
        /// Ground only, 0 ... 1: grass, loose stones, rock whose face looks east or west, rock that looks north or south.
        var grass = "", loose = "", rockEast = "", rockNorth = ""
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
        // GGX with the usual short forms: spread D, shadowing of the fine bumps V (Kelemen), Fresnel share F (Schlick, 4 % straight on).
        let view = b.vector("ND_normalize_vector3", ["float3 in -> " + b.vector("ND_combine3_vector3", [
            "float in1 -> " + b.minus(place.eye.x, place.world.x), "float in2 -> " + b.minus(place.eye.y, place.world.y), "float in3 -> " + b.minus(place.eye.z, place.world.z)])])
        let half = b.vector("ND_normalize_vector3", ["float3 in -> " + b.vector("ND_add_vector3", ["float3 in1 -> \(view)", "float3 in2 -> \(sunVector)"])])
        let nh = b.clamp(dot(up, half), 0, 1), lh = b.clamp(dot(sunVector, half), 0.1, 1), nl = b.clamp(dot(up, sunVector), 0, 1)
        let r = b.clamp(roughness, 0.08, 1), a = b.times(r, r), aa = b.times(a, a)
        let d = b.plus(b.times(b.times(nh, nh), b.plus(aa, -1)), 1)
        let spread = b.number("ND_divide_float", ["float in1 -> \(aa)", "float in2 -> " + b.times(b.times(d, d), .pi)])
        let shadowing = b.number("ND_divide_float", ["float in1 = 0.25", "float in2 -> " + b.times(lh, lh)])
        let fresnel = b.plus(b.times(b.number("ND_power_float", ["float in1 -> " + b.plus(b.times(lh, -1), 1), "float in2 = 5"]), 0.96), 0.04)
        let shine = b.clamp(b.times(b.times(b.times(spread, shadowing), fresnel), nl), 0, 4)
        return b.colour("ND_add_color3", ["color3f in1 -> \(lit)", "color3f in2 -> " + b.colour("ND_multiply_color3FA", ["color3f in1 -> \(place.input(.finishLight))", "float in2 -> \(shine)"])])
    }
}

extension RoadSurface {
    /// The surface as a number for the shader nodes (`SurfaceFinish.Input.finishKind`): 1 for the first one of the list, 0 is the ground beside it.
    public var finishCode: Float { Float((Self.allCases.firstIndex(of: self) ?? 0) + 1) }
}
