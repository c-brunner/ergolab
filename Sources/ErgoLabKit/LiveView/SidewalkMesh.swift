// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Which sides of a street have a pavement, as the map's `sidewalk` tags say it (left and right of the direction of the way).
public struct SidewalkSides: Sendable, Equatable {
    public var left: Bool
    public var right: Bool
    public init(left: Bool = false, right: Bool = false) {
        self.left = left
        self.right = right
    }

    public static let none = SidewalkSides()
    public var any: Bool { left || right }

    /// From the tags of a way: `sidewalk=both|yes|left|right` and `sidewalk:both|left|right=yes`. `no`, `none` and `separate` (a footway of its
    /// own, drawn as a path) give none.
    public static func parse(_ tags: [String: String]) -> SidewalkSides {
        var sides = SidewalkSides()
        switch tags["sidewalk"] {
        case "both"?, "yes"?: sides = SidewalkSides(left: true, right: true)
        case "left"?: sides.left = true
        case "right"?: sides.right = true
        default: break
        }
        if tags["sidewalk:both"] == "yes" { sides = SidewalkSides(left: true, right: true) }
        if tags["sidewalk:left"] == "yes" { sides.left = true }
        if tags["sidewalk:right"] == "yes" { sides.right = true }
        return sides
    }

    /// The same pavements seen from the opposite direction.
    var mirrored: SidewalkSides { SidewalkSides(left: right, right: left) }
}

/// Pavements beside the ride's road where the street that it follows has `sidewalk` tags: a raised strip with a kerb on each such side.
public enum SidewalkMesh {
    public static let width: Float = 1.9
    public static let kerb: Float = 0.14

    /// The pavements of the street that the route follows at a place: the street within 8 m that runs about the same way (the cosine of the
    /// angle at least 0.8). Seen from the route's direction of travel, so a street mapped the other way round is mirrored.
    public static func sides(at p: SIMD2<Double>, direction t: SIMD2<Double>, streets: [OSMStreet]) -> SidewalkSides {
        let length = simd_length(t)
        guard length > 1e-9 else { return .none }
        let unitT = t / length
        var best = 8.0
        var result = SidewalkSides.none
        for street in streets where street.points.count >= 2 {
            for i in 0..<(street.points.count - 1) {
                let a = street.points[i], ab = street.points[i + 1] - a
                let length2 = simd_dot(ab, ab)
                guard length2 > 1e-9 else { continue }
                let u = min(max(simd_dot(p - a, ab) / length2, 0), 1)
                let distance = simd_distance(p, a + ab * u)
                guard distance < best else { continue }
                let along = simd_dot(ab / length2.squareRoot(), unitT)
                guard abs(along) >= 0.8 else { continue }
                best = distance
                result = along > 0 ? street.sidewalks : street.sidewalks.mirrored
            }
        }
        return result
    }

    /// The pavement between two road stations on one side (-1 left, 1 right): a box with a kerb, from the road's edge outwards.
    public static func addStrip(from a: RoadStation, to b: RoadStation, side: Float, roadHalfWidth: Float, into mesh: inout MeshData) {
        func lateral(_ s: RoadStation) -> SIMD3<Float> {
            let right = SIMD3<Float>(-s.tangent.y, 0, s.tangent.x)
            let length = simd_length(right)
            return length > 1e-6 ? right / length : SIMD3(1, 0, 0)
        }
        func point(_ s: RoadStation) -> SIMD3<Float> {
            var p = s.center + lateral(s) * (side * (roadHalfWidth + 0.05 + width / 2))
            p.y = (side < 0 ? s.leftY : s.rightY) + kerb / 2
            return p
        }
        mesh.addBeam(from: point(a), to: point(b), width: width, height: kerb, paletteIndex: ObjectPalette.Index.footpath)
    }
}
