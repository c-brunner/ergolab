// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// What lies on the water: the glitter of the sun on lakes and rivers, and foam where a lake meets its shore. A see-through layer a little above
/// the water with a material of its own (`WaterShineGraph`), so it goes with the plain water and with the mirror.
public enum WaterShine {
    /// Above the water, and the foam above that (m).
    static let lift: Float = 0.05, foamLift: Float = 0.02
    /// Metres between two points of the shore, how far the foam reaches into the lake, and how far inside the mapped outline the shore is looked for,
    /// and how high the ground there may be above the water.
    static let step = 4.0, width = 3.5, search = 15.0, bank = 2.0

    /// The layer for a piece of water; the foam strips (`WaterMesh.Result.shore`) come after the water, so they are drawn over it.
    public static func layer(_ water: MeshData, shore: MeshData = MeshData()) -> MeshData {
        var mesh = MeshData()
        mesh.positions = water.positions.map { $0 + SIMD3(0, lift, 0) } + shore.positions.map { $0 + SIMD3(0, lift + foamLift, 0) }
        mesh.normals = [SIMD3<Float>](repeating: SIMD3(0, 1, 0), count: mesh.positions.count)
        mesh.uvs = [SIMD2<Float>](repeating: .zero, count: water.positions.count) + shore.uvs
        mesh.indices = water.indices + shore.indices.map { $0 + UInt32(water.positions.count) }
        return mesh
    }

    /// Adds the foam strip of a lake: along the mapped outline, or further inside where the bank there is higher than `bank` above the water. The
    /// ground of a lake is painted as water too and often lies a little above its level, so the strip lies on whichever is higher. Places without a
    /// shore (a wall of a house, the border of what is drawn, unknown ground) have none. `uv.y`: 1 at the shore, 0 at the other edge.
    static func addShore(ring: [SIMD2<Double>], holes: [[SIMD2<Double>]], clip: (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double)?, level: Double,
                         obstacles: [[SIMD2<Double>]] = [], heightAt: (Double, Double) -> Double?, into mesh: inout MeshData, banks: inout [ReedBelt.Bank]) {
        for (number, outline) in ([ring] + holes).enumerated() {
            var loop = outline
            if loop.count > 1, loop.first == loop.last { loop.removeLast() }
            guard loop.count >= 3 else { continue }
            // The water is on the left of an outline that runs counter-clockwise, and on the other side of an island.
            let side = (PolygonTriangulator.signedArea(loop) > 0) == (number == 0) ? 1.0 : -1.0
            var points: [SIMD2<Double>] = []
            for (a, b) in zip(loop, loop.dropFirst() + [loop[0]]) {
                let parts = max(Int((simd_distance(a, b) / step).rounded(.up)), 1)
                for k in 0..<parts { points.append(a + (b - a) * (Double(k) / Double(parts))) }
            }
            var previous: (outer: SIMD3<Float>, inner: SIMD3<Float>)?
            for k in 0...points.count {
                let p = points[k % points.count], tangent = points[(k + 1) % points.count] - points[(k + points.count - 1) % points.count], length = simd_length(tangent)
                var here: (outer: SIMD3<Float>, inner: SIMD3<Float>)?
                defer { previous = here }
                if let clip, p.x < clip.minEast || p.x > clip.maxEast || p.y < clip.minNorth || p.y > clip.maxNorth { continue }
                guard length > 0.01 else { continue }
                let inward = SIMD2(-tangent.y, tangent.x) / length * side
                guard let shore = shoreline(from: p, inward: inward, level: level, heightAt: heightAt) else { continue }
                let outer = p + inward * shore, inner = p + inward * (shore + width)
                guard !obstacles.contains(where: { PolygonTriangulator.contains($0, outer) || PolygonTriangulator.contains($0, inner) }) else { continue }
                func onTop(_ q: SIMD2<Double>) -> SIMD3<Float> { SIMD3(Float(q.x), Float(max(level, (heightAt(q.x, q.y) ?? level) + 0.08)), Float(-q.y)) }
                here = (onTop(outer), onTop(inner))
                banks.append(.init(place: outer, inward: inward, level: level))
                guard let a = previous, let b = here, simd_distance(a.outer, b.outer) < 10, simd_distance(a.inner, b.inner) < 14 else { continue }
                mesh.addTexturedQuad(a.outer, b.outer, b.inner, a.inner, uvA: SIMD2(0, 1), uvB: SIMD2(0, 1), uvC: .zero, uvD: .zero, awayFrom: a.outer - SIMD3(0, 10, 0))
            }
        }
    }

