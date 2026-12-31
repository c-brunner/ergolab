// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The effects on the finished picture ("Picture effects"): soft shadows where things meet (ambient occlusion from the depth of every pixel), rays of
/// the sun past ridges and trees, a little more contrast, and smoothing of the edges. RealityKit gives the depth only without its own
/// edge smoothing, so the last step does that itself.
///
/// The Metal code is a text that the app compiles when it starts: the Metal compiler is a separate download of Xcode that neither this project's CI nor
/// every Mac has. The tests compile and run it.
public enum PictureShader {
    /// What changes from frame to frame. The layout is the one of `Params` in the Metal code.
    public struct Params: Sendable, Equatable {
        /// `x`, `y`: scale of the projection; `z`, `w`: distance = w / (depth + z).
        public var projection = SIMD4<Float>(1, 1, 0, 0.3)
        /// Direction to the sun in the space of the camera (looks along -z), and the strength of the rays.
        public var sun = SIMD4<Float>(0, 0, 1, 0)
        public var sunColour = SIMD4<Float>(1, 0.9, 0.7, 0)
        /// Strength of the contact shadows, the distance (m) where they have faded out, grain and green of the last pass (`setGrading`).
        public var look = SIMD4<Float>(1, 160, 0, 0)
        /// From the space of the camera now to its space a shutter time ago, for the blur (`CameraMovement.before`; the lens is `projection` both times).
        public var before = matrix_identity_float4x4
        /// Where the rider stands, in the space of the camera, and half the width (m) of the wheels or shoes on the ground; below 0: a ball of
        /// this radius (m), for the handlebar. The rider is not blurred.
        public var rider = SIMD4<Float>(0, 0, -3, 0)
        /// Free values of each pass; `x` of `contact` and `rays`: how strong (0 = off); `y` of `contact`: how much light
        /// the short shadows of the sun take away (0 = none). `blur`: the longest smear as a share of the
        /// shorter side of the picture (0 = off), and the turn from the camera to the rider (imaginary part, the real one is not below 0). `grade` and `shade`: `setGrading`; `air`: `setAir`.
        public var contact = SIMD4<Float>(1, 0, 0, 0), rays = SIMD4<Float>(1, 0, 0, 0), blur = SIMD4<Float>.zero, grade = SIMD4<Float>.zero, shade = SIMD4<Float>.zero, air = SIMD4<Float>.zero
        public init() {}

        public mutating func setProjection(_ m: simd_float4x4) {
            projection = SIMD4(m.columns.0.x, m.columns.1.y, m.columns.2.z, m.columns.3.z)
        }

        /// How strong the rays are: nothing with the sun far behind the rider, under a grey sky, in rain or below the horizon; strongest when it stands
        /// low, more with mist in the valley, hardly anything at noon.
        public static func rays(sunElevation: Double, visibility: Float, towardSun: Float, isDry: Bool = true, mist: Float = 0) -> Float {
            guard sunElevation > -2, visibility > 0.45, towardSun > -0.4, isDry else { return 0 }
            let low = 1 - 0.92 * smoothstep(8, 50, Float(sunElevation)), rise = Float(min(max((sunElevation + 2) / 4, 0), 1))
            let clear = min((visibility - 0.45) / 0.4, 1)
            return 0.8 * low * rise * clear * (1 + 0.5 * mist) * smoothstep(-0.4, 0.3, towardSun)
        }

        /// The place and the air for the rays (`SunRays`).
        public mutating func setAir(_ air: SunRays.Air) {
            // (The length of the direction carries the distance.)
            self.air = SIMD4(air.up * max(air.ridge, 1), air.height)
            (rays.y, rays.z, rays.w) = (air.shade, air.place.x, air.place.y)
            sunColour.w = air.clouds
        }
    }

    /// The passes in the order in which they run: the distances at half size, the shadows and rays on small pictures, `finish` puts them on the picture and smooths the edges, then
    /// the blur. The colours (`ColourGrading`) belong to the last of the two: every pass over the whole picture costs the graphics chip its memory traffic once more. Each is compiled by itself (`source(of:)`), so that a mistake in one does not stop the others.
    public enum Pass: String, CaseIterable, Sendable { case distances = "pictureDistances", contact = "pictureContact", rays = "pictureRays", raysSoft = "pictureRaysSoft", finish = "pictureFinish", finishGraded = "pictureFinishGraded", blur = "pictureBlur", blurGraded = "pictureBlurGraded" }

    public static func source(of pass: Pass) -> String {
        switch pass {
        case .distances: common + ContactShadows.distances
        case .contact: common + ContactShadows.source
        case .rays: common + SunRays.source
        case .raysSoft: common + SunRays.soft
        case .finish: common + ContactShadows.finish + SunRays.lay + finish(graded: false)
        case .finishGraded: common + ColourGrading.source + ContactShadows.finish + SunRays.lay + finish(graded: true)
        case .blur: common + MotionBlur.source + MotionBlur.plain
        case .blurGraded: common + ColourGrading.source + MotionBlur.source + MotionBlur.graded
        }
    }

