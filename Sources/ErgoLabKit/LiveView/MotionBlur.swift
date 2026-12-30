// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Things that move past fast are smeared a little. A pass of the picture effects (`PictureShader`), after the shadows and rays are in. (Neutral: not built, so not run.)
public enum MotionBlur {
    /// Whether there is anything to run.
    public static let isBuilt = false
    public static let source = """
    fragment float4 pictureBlur(Corner in [[stage_in]], constant Params &p [[buffer(0)]], depth2d<float> depth [[texture(0)]], texture2d<float> picture [[texture(1)]]) {
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        return picture.sample(smooth, in.uv);
    }
    """
}
