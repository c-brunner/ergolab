// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Things that move past fast are smeared a little. A pass of the picture effects (`PictureShader`), after the shadows and rays are in. Every pixel is put back at its
/// place in space by its depth and looked up where it was in the camera a shutter time ago (`CameraMovement`); the picture is averaged along the way between. The
/// scenery counts as standing still, the rider stays sharp.
public enum MotionBlur {
    /// Whether there is anything to run.
    public static let isBuilt = true

    /// How long the shutter is open (s): short at a gentle pace, longer when fast, so that the smear grows more than the speed. Never the time between two pictures:
    /// after a pause of the app that would be a giant smear.
    public static func shutter(speed: Float) -> Float { 1 / 100 + (1 / 60 - 1 / 100) * smoothstep(5, 19, speed) }

    /// The longest smear as a share of the shorter side of the picture: nothing at walking pace, 2 % at 70 km/h.
    public static func limit(speed: Float) -> Float { 0.006 * smoothstep(1, 4, speed) + 0.014 * smoothstep(5, 19, speed) }

    public static let source = """
    // Whether a place belongs to the rider. Up to 10 cm above the wheels only what is as narrow as a tyre: the drawn road lies some centimetres higher or lower than the
    // rider in places, and must not stay sharp around the bike. Above that the width of the legs, then of the arms. (Handlebar view: all that is close to the eye.)
    static bool isRider(float3 v, constant Params &p) {
        float3 r = v - p.rider.xyz;
        float around = dot(r, r);
        if (p.rider.w < 0) return around < p.rider.w * p.rider.w;
        if (around > 4.4) return false;
        float3 q = p.blur.yzw;
        r += 2 * cross(q, cross(q, r) + sqrt(max(1 - dot(q, q), 0.0)) * r);
        return r.y > 0.02 && abs(r.z) < 1.1 && abs(r.x) < (r.y < 0.1 ? p.rider.w : min(0.16 + 0.5 * r.y, 0.5));
    }

    static float4 blurred(Corner in, constant Params &p, depth2d<float> depth, texture2d<float> picture) {
        int2 pixel = int2(in.position.xy), size = int2(picture.get_width(), picture.get_height());
        float4 sharp = picture.read(uint2(pixel));
        if (p.blur.x <= 0) return sharp;
        float3 here = place(depth, pixel, p);
        float3 then = (p.before * float4(here, 1)).xyz;
        if (then.z > -0.05 || isRider(here, p)) return sharp;
        // The way in pixels since the shutter opened, softly held under the limit.
        float2 way = (here.xy / -here.z - then.xy / -then.z) * p.projection.xy * float2(0.5, -0.5) * float2(size);
        float length = metal::length(way), most = p.blur.x * min(size.x, size.y);
        if (length < 0.75) return sharp;
        way *= most * tanh(length / most) / length;
        length = most * tanh(length / most);
        float3 sum = sharp.rgb;
        float total = 1;
        // (Short smears need fewer steps.)
        int count = length > 8 ? 6 : 4;
        for (int i = 0; i < count; i++) {
            // (Half before, half after: things stay where they are. The pixel itself is in already. Read by number: a sampler would mix in the edge of the rider.)
            float share = (i < count / 2 ? i - count / 2 : i - count / 2 + 1) / float(count);
            int2 q = int2(floor(in.position.xy + way * share));
            if (any(q < 0) || any(q >= size)) continue;
            float3 v = place(depth, q, p);
            if (isRider(v, p)) continue;
            // Something much nearer does not run out into what lies far behind it.
            float weight = smoothstep(0.35, 0.6, v.z / here.z);
            sum += picture.read(uint2(q)).rgb * weight;
            total += weight;
        }
        return float4(mix(sharp.rgb, sum / total, saturate(length - 0.75)), sharp.a);
    }

    """
    static let plain = """
    fragment float4 pictureBlur(Corner in [[stage_in]], constant Params &p [[buffer(0)]], depth2d<float> depth [[texture(0)]], texture2d<float> picture [[texture(1)]]) {
        return blurred(in, p, depth, picture);
    }
    """
    static let graded = """
    fragment float4 pictureBlurGraded(Corner in [[stage_in]], constant Params &p [[buffer(0)]], depth2d<float> depth [[texture(0)]], texture2d<float> picture [[texture(1)]]) {
        return float4(graded(blurred(in, p, depth, picture).rgb, in, p), 1);
    }
    """
}

/// How the camera moves, from its places in the pictures one after the other: its speed and its turning, smoothed. Forgets everything when the ride stands or the
/// camera is put somewhere else, and then takes a second before it says something again.
public struct CameraMovement: Sendable {
    /// Metres a second and radians a second, both along the axes of the camera.
    public private(set) var velocity = SIMD3<Float>.zero, turning = SIMD3<Float>.zero
    private var last: (position: SIMD3<Float>, orientation: simd_quatf, view: Int)?
    private var settled = 0.0

    /// Faster than this (m/s) nobody rides: the camera jumped.
    static let fastest: Float = 40

    public init() {}

    public mutating func reset() { self = CameraMovement() }

    /// After every step of the scene. `view`: which camera it is; another number is another camera. `isMoving`: the ride goes on.
    public mutating func step(position: SIMD3<Float>, orientation: simd_quatf, view: Int, isMoving: Bool, dt: Double) {
        guard isMoving else { return reset() }
        guard dt > 0 else { return }
        defer { last = (position, orientation, view) }
        guard let last else { return }
        let way = (position - last.position) / Float(dt)
        guard last.view == view, simd_length(way) < Self.fastest else { return reset() }
        var turn = last.orientation.inverse * orientation
        if turn.real < 0 { turn = simd_quatf(vector: -turn.vector) }
        // (For small angles twice the imaginary part is the angle times the axis.)
        let blend = Float(FollowSmoothing.factor(dt: dt, tau: 0.25))
        velocity += (orientation.inverse.act(way) - velocity) * blend
        turning += (turn.imag * 2 / Float(dt) - turning) * blend
        settled += min(dt, 0.1)
    }

    /// How much of the blur is in: nothing in the first 0.4 s, all after a second.
    public var share: Float { smoothstep(0.4, 1, Float(settled)) }

    /// The longest smear for now (`MotionBlur.limit`); 0 = no blur.
    public var limit: Float { MotionBlur.limit(speed: simd_length(velocity)) * share }

    /// From the space of the camera now to that of the camera a shutter time ago. Turning moves the whole picture, the distance too, which is what makes people sick:
    /// small swaying is left out and a bend counts half.
    public var before: simd_float4x4 {
        let shutter = MotionBlur.shutter(speed: simd_length(velocity)) * share
        let rate = simd_length(turning), felt = min(max(rate - 0.04, 0), 0.3) * 0.5
        let turn = rate > 0.04 ? simd_quatf(angle: felt * shutter, axis: turning / rate) : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        var matrix = simd_float4x4(turn)
        matrix.columns.3 = SIMD4(turn.act(velocity * shutter), 1)
        return matrix
    }
}
