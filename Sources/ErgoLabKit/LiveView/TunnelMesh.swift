// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A tunnel from the map: a road or path way tagged `tunnel=yes`.
public struct OSMTunnel: Sendable, Equatable {
    public var kind: StreetKind
    public var points: [SIMD2<Double>]
    public init(kind: StreetKind, points: [SIMD2<Double>]) {
        self.kind = kind
        self.points = points
    }
}

/// Tunnels: where the ride's route runs through a mapped tunnel the road is levelled between the ground heights at the two portals (the
/// elevation data follows the hill, not the tunnel), and gets a tube (two walls, a roof, a row of lamps) and a frame at each portal.
public enum TunnelMesh {
    /// Clear height above the road, extra width beside the road edges, and the thickness of the walls and the roof.
    static let clearHeight: Float = 5.2
    static let sideRoom: Float = 0.9
    static let thickness: Float = 0.8
    /// The ground is cut away from so far below the road up to the roof (`TunnelCut`).
    static let underFloor: Float = 0.5
    /// The distance between two lamps along the tunnel, in road stations.
    static let lampEvery = 4

    /// The stretches of the route inside a mapped tunnel found within `from ... to` (a tunnel cut by the ends of that range is left out).
    /// The same search as for bridges: a tunnel way that the route follows.
    public static func routeIntervals(route: LocalRoute, tunnels: [OSMTunnel], from: Double, to: Double) -> [ClosedRange<Double>] {
        BridgeMesh.routeIntervals(route: route, bridges: tunnels.map { OSMBridge(kind: $0.kind, points: $0.points) }, from: from, to: to)
    }

    /// The height of the road inside a tunnel: the straight line between the ground heights at the portals, but never above the ground
    /// (where the hill is lower than that line the road follows the ground).
    public static func level(share: Double, startGround: Double, endGround: Double, ground: Double) -> Double {
        min(startGround + (endGround - startGround) * min(max(share, 0), 1), ground)
    }

    /// The tube between two road stations: a wall on each side, a roof and, on every `lampEvery`-th station, two light strips.
    public static func addTube(from a: RoadStation, to b: RoadStation, roadHalfWidth: Float, lamp: Bool, into mesh: inout MeshData) {
        let inner = roadHalfWidth + sideRoom
        let wallHeight = clearHeight + thickness + 0.5
        func lateral(_ s: RoadStation) -> SIMD3<Float> {
            let right = SIMD3<Float>(-s.tangent.y, 0, s.tangent.x)
            let length = simd_length(right)
            return length > 1e-6 ? right / length : SIMD3(1, 0, 0)
        }
        for side in [Float(-1), 1] {
            let from = a.center + lateral(a) * (side * (inner + thickness / 2)) + SIMD3(0, wallHeight / 2 - 0.5, 0)
            let to = b.center + lateral(b) * (side * (inner + thickness / 2)) + SIMD3(0, wallHeight / 2 - 0.5, 0)
            mesh.addBeam(from: from, to: to, width: thickness, height: wallHeight, paletteIndex: ObjectPalette.Index.tunnelWall)
        }
        let roofFrom = a.center + SIMD3(0, clearHeight + thickness / 2, 0)
        let roofTo = b.center + SIMD3(0, clearHeight + thickness / 2, 0)
        mesh.addBeam(from: roofFrom, to: roofTo, width: 2 * (inner + thickness), height: thickness, paletteIndex: ObjectPalette.Index.tunnelRoof)
        // The floor beside the road, a little lower and a little under it: there is no ground in the tube.
        for side in [Float(-1), 1] {
            func at(_ s: RoadStation, _ out: Float) -> SIMD3<Float> { s.center + lateral(s) * (side * out) - SIMD3(0, 0.05, 0) }
            mesh.addFlatQuad(at(a, roadHalfWidth - 0.3), at(a, inner + 0.1), at(b, inner + 0.1), at(b, roadHalfWidth - 0.3), uv: ObjectPalette.uv(ObjectPalette.Index.tunnelRoof),
                             awayFrom: a.center - SIMD3(0, 10, 0))
        }
        guard lamp else { return }
        let along = b.center - a.center
        let length = simd_length(along)
        guard length > 1e-4 else { return }
        let unit = along / length
        for side in [Float(-1.6), 1.6] {
            let middle = a.center + lateral(a) * side + SIMD3(0, clearHeight - 0.08, 0)
            mesh.addBeam(from: middle - unit * 0.7, to: middle + unit * 0.7, width: 0.5, height: 0.12, paletteIndex: ObjectPalette.Index.flowerYellow)
        }
    }

    /// The frame around a portal: a block of concrete on each side of the opening and one above it.
    public static func addPortal(at s: RoadStation, roadHalfWidth: Float, into mesh: inout MeshData) {
        let inner = roadHalfWidth + sideRoom + thickness
        let forward3 = SIMD3<Float>(s.tangent.x, 0, s.tangent.y)
        let forwardLength = simd_length(forward3)
        guard forwardLength > 1e-6 else { return }
        let forward = forward3 / forwardLength
        let right = SIMD3<Float>(-forward.z, 0, forward.x)
        let cheek: Float = 2.5
        let top = clearHeight + thickness + 1.8
        for side in [Float(-1), 1] {
            mesh.addOrientedBox(base: s.center + right * (side * (inner + cheek / 2)) - SIMD3(0, 0.5, 0), right: right, forward: forward,
                                halfRight: cheek / 2, halfForward: 0.7, height: top + 0.5, paletteIndex: ObjectPalette.Index.wallConcrete)
        }
        // A sill under the road, where the ground ends.
        mesh.addOrientedBox(base: s.center - SIMD3(0, 1.6, 0), right: right, forward: forward, halfRight: inner, halfForward: 0.3, height: 1.54, paletteIndex: ObjectPalette.Index.wallConcrete)
        mesh.addOrientedBox(base: s.center + SIMD3(0, clearHeight, 0), right: right, forward: forward, halfRight: inner + cheek, halfForward: 0.7,
                            height: top - clearHeight, paletteIndex: ObjectPalette.Index.wallConcrete)
    }
}
