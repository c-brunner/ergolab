// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Light of the sun in the air: thin haze that glows towards a low sun, with the dark beams of ridges, trees and clouds in it. Two passes of the picture
/// effects (`PictureShader`) at quarter size: the light along each line of sight, then a blur that keeps the edges of things.
///
/// The points of one line of sight have their ways to the sun on one and the same line of the picture. So one walk along that line serves all of them: a
/// thing at depth `d` met there shades the part of the line of sight between `d` and `d` plus its thickness, both times a share that falls towards the sun.
public enum SunRays {
    /// What the passes need to know of the place, beside the sun: goes into the free values of `Params`.
    public struct Air: Sendable, Equatable {
        /// The direction up, in the space of the camera.
        public var up = SIMD3<Float>(0, 1, 0)
        /// The eye above the floor of the valley, as a share of the height in which the haze thins out.
        public var height: Float = 0
        /// How far (m) the eye is below the shadow of the mountains between it and the sun, square to the light; far below zero: in the sun.
        public var shade: Float = -10_000
        /// How far away (m) the mountain is that throws this shadow: the air behind it, towards the sun, does not lie in it.
        public var ridge: Float = 1000
        /// How strong the beams between clouds are, 0 ... 1, and the place of the eye in their pattern (0 ..< 1).
        public var clouds: Float = 0
        public var place = SIMD2<Float>.zero
        public init() {}
    }

    /// Metres in which the haze thins out upwards (to a third), and after which the pattern of the clouds repeats.
    public static let thickness = 350.0
    static let period = 4800.0

    /// Beams between clouds: only when there are both clouds and gaps.
    public static func clouds(_ sky: SkyConditions) -> Float {
        guard !sky.hasObjectHaze else { return 0 }
        return smoothstep(0.1, 0.4, Float(sky.cloudCover)) * (1 - smoothstep(0.7, 0.9, Float(sky.cloudCover)))
    }

    /// Two directions square to the light: to the side, and upwards.
    static func across(sun: SIMD3<Double>) -> (side: SIMD3<Double>, above: SIMD3<Double>) {
        let flat = SIMD3(sun.z, 0, -sun.x), length = simd_length(flat)
        let side = length > 1e-4 ? flat / length : SIMD3(1, 0, 0)
        return (side, simd_cross(sun, side) * (simd_cross(sun, side).y < 0 ? -1 : 1))
    }

    /// The place of the eye in the pattern of the clouds. (Taken here, where the numbers are exact far from the start of the course too.)
    public static func place(eye: SIMD3<Double>, sun: SIMD3<Double>) -> SIMD2<Float> {
        let (side, above) = across(sun: sun)
        func share(_ metres: Double) -> Float { let s = metres / period; return Float(s - s.rounded(.down)) }
        return SIMD2(share(simd_dot(eye, side)), share(simd_dot(eye, above)))
    }

    /// The floor of the valley around a place: the lowest ground within about 2 km.
    public static func floor(around place: SIMD3<Double>, heightAt: (_ east: Double, _ north: Double) -> Double?) -> Double? {
        var lowest: Double?
        for i in -3...3 {
            for j in -3...3 {
                if let ground = heightAt(place.x + Double(i) * 650, -place.z + Double(j) * 650) { lowest = min(lowest ?? ground, ground) }
            }
        }
        return lowest
    }

    /// Where the shadow of the mountains towards the sun ends: metres along the direction square to the light and upwards (`across`), and how far away the
    /// mountain is that throws it. `nil`: nothing known.
    public static func shadowEdge(from place: SIMD3<Double>, sun: SIMD3<Double>, heightAt: (_ east: Double, _ north: Double) -> Double?) -> SIMD2<Double>? {
        let flat = max((sun.x * sun.x + sun.z * sun.z).squareRoot(), 0.05), above = across(sun: sun).above
        var edge: SIMD2<Double>?, step = 250.0
        while step < 16_000 {
            let p = place + SIMD3(sun.x, 0, sun.z) / flat * step
            if let ground = heightAt(p.x, -p.z) {
                let top = simd_dot(SIMD3(p.x, ground, p.z), above)
                if top > edge?.x ?? -.infinity { edge = SIMD2(top, step) }
            }
            step *= 1.18
        }
        return edge
    }

