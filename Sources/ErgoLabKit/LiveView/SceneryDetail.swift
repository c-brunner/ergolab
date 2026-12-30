// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Which of its two plant meshes a route chunk shows: the full one near the rider, the reduced one (`SceneryChunkData.distant`) further away.
///
/// The distance is the one over the ground to the nearest part of the chunk's road, not the one along the route: on a hairpin a chunk that
/// comes a kilometre later can stand right beside the rider.
public enum SceneryDetail {
    /// A chunk whose road comes closer than this (m) to the rider is drawn in full.
    public static let nearReach = 200.0
    /// It is reduced again only when it is this much further away, so that it does not flicker between the two.
    public static let slack = 30.0

    public static func isNear(route: LocalRoute, from start: Double, to end: Double, rider: SIMD2<Double>, wasNear: Bool) -> Bool {
        passes(route: route, from: start, to: end, within: nearReach + (wasNear ? slack : 0), of: rider)
    }

    /// The houses and map objects of a piece of the route stay as long as its road is this close (m) to the rider over the ground; then they
    /// are taken down (and built again when the rider comes back).
    public static let mapObjectReach = 1500.0
    /// The same for the lakes and rivers of a window (seen from further away).
    public static let waterReach = 4000.0

    /// Whether the route between two distances comes closer than `reach` to a place.
    public static func passes(route: LocalRoute, from start: Double, to end: Double, within limit: Double, of rider: SIMD2<Double>) -> Bool {
        var d = start
        while true {
            let p = route.point(at: min(d, end))
            if hypot(p.x - rider.x, p.y - rider.y) < limit { return true }
            if d >= end { return false }
            d += 25
        }
    }
}

extension MeshData {
    /// Adds the triangles of `other` from a position in its arrays on (the ones that were appended after that point).
    mutating func append(tailOf other: MeshData, fromVertex vertex: Int, fromIndex index: Int) {
        let shift = positions.count - vertex
        positions += other.positions[vertex...]
        normals += other.normals[vertex...]
        uvs += other.uvs[vertex...]
        indices += other.indices[index...].map { UInt32(Int($0) + shift) }
    }

    /// A blob of eight faces in two alternating colours (the reduced form of `addRock`).
    mutating func addOctahedron(center: SIMD3<Float>, scale: SIMD3<Float>, paletteA: Int, paletteB: Int) {
        let ring = [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 0, 1), SIMD3<Float>(-1, 0, 0), SIMD3<Float>(0, 0, -1)].map { center + $0 * scale }
        for (side, tip) in [center + SIMD3(0, scale.y, 0), center - SIMD3(0, scale.y, 0)].enumerated() {
            for i in 0..<4 {
                addFlatTriangle(ring[i], ring[(i + 1) % 4], tip, uv: ObjectPalette.uv((i + side) % 2 == 0 ? paletteA : paletteB), awayFrom: center)
            }
        }
    }
}

extension PlantMesh {
    /// The conifer of `conifer(full: true)` seen from some 200 m: the same outline and colours in four tiers of six faces.
    static func reducedConifer(into mesh: inout MeshData, base: SIMD3<Float>, height: Float, radius: Float, lower: Int, upper: Int, rotation: Float) {
        typealias Index = ObjectPalette.Index
        let light = upper == Index.coniferLight ? Index.coniferMid : upper
        let second = lower == Index.coniferDark ? Index.coniferMid : (lower == Index.coniferMid ? Index.coniferLight : lower)
        mesh.addCone(base: base, radius: radius * 0.09, height: height * 0.25, sides: 3, rotation: rotation, paletteIndex: Index.trunk, bottom: false)
        let tiers: [(start: Float, radius: Float, height: Float)] = [(0.10, 1.00, 0.34), (0.30, 0.80, 0.32), (0.50, 0.58, 0.28), (0.68, 0.36, 0.32)]
        for (index, tier) in tiers.enumerated() {
            let top = index == tiers.count - 1
            addTier(into: &mesh, base: base + SIMD3<Float>(0, height * tier.start, 0), radius: radius * tier.radius, height: height * tier.height, tips: 3,
                    rotation: rotation + Float(index) * 0.7, droop: height * 0.035, paletteA: top ? upper : lower, paletteB: top ? light : second, underside: nil)
        }
    }

    /// The broadleaf tree of `broadleaf(full: true)` seen from some 200 m: the same crown (blobs at the same places, with fewer faces), no branches.
    static func reducedBroadleaf(into mesh: inout MeshData, base: SIMD3<Float>, height: Float, season: LiveSeason, birch: Bool, seed: UInt64,
                                 crown colours: (Int, Int) = (ObjectPalette.Index.leaf, ObjectPalette.Index.leafLight)) {
        typealias Index = ObjectPalette.Index
        guard season != .winter else {
            broadleaf(into: &mesh, base: base, height: height, season: season, birch: birch, seed: seed, full: true)       // bare branches: already few
            return
        }
        let crown = height * 0.34
        mesh.addCone(base: base, radius: height * 0.04, height: height * 0.62, sides: 3, rotation: Float(seed % 7), paletteIndex: birch ? Index.birch : Index.trunk,
                     bottom: false)
        mesh.addRock(center: base + SIMD3<Float>(0, height * 0.68, 0), scale: SIMD3(crown, crown * 0.85, crown), seed: seed, paletteA: colours.0,
                     paletteB: colours.1)
        for (index, blob) in crownBlobs.enumerated() {
            let angle = blob.angle + Float(seed % 6) * 0.5
            let centre = base + SIMD3<Float>(cos(angle) * crown * blob.out, height * blob.up, sin(angle) * crown * blob.out)
            let size = crown * blob.size * 1.1                        // eight faces enclose less than twenty
            mesh.addOctahedron(center: centre, scale: SIMD3(size, size * 0.85, size), paletteA: index % 2 == 0 ? colours.1 : colours.0,
                               paletteB: index % 2 == 0 ? colours.0 : colours.1)
        }
    }
}
