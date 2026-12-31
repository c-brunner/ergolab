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

    /// The distances of every second pixel, small and close together (`written` / `apart` pack them): the shadows and the rays of the sun look at 20 places
    /// around each of theirs, and most of their time went by waiting for the memory of the whole depth. 16 bits, evenly spaced in the logarithm: 0.02 % of a distance up to
    /// 800 m (with less, flat ground far away gets dark dots), 0.06 % from there to 13 km; what is further away counts as sky.
    static let distances = packing + """
    fragment float pictureDistances(Corner in [[stage_in]], constant Params &p [[buffer(0)]], depth2d<float> depth [[texture(0)]]) {
        return written(p.projection.w / max(depth.read(uint2(in.position.xy) * 2) + p.projection.z, 1e-9));
    }
    """

    static let packing = """
    static float written(float metres) { float l = log2(metres * 10); return (l - max(l - 13, 0.0) * 0.75) / 14; }
    static float apart(float value) { float l = value * 14; return exp2(l + max(l - 13, 0.0) * 3) * 0.1; }
    static float4 apart(float4 values) { float4 l = values * 14; return exp2(l + max(l - 13, 0.0) * 3) * 0.1; }

    """

    public static let source = packing + """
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

    // Half size. x: how open (1) or enclosed (0) a place is, y: how much of the sun reaches it. `distances`: `pictureDistances`, its pixel q is the pixel 2 q of the depth.
    fragment float4 pictureContact(Corner in [[stage_in]], constant Params &p [[buffer(0)]], depth2d<float> depth [[texture(0)]], texture2d<float> distances [[texture(1)]]) {
        int2 whole = int2(depth.get_width(), depth.get_height()), own = int2(in.position.xy), halves = int2(distances.get_width(), distances.get_height());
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
        // (From the number of a pixel and its distance to its place.)
        float2 scale = float2(4, -4) / (p.projection.xy * float2(whole)), corner = float2(-1, 1) / p.projection.xy + 0.25 * scale;
        float2 first = float2(cos(turn * 1.5708), sin(turn * 1.5708));
        float free = 0, all = 0, within = 1 / (reach * reach);
        for (int cut = 0; cut < 2; cut++) {
            float2 way = cut ? float2(-first.y, first.x) : first;
            float3 along = float3(way.x, -way.y, 0), flat = along - v * dot(along, v), axis = normalize(cross(flat, v));
            float3 lean = n - axis * dot(n, axis);
            float weight = length(lean);
            if (weight < 1e-3) continue;
            float cosine = clamp(dot(lean, v) / weight, -1.0, 1.0), turned = sign(dot(flat, lean)), g = turned * acos(cosine), sine = turned * sqrt(1 - cosine * cosine);
            // (The surface itself is the lowest horizon.)
            float2 low = float2(-sine, sine), high = low, highest = low;
            for (int side = 0; side < 2; side++) for (int i = 0; i < 5; i++) {
                float s = (i + jitter) / 5;
                int2 q = own + int2(round(way * (side ? -0.5 : 0.5) * max(s * s * size, 2.0 * (i + 1))));
                if (any(q < 0) || any(q >= halves)) break;
                float away = apart(distances.read(uint2(q)).x);
                float3 d = float3((float2(q) * scale + corner) * away, -away) - here;
                float square = max(dot(d, d), 1e-8), one = rsqrt(square);
                // Things in front of the place, not at it, throw no shade on it; and far slopes are made of flat triangles: small bends are no corners.
                float counts = saturate(1 - square * within) * saturate(dot(d, n) * one * 8 - 0.5);
                float up = dot(d, v) * one, top = mix(low[side], up, counts);
                // Light comes in behind thin things: the horizon sinks again when nothing follows. (Or every blade of grass were a wall.)
                high[side] = top > high[side] ? top : up < highest[side] ? mix(high[side], top, 0.5) : high[side];
                highest[side] = max(highest[side], up);
            }
            // (The formula of the paper, 2 cos g + 2 h sin g - cos(2 h - g) for both sides, h below 0 on the second, with the cosines that are known already.)
            high = clamp(high, -1.0, 1.0);
            float2 h = acos(high), low2 = high * high, sines = high * sqrt(1 - low2);
            free += weight * (cosine * (2 - low2.x - low2.y) + sine * (h.x - h.y - sines.x + sines.y)) / 2;
            all += weight * (cosine + g * sine);
        }
        float shade = saturate(1 - free / max(all, 1e-4)), fade = 1 - smoothstep(p.look.y * 0.45, p.look.y, far);
        // (The first bit of shade counts most: that is where a thing meets the ground.)
        shade = 0.7 * (1 - exp(-5.4 * shade));
        return float4(1 - shade * fade, sunlit(depth, here, n, far, jitter, p), 0, 1);
    }
    """

    /// The part of the last pass that puts them on the picture.
    static let finish = packing + """
    // Averages the 4 x 4 pattern of the contact shadows over the surface of this pixel only: 1 / distance is even across a flat surface, so
    // what lies off the slope measured here belongs to another thing.
    static float3 grounded(float3 c, float2 uv, float far, depth2d<float> depth, texture2d<float> contact, texture2d<float> distances, constant Params &p) {
        constexpr sampler near(filter::nearest, address::clamp_to_edge);
        int2 whole = int2(depth.get_width(), depth.get_height()), pixel = clamp(int2(uv * float2(whole)), int2(1), whole - 2);
        float2 halves = float2(contact.get_width(), contact.get_height());
        // Four at a time. (The order of a gather: lower left, lower right, upper right, upper left.)
        float2 at = float2(pixel / 2) / halves, two = 2 / halves;
        float4 opens[4];
        for (int k = 0; k < 4; k++) opens[k] = contact.gather(near, at + two * float2(k & 1, k >> 1));
        // (Nothing near takes any light, as on most of the picture: the colour stays, whatever the weights.)
        if (p.contact.y <= 0 && all(min(min(opens[0], opens[1]), min(opens[2], opens[3])) == 1)) return c;
        float middle = depth.read(uint2(pixel));
        float l = middle - depth.read(uint2(pixel - int2(1, 0))), r = depth.read(uint2(pixel + int2(1, 0))) - middle;
        float t = middle - depth.read(uint2(pixel - int2(0, 1))), b = depth.read(uint2(pixel + int2(0, 1))) - middle;
        float2 slope = float2(abs(l) < abs(r) ? l : r, abs(t) < abs(b) ? t : b);
        float2 sum = 0;
        float total = 0;
        for (int k = 0; k < 4; k++) {
            float2 here = at + two * float2(k & 1, k >> 1), from = float2((pixel / 2 + int2(k & 1, k >> 1) * 2) * 2 - pixel);
            float4 plane = middle + p.projection.z + slope.x * (from.x + float4(-2, 0, 0, -2)) + slope.y * (from.y + float4(0, 0, -2, -2));
            float4 off = (apart(distances.gather(near, here)) * max(plane, 1e-9) / p.projection.w - 1) * 60, weight = 1 / (1 + off * off) + 1e-4;
            sum += float2(dot(opens[k], weight), p.contact.y > 0 ? dot(contact.gather(near, here, int2(0), component::y), weight) : dot(weight, 1));
            total += dot(weight, 1);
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