    /// Looks for valley and mountains now and then (some 75 heights), and lets what it found come in softly.
    public struct Surroundings: Sendable {
        private var looked: SIMD3<Double>?, sun = SIMD3<Double>.zero, tiles = 0
        private var floor: Double?, edge: SIMD2<Double>?, foundFloor: Double?, foundEdge: SIMD2<Double>?
        public init() {}

        /// `tiles`: how many pieces of terrain have come; with more of them it looks again.
        public mutating func air(eye: SIMD3<Double>, sun: SIMD3<Double>, dt: Double, tiles: Int, heightAt: (_ east: Double, _ north: Double) -> Double?) -> Air {
            let moved = looked.map { simd_distance($0, eye) } ?? .infinity
            // Another place or another hour: nothing to come in softly.
            if moved > 1500 || simd_distance(sun, self.sun) > 0.01 { (floor, edge, foundFloor, foundEdge, looked) = (nil, nil, nil, nil, nil) }
            if looked == nil || moved > 150 || tiles > self.tiles + 5 {
                (looked, self.sun, self.tiles) = (eye, sun, tiles)
                foundFloor = SunRays.floor(around: eye, heightAt: heightAt) ?? foundFloor
                foundEdge = SunRays.shadowEdge(from: eye, sun: sun, heightAt: heightAt) ?? foundEdge
            }
            let share = min(dt * 0.7, 1)
            if let foundFloor { floor = floor.map { $0 + (foundFloor - $0) * share } ?? foundFloor }
            if let foundEdge { edge = edge.map { $0 + (foundEdge - $0) * share } ?? foundEdge }
            var air = Air()
            if let floor { air.height = Float(max(eye.y - floor, 0) / SunRays.thickness) }
            if let edge { (air.shade, air.ridge) = (Float(edge.x - simd_dot(eye, SunRays.across(sun: sun).above)), Float(edge.y)) }
            air.place = SunRays.place(eye: eye, sun: sun)
            return air
        }
    }

