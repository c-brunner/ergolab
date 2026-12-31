// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// What makes things stand on the ground, from the depth of every pixel (a pass of the picture effects, `PictureShader`): soft shade where surfaces meet
/// (horizon based ambient occlusion, after the formulas of Jimenez et al., "Practical Realtime Strategies for Accurate Indirect Occlusion", 2016), and close to the rider the short shadow a thing throws where it touches the ground (a march towards the sun).
public enum ContactShadows {
    /// How much of the light the short shadows take away: that of the sun, so nothing at night, in fog, under closed cloud, in a tunnel or in the
    /// shade of a mountain (`open` = 0). Nothing either with shadow maps on: those draw the same shadow already.
    public static func sun(environment: LiveEnvironment, hasShadowMaps: Bool, tunnelDark: Double, open: Float) -> Float {
        guard !hasShadowMaps else { return 0 }
        return SunLight.shadowShare(environment: environment) * Float(1 - min(max(tunnelDark, 0), 1)) * open
    }

    public static let source = """
    // How much of the sun reaches a place: a walk towards it through the depth. A pixel on the way counts when its surface lies in front of the walk,
    // but not far in front (what hangs there is not known), and stands out of the plane of the place: flat ground can never shade itself.
    static float sunlit(depth2d<float> depth, float3 here, float3 n, float far, float jitter, constant Params &p) {
        float share = p.contact.y * (1 - smoothstep(18.0, 30.0, far)) * smoothstep(0.02, 0.12, dot(n, p.sun.xyz));
        if (share < 0.01) return 1;
        float2 whole = float2(depth.get_width(), depth.get_height());
        float reach = clamp(far * 0.12, 0.45, 1.5), thick = max(0.25, far * 0.03), lift = 0.01 + far * 0.002;
        const int count = 12;
        for (int i = 0; i < count; i++) {
            // (Short steps first: the foot of a thing is what counts.)
            float t = (i + jitter) / count;
            t *= sqrt(t);
            float3 q = here + p.sun.xyz * reach * t;
            if (q.z > -0.1) break;
            float2 uv = float2(q.x * p.projection.x, -q.y * p.projection.y) / -q.z * 0.5 + 0.5;
            if (any(uv < 0) || any(uv >= 1)) break;
            float3 there = place(depth, int2(uv * whole), p);
            float front = there.z - q.z;
            if (front > 0 && front < thick && dot(there - here, n) > lift) return 1 - share * (1 - smoothstep(0.35, 1.0, t));
        }
        return 1;
    }

    // Half size. x: how open (1) or enclosed (0) a place is, y: how much of the sun reaches it, z and w: its distance as a share of look.y in two
    // bytes, so that the last pass knows which of these places belong to the surface of its pixel.
    fragment float4 pictureContact(Corner in [[stage_in]], constant Params &p [[buffer(0)]], depth2d<float> depth [[texture(0)]]) {
        int2 whole = int2(depth.get_width(), depth.get_height());
        // (Not on the rim: a neighbour is needed on every side.)
        int2 pixel = clamp(int2(in.position.xy) * 2, int2(1), whole - 2);
        float3 here = place(depth, pixel, p);
        float far = -here.z;
        if (far > p.look.y) return 1;
        // The direction of the surface, from the nearer neighbour on each axis (so that edges do not bend it).
        float3 l = here - place(depth, pixel - int2(1, 0), p), r = place(depth, pixel + int2(1, 0), p) - here;
        float3 t = here - place(depth, pixel - int2(0, 1), p), b = place(depth, pixel + int2(0, 1), p) - here;
        float3 n = normalize(cross(abs(b.z) < abs(t.z) ? b : t, abs(r.z) < abs(l.z) ? r : l)), v = normalize(-here);
        // Close by the reach is that of a foot on the road; further away larger, or nothing would be seen of it.
        float metre = p.projection.y * 0.5 * whole.y / far, reach = clamp(far * 0.15, 0.6, 6.0);
        float size = clamp(reach * metre, 10.0, whole.y * 0.08);
        reach = min(reach, size / metre * 1.1);
        float turn = pattern(in.position.xy), jitter = fract(turn * 7) + 0.03;       // (the 16 pairs lie evenly)
        // Two cuts through the eye and the place. In each the highest thing on both sides says how much of the sky above the surface is left.
        float free = 0, all = 0;
        for (int cut = 0; cut < 2; cut++) {
            float a = (turn + cut) * 1.5708;
            float2 way = float2(cos(a), sin(a));
            float3 along = float3(way.x, -way.y, 0), flat = along - v * dot(along, v), axis = normalize(cross(flat, v));
            float3 lean = n - axis * dot(n, axis);
            float weight = length(lean);
            if (weight < 1e-3) continue;
            float g = sign(dot(flat, lean)) * acos(clamp(dot(lean, v) / weight, -1.0, 1.0));
            // (The surface itself is the lowest horizon.)
            float2 low = float2(cos(g + 1.5708), cos(g - 1.5708)), high = low, highest = low;
            for (int side = 0; side < 2; side++) for (int i = 0; i < 5; i++) {
                float s = (i + jitter) / 5;
                int2 q = pixel + int2(round(way * (side ? -1.0 : 1.0) * max(s * s * size, 2.0 * (i + 1))));
                if (any(q < 0) || any(q >= whole)) break;
                float3 d = place(depth, q, p) - here;
                float distance = max(length(d), 1e-4), close = distance / reach;
                // Things in front of the place, not at it, throw no shade on it; and far slopes are made of flat triangles: small bends are no corners.
                float counts = saturate(1 - close * close) * saturate(dot(d, n) / distance * 8 - 0.5);
                float up = dot(d, v) / distance, top = mix(low[side], up, counts);
                // Light comes in behind thin things: the horizon sinks again when nothing follows. (Or every blade of grass were a wall.)
                high[side] = top > high[side] ? top : up < highest[side] ? mix(high[side], top, 0.5) : high[side];
                highest[side] = max(highest[side], up);
            }
            float2 h = float2(acos(clamp(high.x, -1.0, 1.0)), -acos(clamp(high.y, -1.0, 1.0)));
            free += weight * (2 * cos(g) + 2 * (h.x + h.y) * sin(g) - cos(2 * h.x - g) - cos(2 * h.y - g)) / 4;
            all += weight * (cos(g) + g * sin(g));
        }
        float shade = saturate(1 - free / max(all, 1e-4)), fade = 1 - smoothstep(p.look.y * 0.45, p.look.y, far);
        // (The first bit of shade counts most: that is where a thing meets the ground.)
        shade = 0.7 * (1 - exp(-5.4 * shade));
        float bytes = far / p.look.y * 255;
        return float4(1 - shade * fade, sunlit(depth, here, n, far, jitter, p), floor(bytes) / 255, fract(bytes));
    }
    """

