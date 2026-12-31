// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Soft shadows of trees, houses and map objects. RealityKit (iOS 27) can only draw shadow maps with hard edges, so what stands still is drawn into a picture of our
/// own, as the sun sees it: where something is, and how far along the rays of the sun. The materials of the scenery look it up (`Builder.softShade`): the further away the
/// thing is that throws the shadow, the smaller the copy of the picture they read (its mipmaps), and the softer the edge.
///
/// The picture repeats every `span` metres across the rays and is tied to the world, not to the rider. So the materials need no new values during the ride, the edges
/// cannot swim, and it is drawn again only every few metres (`step`) or when something new stands there.
public enum ShadowRules {
    /// Pixels of the picture, the metres it covers, and how many smaller copies there are.
    public static let size = 2048, span: Float = 384, levels = 7
    static var pixel: Float { span / Float(size) }
    /// The rider can move so far (m) before the picture is drawn again.
    public static let step: Float = 12
    /// Metres from the eye at which the shadows begin to fade and are gone. (The picture reaches half its span from the rider, the eye is up to 8 m from it.)
    static let fadeStart: Float = 115, fadeEnd: Float = 170
    /// The distance along the rays is kept as an angle, so that it can be averaged: a full turn is this many metres.
    static let turn: Float = 512
    /// Up to this distance the small things and the rider have shadow maps of RealityKit (m).
    public static let nearReach: Float = 40

    /// How many metres wide an edge gets per metre that the thing is away: the true sun gives 0.01, which looks hard in this simple scenery; thin cloud makes it wider.
    public static func spread(sky: SkyConditions) -> Float { 0.035 + 0.09 * min(max(1 - sky.sunVisibility, 0), 1) }

    /// The picture is seen along the rays: two directions across them and the one to the sun.
    public struct Frame: Sendable, Equatable {
        public let across, along, sun: SIMD3<Float>

        public init(sun: SIMD3<Float>) {
            self.sun = simd_normalize(sun)
            across = simd_normalize(simd_cross(abs(self.sun.y) < 0.999 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0), self.sun))
            along = simd_cross(self.sun, across)
        }

        /// Metres in the picture, and towards the sun.
        public func place(_ p: SIMD3<Float>) -> SIMD3<Float> { SIMD3(simd_dot(p, across), simd_dot(p, along), simd_dot(p, sun)) }