    /// `distances`: `ContactShadows.distances`; the way to the sun is looked at there, the place itself in the whole depth.
    public static let source = ContactShadows.packing + """
    // Beams between clouds: a soft pattern square to the light that repeats after 1; clouds are wider than high.
    static float4 gaps(float4 a, float4 b) {
        const float turn = 6.2831853;
        float4 x = a * turn, y = b * turn;
        float4 v = sin(5 * x + 1.7 * sin(2 * y + 1) + 0.6) + 0.7 * sin(9 * x - 3 * y + 1.3 * sin(4 * x + 2)) + 0.6 * sin(7 * y + 2 * sin(3 * x));
        return smoothstep(-0.7, 0.7, v);
    }

    // Quarter size. x: light of the sun in the air between the eye and the thing in this pixel, y: how much is missing of it in the shade,
    // z: the logarithm of the distance (for the blur and the picture).
    fragment float4 pictureRays(Corner in [[stage_in]], constant Params &p [[buffer(0)]], depth2d<float> depth [[texture(0)]], texture2d<float> distances [[texture(1)]]) {
        const int taps = 20;
        const float reach = 8000;
        int2 size = int2(distances.get_width(), distances.get_height());
        float3 here = place(depth, int2(in.position.xy) * 4 + 2, p);
        float3 ray = here / -here.z;                       // One metre of depth further.
        float lengthOf = length(ray), away = -here.z * lengthOf, record = log2(max(away, 0.1));
        if (p.sun.w <= 0 || p.sun.z > 0.5) return float4(0, 0, record, 1);
        float3 sun = normalize(p.sun.xyz);
        float cosine = dot(ray, sun) / lengthOf;
        // Haze throws most light forward (Henyey-Greenstein, 1 towards the sun), and a little to all sides.
        const float g = 0.74;
        float phase = 0.93 * pow((1 - g) * (1 - g) / (1 + g * g - 2 * g * cosine), 1.5) + 0.07 * (0.5 + 0.5 * cosine);
        if (p.sun.w * phase < 0.002) return float4(0, 0, record, 1);

        // Towards the sun the air close by counts more, so that trees at the road throw beams; elsewhere that would be a veil over the picture.
        float first = mix(130.0, 25.0, smoothstep(0.05, 0.6, phase));
        // Steps along the line of sight, each as important as the others: short near the eye, long far away.
        float2 grain = float2(pattern(in.position.xy), pattern(in.position.yx + float2(1, 2))) + 0.03125;
        float whole = log(1 + min(away, reach) / first);
        float4 far[3], open[3];
        for (int i = 0; i < 3; i++) {
            far[i] = first * (exp((float4(0, 1, 2, 3) + i * 4 + grain.y) / 12 * whole) - 1);   // (metres along the ray)
            open[i] = 1;
        }

        // The line in the picture on which the ways to the sun lie. At `k` a way that began at depth z is at depth z / (1 - k * forward).
        float forward = -sun.z;
        float2 start = ray.xy * p.projection.xy, line = (sun.xy - ray.xy * forward) * p.projection.xy;
        // It ends at the sun or at the edge of the picture.
        float2 room = select(float2(1e9), (sign(line) - start) / line, abs(line) > 1e-5);
        float end = min(min(room.x, room.y), 50.0);
        if (forward > 0) end = min(end, 0.999 / forward);
        // Near the edge of the picture what one sees counts less and less, so nothing jumps when it leaves.
        float2 disc = forward > 0.02 ? sun.xy / forward * p.projection.xy : float2(9);
        float inside = 1 - smoothstep(0.8, 1.1, max(abs(disc.x), abs(disc.y)));
        for (int j = 0; j < taps; j++) {
            // (Close together at both ends: near the sun one step covers most of the line of sight.)
            float k = end * smoothstep(0.0, 1.0, (j + grain.x) / (taps - 1)), next = end * smoothstep(0.0, 1.0, (j + 1 + grain.x) / (taps - 1));
            float2 at = start + line * k;
            float d = apart(distances.read(uint2(clamp(int2(float2(at.x * 0.5 + 0.5, 0.5 - at.y * 0.5) * float2(size)), int2(0), size - 1))).x);
            if (d > 13000) continue;   // (sky, and mountains beyond the reach of the rays)
            float shrink = max(1 - k * forward, 0.0), after = clamp(1 - next * forward, 0.0, shrink), edge = max(abs(at.x), abs(at.y));
            // How thick a thing is cannot be seen: the more the further away (tree, house, hill), and the shade fades out behind it. A step reaches
            // to the next one, so no light comes through between two of them.
            float front = d * after * lengthOf, back = (d * 1.5 + 4) * shrink * lengthOf;
            float sure = max(inside, 1 - smoothstep(0.8, 1.0, edge));
            float from = 1 / (front * 0.025 + 0.05), fade = 1 / (back * 0.35 + 1);
            for (int i = 0; i < 3; i++) {
                float4 shade = saturate((far[i] - front * 1.005) * from) * saturate(1 - (far[i] - back) * fade);
                open[i] = min(open[i], 1 - shade * sure);
            }
        }

        // (The length of the direction up is the distance of the mountain that throws the shadow.)
        float ridge = length(p.air.xyz);
        bool knows = ridge > 0.5;
        float3 up = knows ? p.air.xyz / ridge : float3(0, 1, 0);
        float3 side = knows ? normalize(cross(up, sun) + float3(1e-5, 0, 0)) : float3(1, 0, 0), above = cross(sun, side);
        if (dot(above, up) < 0) above = -above;
        float3 way = ray / lengthOf;
        float rise = dot(way, up), climb = dot(way, above), aside = dot(way, side), towards = dot(way, normalize(sun - up * dot(sun, up) + float3(1e-5, 0, 0)));
        float light = 0, all = 0;
        for (int i = 0; i < 3; i++) {
            float4 t = far[i];
            // The haze is thinner the higher above the valley.
            float4 haze = knows ? exp(-clamp(p.air.w + t * rise / \(thickness), 0.0, 20.0)) * 0.85 + 0.15 * exp(-max(t * rise, 0.0) / 2500) : float4(1);
            float4 shine = open[i];
            if (knows) {
                // Mountains that are not in the picture: their shadow ends in a plane. (With the sun in the picture the depth knows it better.)
                float4 lit = smoothstep(-80 - 0.1 * t, 0.0, t * climb - p.rays.y);
                lit = max(lit, saturate((t * towards - ridge) / (0.3 * ridge)));
                shine *= mix(lit, 1.0, inside);
                if (p.sunColour.w > 0) shine *= 1 - p.sunColour.w * smoothstep(150.0, 900.0, t) * (1 - gaps(p.rays.z + t * aside / \(period), p.rays.w + t * climb / \(period)));
            }
            light += dot(haze, shine);
            all += dot(haze, float4(1));
        }
        // (Third power of the share: the beams stand out more and the even glow is weaker than in real air.)
        light *= light * light / max(all * all, 1e-5);
        // How much air there is before the thing.
        float air = whole / log(1 + reach / first) / 12;
        return float4(float2(light, max(all - light, 0.0)) * air * phase * p.sun.w, record, 1);
    }
    """