    /// The part of the last pass that puts them on the picture.
    static let finish = """
    // Averages the 4 x 4 pattern of the contact shadows over the surface of this pixel only: 1 / distance is even across a flat surface, so
    // what lies off the slope measured here belongs to another thing.
    static float3 grounded(float3 c, float2 uv, float far, depth2d<float> depth, texture2d<float> contact, constant Params &p) {
        int2 whole = int2(depth.get_width(), depth.get_height()), pixel = clamp(int2(uv * float2(whole)), int2(1), whole - 2);
        int2 last = int2(contact.get_width(), contact.get_height()) - 1;
        float middle = depth.read(uint2(pixel));
        float l = middle - depth.read(uint2(pixel - int2(1, 0))), r = depth.read(uint2(pixel + int2(1, 0))) - middle;
        float t = middle - depth.read(uint2(pixel - int2(0, 1))), b = depth.read(uint2(pixel + int2(0, 1))) - middle;
        float2 slope = float2(abs(l) < abs(r) ? l : r, abs(t) < abs(b) ? t : b);
        float2 sum = 0;
        float total = 0;
        for (int y = -1; y < 3; y++) for (int x = -1; x < 3; x++) {
            int2 q = clamp(pixel / 2 + int2(x, y), int2(0), last);
            float4 one = contact.read(uint2(q));
            float there = (one.z + one.w / 255) * p.look.y;
            float wanted = p.projection.w / max(middle + dot(slope, float2(q * 2 - pixel)) + p.projection.z, 1e-9);
            float off = (there / wanted - 1) * 60, weight = 1 / (1 + off * off) + 1e-4;
            sum += one.xy * weight;
            total += weight;
        }
        float2 light = mix(float2(1), sum / total, p.look.x * p.contact.x);
        // Light thrown back and forth in a corner takes on the colour of the things there: bright and coloured ones lose less.
        float3 open = max(float3(light.x), ((light.x * (2.0404 * c - 0.3324) + (0.6417 - 4.7951 * c)) * light.x + (2.7552 * c + 0.6903)) * light.x);
        // The shade of the sun keeps the light of the sky, a little of its blue. (Never black: some light gets everywhere.)
        // Where little of the sky is left there is little sun to lose: a meadow would get dark twice.
        float lost = (1 - light.y) * light.x * light.x;
        return c * max(open * (1 - lost * float3(1, 0.95, 0.86)), float3(0.22, 0.23, 0.25));
    }

    """
}
