// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Rays of the sun past ridges and trees. A pass of the picture effects (`PictureShader`).
public enum SunRays {
    public static let source = """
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
    """
}
