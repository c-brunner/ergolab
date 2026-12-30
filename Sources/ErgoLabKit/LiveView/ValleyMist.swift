// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Mist that lies in the valleys on fine mornings: a few see-through sheets one above the other that follow the floor of the valley. Mountains, houses
/// and trees stand out of them because they are drawn like any other surface; near the eye they fade away.
public enum ValleyMist {
    /// Half of the side of the square around the rider, its cells (m), and how far the rider may go before it is made anew.
    public static let reach = 4800.0, cell = 240.0, renew = 900.0
    /// The sheets above the floor of the valley (m) and how thick each is.
    static let sheets: [(height: Float, thickness: Float)] = [(8, 1), (18, 0.9), (30, 0.7), (44, 0.4)]
    /// The floor at a place is the lowest ground within this distance (m).
    static let valley = 480.0

    /// How much mist there is: around sunrise and in the early morning, less the more clouds there were in the night; none in rain, fog or storm.
    public static func strength(sunElevation e: Double, sunAzimuth: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Float {
        guard sunAzimuth < 180, precipitation == .none, !sky.hasObjectHaze else { return 0 }
        func ramp(_ low: Double, _ high: Double) -> Double { min(max((e - low) / (high - low), 0), 1) }
        return Float(ramp(-8, -2) * (1 - ramp(11, 19)) * (1 - 0.6 * sky.cloudCover))
    }

    /// The colour of the mist: the horizon, brighter and with less colour (sRGB, 0 ... 1).
    public static func colour(horizon: SIMD3<Float>, light: Float) -> SIMD3<Float> {
        let grey = (horizon.x + horizon.y + horizon.z) / 3
        return simd_min(simd_mix(simd_mix(horizon, SIMD3(repeating: grey), SIMD3(repeating: 0.35)), SIMD3(0.93, 0.95, 1) * light, SIMD3(repeating: 0.6)), SIMD3(repeating: 1))
    }

    /// The sheets around a place. `uv.x`: how thick the mist is there (0 where the ground is far above the floor, and at the border), `uv.y`: the
    /// thickness of the sheet. The corners lie on a fixed grid, so what is there does not change when the square moves on.
    public static func mesh(around centre: SIMD2<Double>, heightAt: (_ east: Double, _ north: Double) -> Double?) -> MeshData {
        let half = Int(reach / cell), search = Int(valley / cell), wide = half + search + 1, side = 2 * wide + 1
        let column = Int((centre.x / cell).rounded()), row = Int((centre.y / cell).rounded())
        var ground = [Double](repeating: .infinity, count: side * side)
        for j in 0..<side {
            for i in 0..<side { ground[j * side + i] = heightAt(Double(column + i - wide) * cell, Double(row + j - wide) * cell) ?? .infinity }
        }
        // The lowest ground around each corner, then smoothed so that the sheets have no steps.
        func window(_ values: [Double], _ radius: Int, _ pick: ([Double]) -> Double) -> [Double] {
            var result = values
            for pass in 0..<2 {
                let source = result
                for j in 0..<side {
                    for i in 0..<side {
                        let around = (-radius...radius).compactMap { k -> Double? in
                            let x = pass == 0 ? i + k : i, y = pass == 0 ? j : j + k
                            return x >= 0 && y >= 0 && x < side && y < side && source[y * side + x].isFinite ? source[y * side + x] : nil
                        }
                        result[j * side + i] = around.isEmpty ? .infinity : pick(around)
                    }
                }
            }
            return result
        }
        let floor = window(window(ground, search, { $0.min()! }), 2, { $0.reduce(0, +) / Double($0.count) })
        var mesh = MeshData()
        let size = 2 * half + 1, off = wide - half
        for sheet in sheets.reversed() {
            let base = UInt32(mesh.positions.count)
            var thick: [Float] = []
            for j in 0..<size {
                for i in 0..<size {
                    let index = (j + off) * side + i + off, low = floor[index], isKnown = low.isFinite && ground[index].isFinite
                    let east = Double(column + i - half) * cell, north = Double(row + j - half) * cell
                    let border = 1 - max(hypot(east - centre.x, north - centre.y) / (reach - cell), 0)
                    let above = isKnown ? ground[index] - low : 1000
                    let share = Float(min(max(border * 3, 0), 1) * min(max((150 - above) / 90, 0), 1))
                    mesh.positions.append(SIMD3(Float(east), (isKnown ? Float(low) : -500) + sheet.height, Float(-north)))
                    mesh.normals.append(SIMD3(0, 1, 0))
                    mesh.uvs.append(SIMD2(share, sheet.thickness))
                    thick.append(share)
                }
            }
            for j in 0..<size - 1 {
                for i in 0..<size - 1 {
                    let a = j * size + i, corners = [a, a + 1, a + size + 1, a + size]
                    guard corners.contains(where: { thick[$0] > 0 }), corners.allSatisfy({ mesh.positions[Int(base) + $0].y > -400 }) else { continue }
                    mesh.indices += [0, 1, 2, 0, 2, 3].map { base + UInt32(corners[$0]) }
                }
            }
        }
        return mesh
    }
}

/// The material of the mist. A graph of shader nodes as USD text, like `GrassGraph`.
public enum MistGraph {
    public static let materialPath = "/Root/Mist"
    public enum Input: String, CaseIterable, Sendable { case colour, strength }