    /// How far inside the outline (m) the ground is no higher than `bank` above the water; `nil` when it does not within `search`.
    static func shoreline(from p: SIMD2<Double>, inward: SIMD2<Double>, level: Double, heightAt: (Double, Double) -> Double?) -> Double? {
        guard var before = heightAt(p.x, p.y).map({ $0 - level - bank }) else { return nil }
        if before <= 0 { return 0 }
        var d = 0.0
        while d < search {
            let q = p + inward * (d + 1.5)
            guard let height = heightAt(q.x, q.y).map({ $0 - level - bank }) else { return nil }
            if height <= 0 { return d + 1.5 * before / (before - height) }
            before = height
            d += 1.5
        }
        return nil
    }

    /// The path of the moon on the water: how bright, with the moon as it is drawn (`NightSky.moon`), not on ice.
    public static func moonPath(elevation: Double, sky: SkyConditions, season: LiveSeason) -> Float {
        guard season != .winter, !sky.hasObjectHaze else { return 0 }
        return NightSky.moon(sunElevation: elevation) * (1 - 0.7 * sky.greyness)
    }

    /// How strong the glitter is: only with the sun up and not behind thick cloud, never on ice.
    public static func glitter(elevation: Double, sky: SkyConditions, season: LiveSeason) -> Float {
        guard season != .winter, sky.sunVisibility > 0.3, !sky.hasObjectHaze else { return 0 }
        return sky.sunVisibility * Float(min(max((elevation - 0.5) / 4, 0), 1))
    }
}

/// The material of `WaterShine`. A graph of shader nodes as USD text, like `GrassGraph`.
public enum WaterShineGraph {
    public static let materialPath = "/Root/Shine"
    /// The values that the app sets: the direction to the sun, its colour, how strong the glitter is, how strong the foam and how bright, and the
    /// distance (m) over which fog hides it.
    public enum Input: String, CaseIterable, Sendable { case sun, sunColour, glitter, foam, foamLight, fogLength }

