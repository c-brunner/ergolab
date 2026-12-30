// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The ring that thin ice clouds draw around the sun and the full moon, 22 degrees from it: sharp and a little red inside, fading outwards. It is seen
/// only while there are such clouds, and is stronger where they are dense (`HighClouds`).
public enum SkyHalo {
    public enum Light: Sendable, Equatable { case sun, moon }
    /// Metres from the eye: behind all mountains, before the stars.
    public static let distance: Float = 118_000
    static let inner: Float = 21.2, outer: Float = 26

    /// Which light has a ring now, and how strong it is (0 ... 1).
    public static func light(sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> (light: Light, strength: Float)? {
        guard precipitation == .none, !sky.hasObjectHaze else { return nil }
        let clouds = HighClouds.share(sky), sun = smoothstep(3, 9, Float(sunElevation)) * 0.9, moon = NightSky.moon(sunElevation: sunElevation) * 0.7
        let strength = max(sun, moon) * clouds
        return strength > 0.05 ? (sun > moon ? .sun : .moon, strength) : nil
    }

    /// The ring around the eye. uv: across (0 inside, 1 outside), and how strong it is there.
    public static func mesh(around direction: SIMD3<Float>) -> MeshData {
        let to = simd_normalize(direction), side = simd_normalize(simd_cross(to, abs(to.y) < 0.95 ? SIMD3<Float>(0, 1, 0) : SIMD3(1, 0, 0))), up = simd_cross(side, to), steps = 180
        var mesh = MeshData()
        for i in 0...steps {
            let around = Float(i % steps) / Float(steps) * 2 * .pi, out = side * cos(around) + up * sin(around)
            let middle = simd_normalize(to * cos(23 * .pi / 180) + out * sin(23 * .pi / 180))
            let there = (0.4 + 0.6 * min(HighClouds.alpha(middle) / 0.3, 1)) * smoothstep(0.02, 0.14, middle.y)
            for edge in 0...1 {
                let angle = (edge == 0 ? inner : outer) * .pi / 180, d = to * cos(angle) + out * sin(angle)
                mesh.positions.append(d * distance)
                mesh.normals.append(-d)
                mesh.uvs.append(SIMD2(Float(edge) * 0.96 + 0.02, there * 0.96 + 0.02))
            }
        }
        for i in 0..<UInt32(steps) { mesh.indices += [2 * i, 2 * i + 1, 2 * i + 2, 2 * i + 2, 2 * i + 1, 2 * i + 3] }
        return mesh
    }

    public static let width = 64, height = 16
    /// RGBA pixels: across the ring; the last row (v = 0) is empty.
    public static func pixels(_ light: Light = .sun, strength: Float) -> [UInt8] {
        // (Moonlight is too weak for colours.)
        let tinge: Float = light == .sun ? 1 : 0.25
        var pixels: [UInt8] = []
        for row in 0..<height {
            let share = 1 - Float(row) / Float(height - 1)
            for column in 0..<width {
                let u = Float(column) / Float(width - 1), red = tinge * smoothstep(0.32, 0.06, u), blue = smoothstep(0.3, 0.7, u) * 0.16
                let light = smoothstep(0, 0.14, u) * pow(max(1 - max(u - 0.14, 0) / 0.86, 0), 1.7)
                for v in [1 - blue, 0.97 - 0.2 * red - blue * 0.4, 0.93 - 0.36 * red + 0.07 * blue, light * share * strength * 0.6] { pixels.append(UInt8(min(max(v, 0), 1) * 255 + 0.5)) }
            }
        }
        return pixels
    }
}

/// Red lamps on wind turbines, masts and chimneys that warn aircraft by night. All of them go on and off together.
public enum WarningLights {
    /// From this height on (metres) a mast or a chimney has one.
    static let lowest: Float = 35
    public static let colour = SIMD3<Float>(1, 0.13, 0.08)