    public static func usda() -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        func path(_ i: Input) -> String { "\(materialPath).inputs:\(i.rawValue)" }
        func step(_ value: String, _ low: Float, _ high: Float) -> String { b.number("ND_smoothstep_float", ["float in -> \(value)", "float low = \(low)", "float high = \(high)"]) }
        let place = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""])), eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let dx = b.minus(eye.x, place.x), dy = b.minus(eye.y, place.y), dz = b.minus(eye.z, place.z)
        let away = b.number("ND_magnitude_vector3", ["float3 in -> " + b.vector("ND_combine3_vector3", ["float in1 -> \(dx)", "float in2 -> \(dy)", "float in3 -> \(dz)"])])
        // Banks that drift slowly, each sheet with banks of its own.
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let drift = b.times(b.number("ND_time_float", []), 1.2)
        let noise = b.number("ND_noise3d_float", ["float3 position -> " + b.vector("ND_combine3_vector3", [
            "float in1 -> " + b.times(b.plus(place.x, drift), 1 / 340), "float in2 -> " + b.times(uv + "outy", 3), "float in3 -> " + b.times(place.z, 1 / 230)])])
        let bank = step(noise, -0.45, 0.5)
        // The flatter one looks through a sheet, the more of it is in the way.
        let flat = b.number("ND_max_float", ["float in1 -> " + b.number("ND_absval_float", ["float in -> " + b.number("ND_divide_float", ["float in1 -> \(dy)", "float in2 -> " + b.plus(away, 0.01)])]), "float in2 = 0.035"])
        let depth = b.times(b.times(b.times(uv + "outx", uv + "outy"), b.plus(b.times(bank, 0.85), 0.15)), b.times(path(.strength), 0.075))
        let through = b.number("ND_exp_float", ["float in -> " + b.times(b.number("ND_divide_float", ["float in1 -> \(depth)", "float in2 -> \(flat)"]), -1)])
        // (Close by a sheet would be seen as a surface.)
        let opacity = b.times(b.plus(b.times(through, -1), 1), step(away, 60, 420))
        let surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")],
                            ["color3f color -> \(path(.colour))", "float opacity -> \(opacity)", "bool applyPostProcessToneMap = 1"]) + "out"
        return """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "Mist"
            {
                color3f inputs:colour = (0.8, 0.8, 0.8)
                float inputs:strength = 1
                token outputs:mtlx:surface.connect = <\(surface)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
