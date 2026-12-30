// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// The colours of the finished picture. The last pass of the picture effects (`PictureShader`); the numbers come from `GradingLook`.
///
/// Formulas and no table of colours (a 3D texture): a table of 32 steps a side in 8 bits would bring bands of its own into the sky, would have to be made and
/// uploaded again while one look goes over into the next, and white and grey would only nearly stay what they are. The curve costs a few multiplications.
public enum ColourGrading {
    public static let source = """
    fragment float4 pictureGrade(Corner in [[stage_in]], constant Params &p [[buffer(0)]], texture2d<float> picture [[texture(0)]]) {
        // (The picture is as large as the target: its own pixel, no filter.)
        float3 c = saturate(picture.read(uint2(in.position.xy)).rgb);
        // The texture gives amounts of light; the curve works on how bright they look.
        float3 x = sqrt(c);
        x += x * (1 - x) * mix(p.grade.xyz, p.shade.xyz, x);
        // More colour only for dull tones: not for what is colourful already, not for greens, and less towards the ends, so that no channel is cut off.
        float high = max3(x.r, x.g, x.b), low = min3(x.r, x.g, x.b), green = saturate(4 * (x.g - max(x.r, x.b))), more = p.grade.w;
        if (more > 0) more *= (1 - (high - low)) * saturate(4 * min(1 - high, low)) * (1 - green);
        more -= p.look.w * green;
        float grey = dot(x, float3(0.299, 0.587, 0.114));
        x = grey + (x - grey) * (1 + more);
        // The corners a little darker; the middle, where one looks, stays.
        float2 away = in.uv * 2 - 1;
        float corner = dot(away, away) * 0.5;
        x *= 1 - p.shade.w * corner * corner;
        // Less than one step of the 8 bit picture, fixed to the screen: breaks the bands of the sky and does not flicker.
        float grain = fract(52.9829189 * fract(dot(floor(in.position.xy), float2(0.06711056, 0.00583715)))) - 0.5;
        x = saturate(x + grain * 0.9 * p.look.z);
        return float4(x * x, 1);
    }
    """
}