    public static func show(sunElevation: Double) -> Bool { NightSky.lamps(sunElevation: sunElevation) > 0.05 }
    /// 0 ... 1 at a time: on for a second and a half, then off for as long, with soft edges.
    public static func glow(time: Double) -> Float {
        let t = Float(time.truncatingRemainder(dividingBy: 3))
        return smoothstep(0, 0.25, t) * smoothstep(1.75, 1.5, t)
    }
    /// Where the lamp of a thing of this kind is, metres above its foot.
    static func height(_ kind: LandmarkKind, top: Float) -> Float? {
        switch kind {
        case .windTurbine: return top + 2.2
        case .tower, .chimney: return top >= lowest ? top + 0.7 : nil
        default: return nil
        }
    }
    /// Half the size (metres) of its shine for an eye that is so far away: never smaller than a bright star.
    public static func size(away: Float) -> Float { max(1.1, away * 0.0065) }
    /// The turn that makes a surface that looks along +z face the eye. `toEye`: from the lamp to the eye.
    public static func facing(_ toEye: SIMD3<Float>) -> simd_quatf {
        let d = toEye / max(simd_length(toEye), 0.001), level = (d.x * d.x + d.z * d.z).squareRoot()
        return simd_quatf(angle: atan2(d.x, d.z), axis: [0, 1, 0]) * simd_quatf(angle: -atan2(d.y, level), axis: [1, 0, 0])
    }
}

/// Fog around a lamp catches its light: a wide, soft ball of light around street lamps and the lamps of vehicles.
public enum FogGlow {
    static let radius: Float = 4
    /// Metres from side to side of the ball around the lamps of a vehicle.
    public static let vehicle: Float = 4.2
    /// 0 ... 1: how much of it there is.
    public static func strength(sunElevation: Double, sky: SkyConditions) -> Float { sky.hasObjectHaze ? NightSky.lamps(sunElevation: sunElevation) * smoothstep(0.02, 0.4, Float(sky.fog)) : 0 }

    /// An upright surface at each lamp across the way, as the shine of `LampLight`.
    public static func mesh(lamps: [LampLight.Lamp], route: LocalRoute) -> MeshData {
        var mesh = MeshData()
        for lamp in lamps {
            let t = route.tangent(at: lamp.along), across = SIMD3(Float(t.y), 0, Float(t.x)) * radius, up = SIMD3<Float>(0, radius, 0), c = lamp.head
            mesh.addTexturedQuad(c - across - up, c + across - up, c + across + up, c - across + up,
                                 uvA: SIMD2(0, 0), uvB: SIMD2(1, 0), uvC: SIMD2(1, 1), uvD: SIMD2(0, 1), awayFrom: c + simd_cross(across, up))
        }
        return mesh
    }

    /// Metres from the eye at which it begins and is full: right beside a lamp it would fill the picture, and be cut off when the rider passes it.
    static let near: Float = 4, full: Float = 26

    public static let materialPath = "/Root/Glow"
    /// The value that the app sets: how strong it is.
    public static let strengthInput = "strength"
    /// The material: a graph of shader nodes as USD text, like `WaterRingGraph`.
    public static func usda() -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        func not(_ value: String) -> String { b.plus(b.times(value, -1), 1) }
        func length(_ x: String, _ y: String) -> String { b.number("ND_sqrt_float", ["float in -> " + b.plus(b.times(x, x), b.times(y, y))]) }
        func step(_ value: String, _ low: Float, _ high: Float) -> String { b.number("ND_smoothstep_float", ["float in -> \(value)", "float low = \(low)", "float high = \(high)"]) }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let far = length(b.times(b.plus(uv + "outx", -0.5), 2), b.times(b.plus(uv + "outy", -0.5), 2)), ball = not(step(far, 0, 1))
        let place = b.parts(b.vector("ND_position_vector3", ["string space = \"world\""])), eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let away = length(b.minus(eye.x, place.x), b.minus(eye.z, place.z))
        let opacity = b.clamp(b.times(b.times(b.times(ball, ball), step(away, near, full)), b.times("\(materialPath).inputs:\(strengthInput)", 0.42)), 0, 1), c = LampLight.colour
        let surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")], ["color3f color -> " + b.colour("ND_combine3_color3", ["float in1 = \(c.x)", "float in2 = \(SunLight.linear(c.y))", "float in3 = \(SunLight.linear(c.z))"]),
                                                                                       "float opacity -> \(opacity)", "bool applyPostProcessToneMap = 1"]) + "out"
        return """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "Glow"
            {
                float inputs:\(strengthInput) = 1
                token outputs:mtlx:surface.connect = <\(surface)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
