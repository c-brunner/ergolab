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
        /// Strength of the contact shadows, the distance (m) where they have faded out, contrast, saturation.
        public var look = SIMD4<Float>(1, 160, 0.06, 1.06)
        public init() {}

        public mutating func setProjection(_ m: simd_float4x4) {
            projection = SIMD4(m.columns.0.x, m.columns.1.y, m.columns.2.z, m.columns.3.z)
        }

        /// How strong the rays are: nothing with the sun behind the rider, under a grey sky or below the horizon; strongest when it stands low.
        public static func rays(sunElevation: Double, visibility: Float, towardSun: Float) -> Float {
            guard sunElevation > -2, visibility > 0.45, towardSun > 0 else { return 0 }
            let low = Float(1 - 0.6 * min(max((sunElevation - 8) / 40, 0), 1)), rise = Float(min(max((sunElevation + 2) / 4, 0), 1))
            let clear = min((visibility - 0.45) / 0.4, 1)
            return 0.55 * low * rise * clear * smoothstep(0.2, 0.75, towardSun)
        }
    }

    public static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Params { float4 projection; float4 sun; float4 sunColour; float4 look; };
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

    // Half size: how open (1) or enclosed (0) a place is.
    fragment float4 pictureContact(Corner in [[stage_in]], constant Params &p [[buffer(0)]], depth2d<float> depth [[texture(0)]]) {
        float2 whole = float2(depth.get_width(), depth.get_height());
        // (Not on the rim: a neighbour is needed on every side.)
        int2 pixel = clamp(int2(in.position.xy) * 2, int2(1), int2(whole) - 2);
        float2 middle = (float2(pixel) + 0.5) / whole;
        float3 here = place(depth, pixel, p);
        float far = -here.z;
        if (far > p.look.y) return 1;
        // The direction of the surface, from the nearer neighbour on each axis (so that edges do not bend it).
        float3 l = here - place(depth, pixel - int2(1, 0), p), r = place(depth, pixel + int2(1, 0), p) - here;
        float3 t = here - place(depth, pixel - int2(0, 1), p), b = place(depth, pixel + int2(0, 1), p) - here;
        float3 n = normalize(cross(abs(b.z) < abs(t.z) ? b : t, abs(r.z) < abs(l.z) ? r : l));
        // Close by the reach is that of a foot on the road; further away larger, or nothing would be seen of it.
        float reach = clamp(far * 0.22, 0.7, 8.0);
        float size = clamp(reach * p.projection.y * 0.5 / far, 0.004, 0.12);
        float aspect = whole.y / whole.x;
        float turn = pattern(in.position.xy) * 6.2832, shade = 0;
        const int count = 12;
        for (int i = 0; i < count; i++) {
            float s = (i + 0.5) / count, a = turn + i * 2.39996;
            float2 uv = middle + float2(cos(a) * aspect, sin(a)) * size * sqrt(s);
            if (any(uv < 0) || any(uv > 1)) continue;
            float3 v = place(depth, int2(uv * whole), p) - here;
            float d = length(v);
            // Far slopes are made of flat triangles: small bends between them are no corners.
            float close = d / (reach * 1.6);
            shade += max(dot(v, n) / max(d, 1e-4) - 0.1, 0.0) * saturate(1 - close * close);
        }
        float fade = 1 - smoothstep(p.look.y * 0.45, p.look.y, far);
        return 1 - min(shade / count * 5.0, 0.6) * fade;          // (never black: some light gets everywhere)
    }

    // Quarter size: the bright sky between a pixel and the sun.
    fragment float4 pictureRays(Corner in [[stage_in]], constant Params &p [[buffer(0)]], depth2d<float> depth [[texture(0)]],
                                texture2d<float> picture [[texture(1)]]) {
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        if (p.sun.w <= 0 || p.sun.z >= -0.05) return 0;
        float2 ndc = p.sun.xy / -p.sun.z * p.projection.xy;
        float2 sun = float2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5);
        float aspect = float(depth.get_width()) / depth.get_height();
        float light = 0, total = 0;
        const int count = 24;
        for (int i = 0; i < count; i++) {
            float s = (i + pattern(in.position.xy)) / count;
            float2 uv = mix(in.uv, sun, s * 0.92);
            float weight = 1 - 0.6 * s;
            total += weight;
            // Outside of the picture the edge stands for what is there: else a sun just past the edge would leave a dark rim.
            uv = clamp(uv, 0.002, 0.998);
            if (metres(depth, uv, p) < 90000) continue;
            float3 c = picture.sample(smooth, uv).rgb;
            float near = exp(-length((uv - sun) * float2(aspect, 1)) * 5.5);
            light += weight * near * smoothstep(0.15, 0.9, dot(c, float3(0.3, 0.6, 0.1)));
        }
        return light / total * p.sun.w;
    }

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

    fragment float4 pictureFinish(Corner in [[stage_in]], constant Params &p [[buffer(0)]], depth2d<float> depth [[texture(0)]],
                                  texture2d<float> picture [[texture(1)]], texture2d<float> contact [[texture(2)]], texture2d<float> rays [[texture(3)]]) {
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        constexpr sampler near(filter::nearest, address::clamp_to_edge);
        float3 c = smoothed(picture, in.uv);
        float far = metres(depth, in.uv, p);
        if (far < p.look.y) {
            // Averages the pattern of the contact shadows, but not across the edge of a thing.
            float2 texel = 1 / float2(contact.get_width(), contact.get_height());
            float sum = 0, total = 0;
            for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) {
                float2 uv = in.uv + (float2(x, y) - 1.5) * texel;
                float weight = 1 / (0.02 + abs(metres(depth, uv, p) - far) / far);
                sum += contact.sample(near, uv).r * weight;
                total += weight;
            }
            c *= mix(1.0, sum / total, p.look.x);
        }
        c += rays.sample(smooth, in.uv).r * p.sunColour.rgb;
        // A little contrast around a middle grey, a little more colour.
        float3 bent = c * c * (3 - 2 * c);
        c = mix(c, bent, float3(p.look.z));
        c = mix(float3(dot(c, float3(0.2126, 0.7152, 0.0722))), c, p.look.w);
        return float4(saturate(c), 1);
    }
    """
}