        /// The box (in `place`) around a box in the world.
        public func box(low: SIMD3<Float>, high: SIMD3<Float>) -> (low: SIMD3<Float>, high: SIMD3<Float>) {
            let middle = place((low + high) / 2), half = (high - low) / 2
            let reach = SIMD3(simd_dot(half, abs(across)), simd_dot(half, abs(along)), simd_dot(half, abs(sun)))
            return (middle - reach, middle + reach)
        }
    }

    /// The picture shows the `span` metres around `centre`; as it repeats, they lie in up to four of its repeats. Gives those (0 ... 3) in which a thing is to be drawn.
    public static func repeats(low: SIMD3<Float>, high: SIMD3<Float>, centre: SIMD3<Float>) -> [Int] {
        // (What stands so far along the rays that the angle would count it on the wrong side is left out.)
        guard low.z < centre.z + turn / 2, high.z > centre.z - turn / 2 else { return [] }
        let first = firstRepeat(centre: centre), half = span / 2
        return (0..<4).filter { n in
            let from = (first + SIMD2(Float(n & 1), Float(n >> 1))) * span
            return (0..<2).allSatisfy { a in
                max(low[a], centre[a] - half, from[a]) < min(high[a], centre[a] + half, from[a] + span)
            }
        }
    }

    static func firstRepeat(centre: SIMD3<Float>) -> SIMD2<Float> {
        SIMD2(((centre.x - span / 2) / span).rounded(.down), ((centre.y - span / 2) / span).rounded(.down))
    }

    /// A mesh cut into squares of this many metres, so that only those near the rider are drawn.
    static let square: Float = 64
    public struct Piece: Sendable { public var indices: Range<Int>, low, high: SIMD3<Float> }

    /// The corners of a mesh in the order of the squares, without triangles too small to throw a shadow that is seen (all sides under 0.3 m).
    public static func pieces(_ mesh: MeshData) -> (indices: [UInt32], pieces: [Piece]) {
        var squares: [SIMD2<Int32>: [Int]] = [:]
        for t in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
            let a = mesh.positions[Int(mesh.indices[t])], b = mesh.positions[Int(mesh.indices[t + 1])], c = mesh.positions[Int(mesh.indices[t + 2])]
            guard max(simd_distance_squared(a, b), simd_distance_squared(b, c), simd_distance_squared(a, c)) >= 0.09 else { continue }
            squares[SIMD2(Int32((a.x / square).rounded(.down)), Int32((a.z / square).rounded(.down))), default: []].append(t)
        }
        var indices: [UInt32] = [], pieces: [Piece] = []
        for (_, triangles) in squares.sorted(by: { ($0.key.x, $0.key.y) < ($1.key.x, $1.key.y) }) {
            let from = indices.count
            for t in triangles { indices += mesh.indices[t..<t + 3] }
            var low = SIMD3<Float>(repeating: .infinity), high = -low
            for i in indices[from...] { let p = mesh.positions[Int(i)]; low = simd_min(low, p); high = simd_max(high, p) }
            pieces.append(Piece(indices: from..<indices.count, low: low, high: high))
        }
        return (indices, pieces)
    }

    /// The values of the shader that draws the picture.
    public struct Params: Sendable {
        /// Across, along, sun: the frame. `w`: the span, 1 for things that the wind does not move, the metres of a full turn.
        public var across, along, sun: SIMD4<Float>
        /// The middle of what is shown (in `Frame.place`).
        public var centre: SIMD4<Float>
        public init(frame: Frame, centre: SIMD3<Float>, isRigid: Bool) {
            across = SIMD4(frame.across, ShadowRules.span)
            along = SIMD4(frame.along, isRigid ? 1 : 0)
            sun = SIMD4(frame.sun, ShadowRules.turn)
            self.centre = SIMD4(centre, 0)
        }
    }

    /// The Metal code (compiled at run time like `PictureShader`): `shadowThing` and `shadowMark` draw the things, `shadowCorner` and `shadowSmaller` the smaller copies.
    public static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Params { float4 across, along, sun, centre; };
    struct Mark { float4 position [[position]]; float3 place; };

    vertex Mark shadowThing(uint v [[vertex_id]], uint n [[instance_id]], const device float3 *points [[buffer(0)]], constant Params &p [[buffer(1)]]) {
        float3 world = points[v];
        Mark out;
        out.place = float3(dot(world, p.across.xyz), dot(world, p.along.xyz), dot(world, p.sun.xyz));
        float2 tile = floor((p.centre.xy - p.across.w / 2) / p.across.w) + float2(n & 1, n >> 1);
        // (Row 0 of the picture is the smallest value along: that is how the nodes of the materials count the rows of a texture that we draw.)
        float2 where = (out.place.xy / p.across.w - tile) * 2 - 1;
        out.position = float4(where.x, -where.y, 0.5 - (out.place.z - p.centre.z) / (p.sun.w * 2), 1);
        return out;
    }

    // Red and green: how far towards the sun, as an angle; blue: something is here; alpha: the wind does not move it.
    fragment float4 shadowMark(Mark in [[stage_in]], constant Params &p [[buffer(1)]]) {
        if (any(abs(in.place.xy - p.centre.xy) > p.across.w / 2)) discard_fragment();
        float angle = fract(in.place.z / p.sun.w) * 2 * M_PI_F;
        return float4(cos(angle) * 0.5 + 0.5, sin(angle) * 0.5 + 0.5, 1, p.along.w);
    }

    struct Corner { float4 position [[position]]; float2 uv; };
    vertex Corner shadowCorner(uint v [[vertex_id]]) {
        float2 uv = float2((v << 1) & 2, v & 2);
        return { float4(uv * 2 - 1, 0, 1), float2(uv.x, 1 - uv.y) };
    }

    // Each copy reads 4 x 4 pixels of the one before it, those in the middle more, so that no squares are seen.
    fragment float4 shadowSmaller(Corner in [[stage_in]], texture2d<float> larger [[texture(0)]]) {
        constexpr sampler smooth(filter::linear, address::repeat);
        float2 d = 0.75 / float2(larger.get_width(), larger.get_height());
        return (larger.sample(smooth, in.uv + d) + larger.sample(smooth, in.uv - d) + larger.sample(smooth, in.uv + float2(d.x, -d.y)) + larger.sample(smooth, in.uv + float2(-d.x, d.y))) / 4;
    }
    """

    /// The values that the app sets on every material with soft shadows: the picture, the frame, the spread, the wind (`WeatherChoice.grassSway`), and how much of its light a
    /// plant or house loses in a shadow: all that the lamp gives, or only the share of the sun where the sky lights it too (`skylight`), or it would be black.
    public enum Input: String, CaseIterable, Sendable { case softMap, softAcross, softAlong, softSun, softSpread, softWind, softDepth }

    static func declarations(_ isOn: Bool) -> String {
        !isOn ? "" : """
                asset inputs:softMap
                float3 inputs:softAcross = (1, 0, 0)
                float3 inputs:softAlong = (0, 0, 1)
                float3 inputs:softSun = (0, 1, 0)
                float inputs:softSpread = 0
                float inputs:softWind = 0
                float inputs:softDepth = 1

        """
    }

    /// The copy of the picture that is read first, to find out how far away the thing is.
    static let searchLevel: Float = 3
    /// How far (m) a thing must be away to throw a shadow: ground takes it from the foot on, a crown or a house not from its own parts.
    enum Taker { case ground, grass, thing
        var limits: (low: Float, high: Float) { self == .thing ? (3, 9) : (0.1, 0.7) }
        /// Blades of grass lie over each other many times, and plants and houses fill much of the picture: they get one look at a copy of a fixed size, not two and the wind.
        /// (Not the largest: a roof is in the picture itself, and read finely, the shadow of a branch on it falls apart into beads.)
        var level: Float? { self == .ground ? nil : 1.6 }
    }
}

extension ReflectionGraph.Builder {
    /// What the soft shadows leave of the light of the sun at a place of the world (`ShadowRules`), 0 ... 1. `away`: metres to the eye.
    mutating func softShade(_ p: (x: String, y: String, z: String), away: String, root: String, on taker: ShadowRules.Taker) -> String {
        func path(_ i: ShadowRules.Input) -> String { "\(root).inputs:\(i.rawValue)" }
        let world = vector("ND_combine3_vector3", ["float in1 -> \(p.x)", "float in2 -> \(p.y)", "float in3 -> \(p.z)"])
        func dot(_ b: inout Self, _ v: String, _ i: ShadowRules.Input, _ factor: Float) -> String {
            b.times(b.number("ND_dotproduct_vector3", ["float3 in1 -> \(v)", "float3 in2 -> \(path(i))"]), factor)
        }
        func look(_ b: inout Self, _ u: String, _ v: String, level: String) -> (x: String, y: String, is: String, rigid: String) {
            let place = b.add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> \(u)", "float in2 -> \(v)"]) + "out"
            let pixel = b.add("ND_RealityKitTexture2DLOD_vector4", [("float4", "out")], ["asset file -> \(path(.softMap))", "string u_wrap_mode = \"repeat\"", "string v_wrap_mode = \"repeat\"",
                                                                                        "string mip_filter = \"linear\"", "float2 texcoord -> \(place)", "float lod\(level)"]) + "out"
            let parts = b.add("ND_separate4_vector4", [("float", "outx"), ("float", "outy"), ("float", "outz"), ("float", "outw")], ["float4 in -> \(pixel)"])
            return (b.plus(b.times(parts + "outx", 2), -1), b.plus(b.times(parts + "outy", 2), -1), parts + "outz", parts + "outw")
        }
        // This place, as an angle; the difference to the angle in the picture is how far away the thing is (m, above 0: towards the sun).
        let turns = dot(&self, world, .softSun, 1 / ShadowRules.turn), angle = times(minus(turns, number("ND_floor_float", ["float in -> \(turns)"])), 2 * .pi)
        let cosine = number("ND_cos_float", ["float in -> \(angle)"]), sine = number("ND_sin_float", ["float in -> \(angle)"])
        func metres(_ b: inout Self, _ x: String, _ y: String) -> String {
            b.times(b.number("ND_atan2_float", ["float iny -> " + b.minus(b.times(y, cosine), b.times(x, sine)), "float inx -> " + b.plus(b.plus(b.times(x, cosine), b.times(y, sine)), 1e-5)]), ShadowRules.turn / (2 * .pi))
        }
        let u = dot(&self, world, .softAcross, 1 / ShadowRules.span), v = dot(&self, world, .softAlong, 1 / ShadowRules.span)
        func light(_ b: inout Self, _ found: (x: String, y: String, is: String, rigid: String)) -> String {
            let gate = b.number("ND_smoothstep_float", ["float in -> " + metres(&b, found.x, found.y), "float low = \(taker.limits.low)", "float high = \(taker.limits.high)"])
            let fade = b.plus(b.times(b.number("ND_smoothstep_float", ["float in -> \(away)", "float low = \(ShadowRules.fadeStart)", "float high = \(ShadowRules.fadeEnd)"]), -1), 1)
            let dark = b.times(b.times(found.is, gate), fade)
            return b.plus(b.times(taker == .thing ? b.times(dark, path(.softDepth)) : dark, -1), 1)
        }
        if let level = taker.level {
            let found = look(&self, u, v, level: " = \(level)")
            return light(&self, found)
        }
        let first = look(&self, u, v, level: " = \(ShadowRules.searchLevel)"), far = clamp(metres(&self, first.x, first.y), 0, 200)

        // The tree over this shadow leans in the wind (`PlantGraph`): its shadow moves with it, the more the higher the part that throws it.
        let sun = parts(path(.softSun)), height = clamp(times(far, sun.y), 0, 30), time = number("ND_time_float", [])
        func wave(_ b: inout Self, _ x: Float, _ z: Float, _ speed: Float) -> String {
            let there = b.plus(b.times(b.plus(p.x, b.times(far, sun.x)), x), b.times(b.plus(p.z, b.times(far, sun.z)), z))
            return b.number("ND_sin_float", ["float in -> " + b.plus(there, b.times(time, speed))])
        }
        let gust = plus(plus(times(wave(&self, 0.045, 0.03, -0.9), 0.6), times(wave(&self, -0.02, 0.07, -0.55), 0.4)), 0.4)
        let lean = times(times(times(times(height, height), 0.013), times(gust, path(.softWind))), clamp(plus(times(first.rigid, -4), 1), 0, 1))
        // (Where hardly anything is, the distance is a guess: nothing moves there.)
        let sure = number("ND_smoothstep_float", ["float in -> \(first.is)", "float low = 0.02", "float high = 0.2"])
        let moved = vector("ND_combine3_vector3", ["float in1 -> " + times(lean, sure), "float in2 = 0", "float in3 -> " + times(times(lean, sure), 0.4)])

        // The wider the edge, the smaller the copy.
        let width = plus(times(times(far, path(.softSpread)), 1 / (ShadowRules.pixel * 1.5)), 0.7)
        let level = clamp(times(number("ND_ln_float", ["float in -> \(width)"]), 1 / log(2)), 0, Float(ShadowRules.levels - 2))
        let second = look(&self, minus(u, dot(&self, moved, .softAcross, 1 / ShadowRules.span)), minus(v, dot(&self, moved, .softAlong, 1 / ShadowRules.span)), level: " -> \(level)")
        return light(&self, second)
    }
}

/// The material of houses and map objects with soft shadows on them: what a lit material with a picture and a glow of its own is without a graph.
public enum SunlitGraph {
    public static let materialPath = "/Root/Sunlit"
    /// The picture that takes the light of the sun and its brightness, the one that shines by itself and its brightness.
    public enum Input: String, CaseIterable, Sendable { case base, light, glow, glowLight }

    public static func usda() -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        func path(_ i: Input) -> String { "\(materialPath).inputs:\(i.rawValue)" }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        // (The nodes count the rows of a picture from the other end than the materials without a graph.)
        let place = b.add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> \(uv)outx", "float in2 -> " + b.plus(b.times(uv + "outy", -1), 1)]) + "out"
        func picture(_ i: Input, _ light: String) -> String {
            let pixel = b.add("ND_RealityKitTexture2D_color4", [("color4f", "out")], ["asset file -> \(path(i))", "string u_wrap_mode = \"repeat\"", "string v_wrap_mode = \"repeat\"",
                                                                                    "string mip_filter = \"linear\"", "int max_anisotropy = 4", "float2 texcoord -> \(place)"]) + "out"
            return b.colour("ND_multiply_color3FA", ["color3f in1 -> " + b.colour("ND_convert_color4_color3", ["color4f in -> \(pixel)"]), "float in2 -> \(light)"])
        }
        let position = b.parts(b.vector("ND_position_vector3", ["string space = \"world\""])), eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let away = b.number("ND_magnitude_vector3", ["float3 in -> " + b.vector("ND_combine3_vector3", [
            "float in1 -> " + b.minus(position.x, eye.x), "float in2 -> " + b.minus(position.y, eye.y), "float in3 -> " + b.minus(position.z, eye.z)])])
        let sunny = b.softShade(position, away: away, root: materialPath, on: .thing)
        let base = picture(.base, b.times(sunny, path(.light))), glow = picture(.glow, path(.glowLight))
        let surface = b.add("ND_realitykit_pbr_surfaceshader", [("token", "out")], ["color3f baseColor -> \(base)", "color3f emissiveColor -> \(glow)", "float roughness = 1",
                                                                                "float metallic = 0", "float specular = 0"]) + "out"
        return """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "Sunlit"
            {
                asset inputs:base
                float inputs:light = 1
                asset inputs:glow
                float inputs:glowLight = 1
        \(ShadowRules.declarations(true))        token outputs:mtlx:surface.connect = <\(surface)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
