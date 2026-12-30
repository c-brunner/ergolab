// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Soft shadows where things meet: ambient occlusion from the depth of every pixel. A pass of the picture effects (`PictureShader`).
public enum ContactShadows {
    public static let source = """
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
    """
}
