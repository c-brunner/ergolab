// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The land in the mirror of a lake: a second, small picture of the scene, drawn from below the water by the camera of the rider mirrored at its level. A place
/// on the water shows what the line from the mirrored eye through this place hits above it, so a mirrored tree stands exactly on the foot of the real one.
/// Here: the mirrored camera, where a line of sight lies in its picture, which lake is mirrored, and how rough its water is. `MirrorRender` draws.
public enum WaterMirror {
    /// The mirrored camera. It stands as far below the water as the eye is above it. Its picture is upright: a camera that is a
    /// true mirror image would turn every triangle inside out, so the shader turns the picture over instead.
    public struct View: Sendable, Equatable {
        public var eye: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, back: SIMD3<Float>
        /// Half the width and half the height of the picture one metre in front of the camera.
        public var half: SIMD2<Float>
        public var level: Float

        /// `camera`: the place of the camera in the world. `nil` when the eye is not above the water, or when it looks up so steeply that no water is in its picture.
        /// `wider`: how much more than the camera itself the picture shows.
        public init?(camera: simd_float4x4, level: Float, fieldOfView: Float, aspect: Float, wider: Float = 1) {
            func mirrored(_ v: SIMD4<Float>) -> SIMD3<Float> { SIMD3(v.x, -v.y, v.z) }
            let place = camera.columns.3
            guard place.y > level + 0.2, aspect > 0 else { return nil }
            eye = SIMD3(place.x, 2 * level - place.y, place.z)
            right = mirrored(camera.columns.0)
            up = -mirrored(camera.columns.1)
            back = mirrored(camera.columns.2)
            let tangent = tan(fieldOfView * .pi / 360)
            half = SIMD2(tangent * aspect, tangent) * wider
            self.level = level
            // (Some line of sight of the mirrored camera has to rise.)
            guard abs(right.y) * half.x + abs(up.y) * half.y - back.y > 0.001 else { return nil }
        }

        public var transform: simd_float4x4 { simd_float4x4(SIMD4(right, 0), SIMD4(up, 0), SIMD4(back, 0), SIMD4(eye, 1)) }

        /// The projection as RealityKit wants it: depth 1 at `near` ... 0 far away. (RealityKit takes no slanted near plane that would cut at the water:
        /// it makes an upright one of it, and things near the eye vanish. `MirrorRender` cuts with the plane of a portal.)
        public func projection(near: Float) -> simd_float4x4 {
            simd_float4x4(rows: [SIMD4(1 / half.x, 0, 0, 0), SIMD4(0, 1 / half.y, 0, 0), SIMD4(0, 0, 0, near), SIMD4(0, 0, -1, 0)])
        }

        /// What the shader takes: with `q` measured from `eye`, `x`, `y` and `w` are its products with these, and the place in the picture is (x / w, y / w), -1 ... 1.
        public var rows: (x: SIMD3<Float>, y: SIMD3<Float>, w: SIMD3<Float>) { (right / half.x, up / half.y, -back) }

        /// Where a place of the world lies in the picture (0 ... 1 from the left and from the top row); `nil` behind the camera.
        public func coordinate(of p: SIMD3<Float>) -> SIMD2<Float>? {
            let q = p - eye, w = simd_dot(rows.w, q)
            guard w > 0 else { return nil }
            return SIMD2(0.5 + simd_dot(rows.x, q) / w / 2, 0.5 - simd_dot(rows.y, q) / w / 2)
        }
    }

    /// The picture begins this far below the water (m), so that no gap opens at the shore.
    public static let margin: Float = 0.05
    /// Lakes smaller than this (m²) or further away than this (m) show the sky only.
    static let smallest = 2500.0, reach = 2500.0

    /// The lake that gets the picture: the nearest one that is large enough, below the eye and in front of it. `towards`: where the camera looks (x east, y north).
    /// Places: x east, y north.
    public static func lake(_ lakes: [LakeBoats.Lake], eye: SIMD2<Double>, height: Double, towards: SIMD2<Double>, halfAngle: Double) -> LakeBoats.Lake? {
        let ahead = simd_length(towards) > 1e-6 ? simd_normalize(towards) : SIMD2(0, 1), narrow = cos(min(halfAngle, .pi))
        var best: (lake: LakeBoats.Lake, away: Double)?
        for lake in lakes where height > lake.level + 0.2 && abs(PolygonTriangulator.signedArea(lake.ring)) >= smallest {
            var away = Double.infinity
            if PolygonTriangulator.contains(lake.ring, eye) { away = 0 } else {
                for (a, b) in zip(lake.ring, lake.ring.dropFirst() + lake.ring.prefix(1)) {
                    // (The shore can pass in front of the eye with both of its points beside the picture.)
                    for share in [0, 0.5] {
                        let q = a + (b - a) * share - eye, d = simd_length(q)
                        if d < away, d < 1 || simd_dot(q, ahead) > narrow * d { away = d }
                    }
                }
            }
            if away <= reach, away < best?.away ?? .infinity { best = (lake, away) }
        }
        return best?.lake
    }

    /// How steep the ripples are: a calm day, wind under clouds, rain, a storm.
    public static func ripple(cloudCover: Double, precipitation: PrecipitationKind, isStorm: Bool) -> Float {
        if isStorm { return 0.14 }
        return precipitation == .rain ? 0.1 : 0.035 + 0.045 * Float(cloudCover)
    }

    /// Whether water mirrors at all: ice does not.
    public static func isOpen(season: LiveSeason) -> Bool { season != .winter }

    /// Whether a thing is worth drawing in the mirror: it stands out of the water, and it does not look tiny. `reach`: half its size (m).
    public static func shows(top: Float, level: Float, reach: Float, away: Float) -> Bool { top > level + 0.4 && reach > away * 0.004 }
}
