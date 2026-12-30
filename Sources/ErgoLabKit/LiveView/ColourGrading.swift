// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// The colours of the finished picture. The last pass of the picture effects (`PictureShader`).
public enum ColourGrading {
    public static let source = """
    fragment float4 pictureGrade(Corner in [[stage_in]], constant Params &p [[buffer(0)]], texture2d<float> picture [[texture(0)]]) {
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        float3 c = picture.sample(smooth, in.uv).rgb;
        // A little contrast around a middle grey, a little more colour.
        float3 bent = c * c * (3 - 2 * c);
        c = mix(c, bent, float3(p.look.z));
        c = mix(float3(dot(c, float3(0.2126, 0.7152, 0.0722))), c, p.look.w);
        return float4(saturate(c), 1);
    }
    """
}