    public static func usda() -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        func path(_ i: Input) -> String { "\(materialPath).inputs:\(i.rawValue)" }
        func step(_ value: String, _ low: Float, _ high: Float) -> String { b.number("ND_smoothstep_float", ["float in -> \(value)", "float low = \(low)", "float high = \(high)"]) }
        func not(_ value: String) -> String { b.plus(b.times(value, -1), 1) }
        let place = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""])), eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let dx = b.minus(eye.x, place.x), dy = b.minus(eye.y, place.y), dz = b.minus(eye.z, place.z)
        let away = b.number("ND_magnitude_vector3", ["float3 in -> " + b.vector("ND_combine3_vector3", ["float in1 -> \(dx)", "float in2 -> \(dy)", "float in3 -> \(dz)"])])
        let time = b.number("ND_time_float", [])
        /// Noise of about 0 to 1 with waves of `1 / scale` metres that change `speed` times a second.
        func noise(_ scale: Float, _ speed: Float, _ shift: Float) -> String {
            b.plus(b.times(b.number("ND_noise3d_float", ["float3 position -> " + b.vector("ND_combine3_vector3", [
                "float in1 -> " + b.plus(b.times(place.x, scale), shift), "float in2 -> " + b.times(time, speed), "float in3 -> " + b.times(place.z, scale)])]), 0.8), 0.5)
        }

        // Glitter: a wave shines when it leans so that it sends the sun to the eye. The slope it needs for that is known; steep ones are rare.
        let sun = b.parts(path(.sun)), length = b.number("ND_max_float", ["float in1 -> \(away)", "float in2 = 0.01"])
        func over(_ x: String, _ y: String) -> String { b.number("ND_divide_float", ["float in1 -> \(x)", "float in2 -> \(y)"]) }
        let hx = b.plus(over(dx, length), sun.x), hz = b.plus(over(dz, length), sun.z)
        let hy = b.number("ND_max_float", ["float in1 -> " + b.plus(over(dy, length), sun.y), "float in2 = 0.02"])
        let slope = over(b.plus(b.times(hx, hx), b.times(hz, hz)), b.times(hy, hy))
        let share = b.times(b.number("ND_exp_float", ["float in -> " + b.times(slope, -14)]), path(.glitter))
        // Single sparks close by, larger ones further out, and far away only their mean.
        func sparks(_ scale: Float, _ speed: Float, _ shift: Float) -> String {
            let level = b.plus(noise(scale, speed, shift), b.times(share, 0.42))
            return b.times(step(level, 0.86, 0.98), step(share, 0.01, 0.12))
        }
        let near = sparks(5, 1.6, 3), middle = sparks(1.3, 1.1, 11), mean = b.times(share, 0.5)
        let toMiddle = step(away, 20, 60), toMean = step(away, 120, 420)
        func mix(_ x: String, _ y: String, _ share: String) -> String { b.plus(b.times(x, not(share)), b.times(y, share)) }
        let shine = b.clamp(mix(mix(near, middle, toMiddle), mean, toMean), 0, 1)

        // Foam: a ragged line at the shore, and a wave that runs up to it and back.
        let across = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"]) + "outy"
        let ragged = noise(0.9, 0.25, 29), torn = noise(3.2, 0.5, 47)
        let edge = step(b.plus(across, b.times(ragged, 0.5)), 1.0, 1.25)
        let crest = b.plus(b.times(b.number("ND_sin_float", ["float in -> " + b.plus(b.times(time, 0.8), b.times(noise(0.08, 0.03, 61), 14))]), 0.22), 0.55)
        let wave = b.times(not(step(b.number("ND_absval_float", ["float in -> " + b.minus(across, crest)]), 0.02, 0.13)), 0.6)
        let foam = b.times(b.times(b.clamp(b.times(b.plus(edge, wave), b.plus(torn, 0.25)), 0, 0.9), step(across, 0.02, 0.2)),
                           b.times(path(.foam), b.number("ND_exp_float", ["float in -> " + b.times(over(away, path(.fogLength)), -1)])))

        let sum = b.plus(shine, foam), all = b.number("ND_max_float", ["float in1 -> \(sum)", "float in2 = 0.001"])
        let part = over(shine, all), white = b.times(path(.foamLight), not(part))
        let colour = b.colour("ND_add_color3", [
            "color3f in1 -> " + b.colour("ND_multiply_color3FA", ["color3f in1 -> \(path(.sunColour))", "float in2 -> \(part)"]),
            "color3f in2 -> " + b.colour("ND_combine3_color3", ["float in1 -> \(white)", "float in2 -> \(white)", "float in3 -> \(white)"])])
        let surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")],
                            ["color3f color -> \(colour)", "float opacity -> " + b.clamp(sum, 0, 1), "bool applyPostProcessToneMap = 1"]) + "out"
        return """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "Shine"
            {
                float3 inputs:sun = (0, 1, 0)
                color3f inputs:sunColour = (1, 1, 1)
                float inputs:glitter = 0
                float inputs:foam = 0
                float inputs:foamLight = 1
                float inputs:fogLength = 4000
                token outputs:mtlx:surface.connect = <\(surface)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
