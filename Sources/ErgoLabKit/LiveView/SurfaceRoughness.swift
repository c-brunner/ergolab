// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// How dull (1) or shiny (0) the ground and the road are at a place, from the values of `MaterialTable`.
public enum SurfaceRoughness {
    /// What the app sets besides `SurfaceFinish.Input`: how much sun there is to throw back (`sunShare`, less in fog), the colour of the sky low over the land where it is wet (black: dry), what `MaterialTable.road` gives, 1 for the
    /// streets of the map (their picture holds all kinds side by side), and a picture of one pixel with how open the place of the rider is (`openPixel`).
    public enum Input: String, CaseIterable, Sendable { case finishShine, finishSky, finishRoad, finishStreets, finishOpen }

    static let declarations = """
                float inputs:finishShine = 0
                color3f inputs:finishSky = (0, 0, 0)
                float3 inputs:finishRoad = (0.85, 0, 0)
                float inputs:finishStreets = 0
                asset inputs:finishOpen

        """
    static func path(_ i: Input, _ place: SurfaceFinish.Place) -> String { "\(place.root).inputs:\(i.rawValue)" }

    /// Red: whether the sun comes to the place (no mountain, no tunnel), green: whether the sky does (no tunnel). One picture for all materials: when it is replaced, all of
    /// them follow, without setting a value on every piece of the ground.
    public static func openPixel(sun: Float, sky: Float) -> [UInt8] { [UInt8(min(max(sun, 0), 1) * 255), UInt8(min(max(sky, 0), 1) * 255), 0, 255] }

    /// How much sun there is to throw back: nothing under a closed cover of clouds, where only a grey light without a direction is left.
    public static func sunShare(_ sky: SkyConditions) -> Float { smoothstep(0.3, 0.6, sky.sunVisibility) }

    static func open(_ b: inout ReflectionGraph.Builder, at place: SurfaceFinish.Place) -> (sun: String, sky: String) {
        let pixel = b.add("ND_RealityKitTexture2D_color4", [("color4f", "out")], ["asset file -> \(path(.finishOpen, place))", "string mip_filter = \"none\"", "float2 texcoord = (0.5, 0.5)"]) + "out"
        let node = b.add("ND_separate4_color4", [("float", "outr"), ("float", "outg"), ("float", "outb"), ("float", "outa")], ["color4f in -> \(pixel)"])
        return (node + "outr", node + "outg")
    }

    /// Metres from the eye at which small differences begin to go and are gone (they would flicker), and at which everything gets duller.
    static let fineStart: Float = 5, fineEnd: Float = 40, wideStart: Float = 50, wideEnd: Float = 220

    /// Where the wheels run: 1 in the four tracks of a road with two lanes, by the place across it (0 ... 1). `trackMean`: on average.
    static let trackHalf: Float = 0.065, trackMean: Float = 0.3
    static func track(_ across: Float) -> Float { smoothstep(trackHalf, 0, abs(abs(abs(across - 0.5) - 0.22) - 0.1)) }

    static func value(_ b: inout ReflectionGraph.Builder, at place: SurfaceFinish.Place) -> String? {
        func step(_ x: String, _ low: Float, _ high: Float) -> String { b.number("ND_smoothstep_float", ["float in -> \(x)", "float low = \(low)", "float high = \(high)"]) }
        func rest(_ x: String) -> String { b.plus(b.times(x, -1), 1) }
        func size(_ x: String) -> String { b.number("ND_absval_float", ["float in -> \(x)"]) }
        func mix(_ from: String, _ to: String, _ share: String) -> String { b.plus(b.times(from, rest(share)), b.times(to, share)) }
        let wide = rest(step(place.away, wideStart, wideEnd))
        // Patches of some metres: puddly places on what is wet, crust on snow.
        let patch = b.times(b.number("ND_noise3d_float", ["float3 position -> " + b.vector("ND_combine3_vector3", [
            "float in1 -> " + b.times(place.world.x, 0.45), "float in2 = 0.5", "float in3 -> " + b.times(place.world.z, 0.45)])]), wide)
        let wet = place.input(.finishWet)
        var rough: String
        switch place.kind {
        case .road:
            let road = b.parts(path(.finishRoad, place)), streets = path(.finishStreets, place)
            let off = size(b.plus(size(b.plus(size(b.plus(place.across, -0.5)), -0.22)), -0.1)), track = rest(step(off, 0, trackHalf))
            let polish = b.times(b.times(road.y, b.plus(b.times(b.plus(track, -trackMean), wide), trackMean)), rest(streets))
            let chips = b.times(b.times(road.z, b.times(b.plus(place.grain, -0.5), 2)), rest(step(place.away, fineStart, fineEnd)))
            rough = b.minus(b.minus(road.x, polish), chips)
            // The gravel and the footpaths among the streets.
            let dull = MaterialTable.dullStreets, middle = (dull.from + dull.to) / 2, half = (dull.to - dull.from) / 2
            let isDull = b.times(rest(step(size(b.plus(place.across, -middle)), half - 0.002, half + 0.002)), streets)
            rough = mix(rough, b.plus(b.times(wet, MaterialTable.way(.gravel).wet - MaterialTable.way(.gravel).dry), MaterialTable.way(.gravel).dry), isDull)
        case .ground:
            let stone = b.clamp(b.plus(place.rockEast, place.rockNorth), 0, 1)
            func sum(_ v: (MaterialTable.Weathered) -> Float) -> String {
                let earth = v(MaterialTable.earth)
                return b.plus(b.plus(b.times(place.grass, v(MaterialTable.grass) - earth), b.times(place.loose, v(MaterialTable.loose) - earth)), b.plus(b.times(stone, v(MaterialTable.rock) - earth), earth))
            }
            let bare = mix(sum(\.dry), sum(\.wet), wet), crust = step(patch, 0.15, 0.45)
            let snow = b.plus(b.times(crust, MaterialTable.crust - MaterialTable.snow), MaterialTable.snow)
            rough = mix(bare, snow, b.times(place.input(.finishSnow), rest(b.times(stone, 0.7))))
        }
        rough = b.clamp(b.plus(rough, b.times(b.times(patch, wet), -0.14)), 0.12, 1)
        // Far away one pixel holds many bumps that face all ways.
        return mix(b.plus(b.times(rough, 0.75), 0.25), rough, wide)
    }
}
