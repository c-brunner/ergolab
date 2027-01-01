// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The fine relief of the ground and the road, as normals. The pictures hold slopes (`NormalMap.slopeMap`), baked from the heights of the same grass, stones, rock
/// layers, chippings and cracks that `GroundDetail` and `RoadDetail` paint, and are looked up at the same places, so light and colour fit.
public enum SurfaceRelief {
    /// The values that the app sets besides those of the finish. Ground: grass and loose stones (seen from above), and rock (seen from the side). Road: chippings
    /// and loose stones, and cracks. Then how much of the chippings, the cracks and the stones a road has.
    public enum Input: String, CaseIterable, Sendable { case reliefFine, reliefWide, reliefShares }

    static let declarations = """
                asset inputs:reliefFine
                asset inputs:reliefWide
                float3 inputs:reliefShares = (0, 0, 0)

        """

    /// The two pictures of a surface.
    public struct Maps: Sendable { public let fine: NormalMap, wide: NormalMap }

    /// The pattern of the ground and, when asked for, its relief from the same numbers.
    public static func ground(relief: Bool) -> (pattern: [UInt8], maps: Maps?) {
        let layers = GroundDetail.layers()
        return (layers.pattern, relief ? maps(layers.heights, size: GroundDetail.size, fine: (0, 2, Float(GroundDetail.flatLength)), wide: (1, Float(GroundDetail.faceLength))) : nil)
    }

    public static func road(relief: Bool) -> (pattern: [UInt8], maps: Maps?) {
        let layers = RoadDetail.layers()
        return (layers.pattern, relief ? maps(layers.heights, size: RoadDetail.size, fine: (0, 2, RoadDetail.grainLength), wide: (1, RoadDetail.crackLength)) : nil)
    }

    private static func maps(_ heights: [SIMD3<Float>], size: Int, fine: (Int, Int, Float), wide: (Int, Float)) -> Maps {
        func slopes(_ channel: Int, _ length: Float) -> [SIMD2<Float>] { NormalMap.slopes(heights.map { $0[channel] }, size: size, length: length) }
        return Maps(fine: .slopeMap([slopes(fine.0, fine.2), slopes(fine.1, fine.2)], size: size), wide: .slopeMap([slopes(wide.0, wide.1)], size: size))
    }

    /// Chippings, cracks and stones of a road. Natural paths have none: their pictures show other stones, and a relief that does not fit them looks like leather.
    public static func shares(_ surface: RoadSurface, snowy: Bool = false) -> SIMD3<Float> {
        if snowy { return shares(surface) * RoadDetail.throughSnow }
        switch surface {
        case .asphalt: return SIMD3(1.3, 1.3, 0)
        case .pavedPath: return SIMD3(1.2, 1.3, 0)
        case .gravel: return SIMD3(0.2, 0, 1)
        default: return .zero
        }
    }

    /// Metres from the eye at which each relief begins to fade and is gone, before its pattern could be seen to repeat.
    static let grass: (Float, Float) = (12, 80), rock: (Float, Float) = (70, 520), chips: (Float, Float) = (5, 30), cracks: (Float, Float) = (15, 80)