    /// Takes the pattern of the steps out again; not across the edge of a thing.
    static let soft = """
    fragment float4 pictureRaysSoft(Corner in [[stage_in]], constant Params &p [[buffer(0)]], texture2d<float> rays [[texture(0)]]) {
        int2 size = int2(rays.get_width(), rays.get_height()), pixel = int2(in.position.xy);
        float4 here = rays.read(uint2(pixel));
        float2 sum = 0;
        float total = 0;
        for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) {
            float4 c = rays.read(uint2(clamp(pixel + int2(x, y), int2(0), size - 1)));
            // (Half weight at both ends: each of the 4 x 4 numbers of the pattern counts the same.)
            float weight = (abs(x) == 2 ? 0.5 : 1.0) * (abs(y) == 2 ? 0.5 : 1.0) / (1 + 60 * (c.z - here.z) * (c.z - here.z));
            sum += c.xy * weight;
            total += weight;
        }
        return float4(sum / total, here.z, 1);
    }
    """

    /// For `finish`: puts the light on the picture.
    static let lay = """
    static float3 withRays(float3 c, float2 uv, float2 pixel, float far, texture2d<float> rays, constant Params &p) {
        // The four small pixels around, the more the nearer they are in the picture and in the distance.
        float2 size = float2(rays.get_width(), rays.get_height()), at = uv * size - 0.5, share = fract(at);
        int2 corner = int2(floor(at));
        float record = log2(max(far, 0.1)), total = 0;
        float2 sum = 0;
        for (int n = 0; n < 4; n++) {
            int2 step = int2(n & 1, n >> 1);
            float4 r = rays.read(uint2(clamp(corner + step, int2(0), int2(size) - 1)));
            float2 near = mix(1 - share, share, float2(step));
            float weight = (near.x * near.y + 0.001) / (0.02 + abs(r.z - record));
            sum += r.xy * weight;
            total += weight;
        }
        float2 air = sum / total * p.rays.x;
        // Light on light, never over white; a little less where the sun does not reach, so that beams show and no veil lies over the picture.
        c = c * (1 - min(air.y * 0.5, 0.35)) + (1 - saturate(c)) * p.sunColour.rgb * air.x;
        // (Less than one step of the 256 brightnesses, from pixel to pixel: the even glow would show rings.)
        return max(c + (pattern(pixel) - 0.47) * sqrt(max(c, 0.0)) * 0.008 * saturate(air.x * 50), 0.0);
    }

    """
}