    /// What every pass can use.
    static let common = """
    #include <metal_stdlib>
    using namespace metal;

    struct Params {
        float4 projection, sun, sunColour, look;
        float4x4 before;
        float4 rider, contact, rays, blur, grade, shade, air;
    };
    struct Corner { float4 position [[position]]; float2 uv; };

    vertex Corner pictureCorner(uint i [[vertex_id]]) {
        float2 q = float2((i << 1) & 2, i & 2);
        Corner c;
        c.position = float4(q * 2 - 1, 0, 1);
        c.uv = float2(q.x, 1 - q.y);
        return c;
    }

    static float metres(depth2d<float> depth, float2 uv, constant Params &p) {
        constexpr sampler near(filter::nearest, address::clamp_to_edge);
        return p.projection.w / max(depth.sample(near, uv) + p.projection.z, 1e-9);
    }

    // The place of a pixel in the space of the camera. The pixel is read by its number and stands for its own middle: a sampler asked for a place on the
    // border of two pixels takes one or the other from row to row, and flat ground got dark lines.
    static float3 place(depth2d<float> depth, int2 pixel, constant Params &p) {
        int2 size = int2(depth.get_width(), depth.get_height());
        pixel = clamp(pixel, int2(0), size - 1);
        float d = p.projection.w / max(depth.read(uint2(pixel)) + p.projection.z, 1e-9);
        float2 uv = (float2(pixel) + 0.5) / float2(size);
        return float3((uv.x * 2 - 1) * d / p.projection.x, (1 - uv.y * 2) * d / p.projection.y, -d);
    }

    // (A fixed pattern of angles that a blur over 4 x 4 pixels removes again.)
    static float pattern(float2 pixel) {
        const float order[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
        uint2 q = uint2(pixel) & 3;
        return order[q.y * 4 + q.x] / 16;
    }

    """

    static func finish(graded: Bool) -> String { """
    static float light(float3 c) { return sqrt(dot(c, float3(0.299, 0.587, 0.114))); }

    // The picture with softened stairs along its edges.
    static float3 smoothed(texture2d<float> picture, float2 uv) {
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        float2 texel = 1 / float2(picture.get_width(), picture.get_height());
        float3 middle = picture.sample(smooth, uv).rgb;
        float m = light(middle);
        float n = light(picture.sample(smooth, uv + float2(0, -texel.y)).rgb), s = light(picture.sample(smooth, uv + float2(0, texel.y)).rgb);
        float w = light(picture.sample(smooth, uv + float2(-texel.x, 0)).rgb), e = light(picture.sample(smooth, uv + float2(texel.x, 0)).rgb);
        float low = min(m, min(min(n, s), min(w, e))), high = max(m, max(max(n, s), max(w, e)));
        float step = high - low;
        if (step < max(0.04, high * 0.1)) return middle;
        float nw = light(picture.sample(smooth, uv - texel).rgb), se = light(picture.sample(smooth, uv + texel).rgb);
        float ne = light(picture.sample(smooth, uv + float2(texel.x, -texel.y)).rgb), sw = light(picture.sample(smooth, uv + float2(-texel.x, texel.y)).rgb);
        // The edge runs across the change of light; average along it.
        float2 change = float2((ne + 2 * e + se) - (nw + 2 * w + sw), (sw + 2 * s + se) - (nw + 2 * n + ne));
        float strength = length(change);
        if (strength < 1e-4) return middle;
        float2 along = float2(-change.y, change.x) / strength;
        along /= max(abs(along.x), abs(along.y));
        float3 near = (picture.sample(smooth, uv + along * texel * 0.5).rgb + picture.sample(smooth, uv - along * texel * 0.5).rgb) * 0.5;
        float2 stretch = abs(along.x) > abs(along.y) ? float2(sign(along.x) * min(1 / max(abs(along.y), 0.125), 8.0), sign(along.y))
                                                     : float2(sign(along.x), sign(along.y) * min(1 / max(abs(along.x), 0.125), 8.0));
        float3 wide = near * 0.5 + (picture.sample(smooth, uv + stretch * texel * 0.35).rgb + picture.sample(smooth, uv - stretch * texel * 0.35).rgb) * 0.25;
        float l = light(wide);
        return l < low || l > high ? near : wide;
    }

    fragment float4 \(graded ? Pass.finishGraded.rawValue : Pass.finish.rawValue)(Corner in [[stage_in]], constant Params &p [[buffer(0)]], depth2d<float> depth [[texture(0)]],
                                  texture2d<float> picture [[texture(1)]], texture2d<float> contact [[texture(2)]], texture2d<float> rays [[texture(3)]],
                                  texture2d<float> distances [[texture(4)]]) {
        float3 c = smoothed(picture, in.uv);
        float far = metres(depth, in.uv, p);
        if (far < p.look.y && p.contact.x > 0) c = grounded(c, in.uv, far, depth, contact, distances, p);
        if (p.rays.x > 0) c = withRays(c, in.uv, in.position.xy, far, rays, p);
        return float4(\(graded ? "graded(c, in, p)" : "saturate(c)"), 1);
    }
    """ }
}