    /// The direction of the surface (`float3`, world axes) relative to level ground, with the height 1 on average and not the length 1: a ledge in a rock face takes
    /// more light from above than level ground does, which a unit vector could not say, and the average of all slopes keeps the brightness of the ground.
    static func normal(_ b: inout ReflectionGraph.Builder, at place: SurfaceFinish.Place) -> String? {
        func path(_ i: Input) -> String { "\(place.root).inputs:\(i.rawValue)" }
        func slopes(_ i: Input, _ x: String, _ y: String, _ anisotropy: Int) -> (r: String, g: String, b: String, a: String) {
            let at = b.add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> \(x)", "float in2 -> \(y)"]) + "out"
            let picture = b.add("ND_RealityKitTexture2D_vector4", [("float4", "out")], ["asset file -> \(path(i))", "string u_wrap_mode = \"repeat\"", "string v_wrap_mode = \"repeat\"",
                                                                                     "string mip_filter = \"linear\"", "int max_anisotropy = \(anisotropy)", "float2 texcoord -> \(at)"]) + "out"
            let node = b.add("ND_separate4_vector4", [("float", "outx"), ("float", "outy"), ("float", "outz"), ("float", "outw")], ["float4 in -> \(picture)"])
            func slope(_ name: String) -> String { b.times(b.plus(node + name, -128.0 / 255), 255.0 / 127 * NormalMap.steepest) }
            return i == .reliefFine ? (slope("outx"), slope("outy"), slope("outz"), slope("outw")) : (slope("outx"), slope("outy"), "", "")
        }
        func fade(_ range: (Float, Float)) -> String {
            b.plus(b.times(b.number("ND_smoothstep_float", ["float in -> \(place.away)", "float low = \(range.0)", "float high = \(range.1)"]), -1), 1)
        }
        // Without a sun in the sky only a little is left (the clouds are brighter towards it), at night nothing.
        let light = b.parts(b.vector("ND_convert_color3_vector3", ["color3f in -> \(place.input(.finishLight))"])).y
        let day = b.number("ND_smoothstep_float", ["float in -> \(b.parts(place.input(.finishSun)).y)", "float low = -0.02", "float high = 0.08"])
        let strength = b.times(b.plus(b.times(b.clamp(b.times(light, 2), 0, 1), 0.7), 0.3), day)
        // Snow lies in the hollows.
        let winter = b.plus(b.times(place.input(.finishSnow), -0.6), 1)
        var x: String, y: String?, z: String
        switch place.kind {
        case .ground:
            let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
            func own(_ i: GroundGraph.Input) -> String { "\(place.root).inputs:\(i.rawValue)" }
            let u = uv + "outx", v = uv + "outy", height = b.times(place.world.y, 1 / Float(GroundDetail.faceLength))
            let all = b.times(b.times(strength, own(.strength)), b.plus(b.times(own(.snow), -0.7), 1))
            // From above: the rows of the pattern run to the north.
            let flat = slopes(.reliefFine, b.times(u, own(.flatRepeats)), b.times(v, own(.flatRepeats)), 8), near = b.times(b.times(all, winter), fade(grass))
            x = b.times(b.times(b.plus(b.times(flat.r, place.grass), b.times(flat.b, place.loose)), near), -1)
            z = b.times(b.plus(b.times(flat.g, place.grass), b.times(flat.a, place.loose)), near)
            // From the side: the rows run upwards, the columns to the north on faces that look east or west, and to the east on the others.
            let far = b.times(all, fade(rock)), eastern = b.times(place.rockEast, far), northern = b.times(place.rockNorth, far)
            let east = slopes(.reliefWide, b.times(v, own(.faceRepeats)), height, 4), north = slopes(.reliefWide, b.times(u, own(.faceRepeats)), height, 4)
            z = b.plus(z, b.times(east.r, eastern))
            x = b.minus(x, b.times(north.r, northern))
            y = b.times(b.plus(b.times(east.g, eastern), b.times(north.g, northern)), -1)
        case .road:
            let share = b.parts(path(.reliefShares)), all = b.times(strength, winter)
            let near = slopes(.reliefFine, b.times(place.world.x, 1 / RoadDetail.grainLength), b.times(place.world.z, 1 / RoadDetail.grainLength), 8)
            let wide = slopes(.reliefWide, b.times(place.world.x, 1 / RoadDetail.crackLength), b.times(place.world.z, 1 / RoadDetail.crackLength), 8)
            let fine = b.times(all, fade(chips)), broken = b.times(b.times(all, fade(cracks)), share.y)
            func sum(_ chip: String, _ stone: String, _ crack: String) -> String {
                b.times(b.plus(b.times(b.plus(b.times(chip, share.x), b.times(stone, share.z)), fine), b.times(crack, broken)), -1)
            }
            x = sum(near.r, near.b, wide.r)
            z = sum(near.g, near.a, wide.g)
        }
        return b.vector("ND_combine3_vector3", ["float in1 -> \(x)", y.map { "float in2 -> " + b.plus($0, 1) } ?? "float in2 = 1", "float in3 -> \(z)"])
    }
}
