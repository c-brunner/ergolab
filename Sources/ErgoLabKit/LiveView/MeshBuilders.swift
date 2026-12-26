// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

// Triangle meshes of the live view as plain arrays (scene units are metres; x east, y up, z south). The app turns
// them into RealityKit meshes. Counter-clockwise triangles face the viewer.

public struct MeshData: Sendable, Equatable {
    public var positions: [SIMD3<Float>] = []
    /// Empty when the mesh has none (the terrain is unlit).
    public var normals: [SIMD3<Float>] = []
    public var uvs: [SIMD2<Float>] = []
    public var indices: [UInt32] = []

    public init() {}

    public var triangleCount: Int { indices.count / 3 }
    public var isEmpty: Bool { indices.isEmpty }

    /// Adds another mesh. Both need normals or neither.
    public mutating func append(_ other: MeshData) {
        let base = UInt32(positions.count)
        positions += other.positions
        normals += other.normals
        uvs += other.uvs
        indices += other.indices.map { $0 + base }
    }

    /// A flat-shaded triangle with its own vertices; the corners are swapped if needed so that the face looks away from `inside`.
    public mutating func addFlatTriangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, uv: SIMD2<Float>,
                                         awayFrom inside: SIMD3<Float>) {
        var p1 = b, p2 = c
        var n = simd_cross(p1 - a, p2 - a)
        let centroid = (a + p1 + p2) / 3
        if simd_dot(n, centroid - inside) < 0 { swap(&p1, &p2); n = -n }
        let length = simd_length(n)
        guard length > 1e-9 else { return }
        n /= length
        let base = UInt32(positions.count)
        positions += [a, p1, p2]
        normals += [n, n, n]
        uvs += [uv, uv, uv]
        indices += [base, base + 1, base + 2]
    }

    public mutating func addFlatQuad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, uv: SIMD2<Float>,
                                     awayFrom inside: SIMD3<Float>) {
        addFlatTriangle(a, b, c, uv: uv, awayFrom: inside)
        addFlatTriangle(a, c, d, uv: uv, awayFrom: inside)
    }

    /// A triangle with a texture coordinate for each corner (a tiled texture), facing away from `inside`.
    public mutating func addTexturedTriangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, uvA: SIMD2<Float>, uvB: SIMD2<Float>, uvC: SIMD2<Float>,
                                             awayFrom inside: SIMD3<Float>) {
        var p1 = b, p2 = c, uv1 = uvB, uv2 = uvC
        var n = simd_cross(p1 - a, p2 - a)
        let centroid = (a + p1 + p2) / 3
        if simd_dot(n, centroid - inside) < 0 { swap(&p1, &p2); swap(&uv1, &uv2); n = -n }
        let length = simd_length(n)
        guard length > 1e-9 else { return }
        n /= length
        let base = UInt32(positions.count)
        positions += [a, p1, p2]
        normals += [n, n, n]
        uvs += [uvA, uv1, uv2]
        indices += [base, base + 1, base + 2]
    }

    /// A quadrilateral (corners in order) with a texture coordinate for each corner.
    public mutating func addTexturedQuad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, uvA: SIMD2<Float>, uvB: SIMD2<Float>,
                                         uvC: SIMD2<Float>, uvD: SIMD2<Float>, awayFrom inside: SIMD3<Float>) {
        addTexturedTriangle(a, b, c, uvA: uvA, uvB: uvB, uvC: uvC, awayFrom: inside)
        addTexturedTriangle(a, c, d, uvA: uvA, uvB: uvC, uvC: uvD, awayFrom: inside)
    }

    /// A pyramid or cone with `sides` faces on a base circle; its base centre is `base`.
    public mutating func addCone(base: SIMD3<Float>, radius: Float, height: Float, sides: Int, rotation: Float, paletteIndex: Int,
                                 bottom: Bool) {
        let apex = base + SIMD3<Float>(0, height, 0)
        let inside = base + SIMD3<Float>(0, height * 0.3, 0)
        let uv = ObjectPalette.uv(paletteIndex)
        var ring: [SIMD3<Float>] = []
        for i in 0..<sides {
            let angle = rotation + 2 * .pi * Float(i) / Float(sides)
            ring.append(base + SIMD3<Float>(cos(angle) * radius, 0, sin(angle) * radius))
        }
        for i in 0..<sides {
            let next = ring[(i + 1) % sides]
            addFlatTriangle(ring[i], next, apex, uv: uv, awayFrom: inside)
            if bottom { addFlatTriangle(ring[i], next, base, uv: uv, awayFrom: inside) }
        }
    }

    /// An upright square post: `halfWidth` to each side, standing on `base`, `height` tall, with a lid (nothing below).
    public mutating func addPost(base: SIMD3<Float>, height: Float, halfWidth: Float, paletteIndex: Int) {
        let uv = ObjectPalette.uv(paletteIndex)
        let h = halfWidth
        func corner(_ sx: Float, _ sz: Float, _ up: Float) -> SIMD3<Float> { base + SIMD3(sx * h, up, sz * h) }
        let inside = base + SIMD3(0, height / 2, 0)
        let ring: [(Float, Float)] = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
        for i in 0..<4 {
            let a = ring[i], b = ring[(i + 1) % 4]
            addFlatQuad(corner(a.0, a.1, 0), corner(b.0, b.1, 0), corner(b.0, b.1, height), corner(a.0, a.1, height), uv: uv, awayFrom: inside)
        }
        addFlatQuad(corner(-1, -1, height), corner(1, -1, height), corner(1, 1, height), corner(-1, 1, height), uv: uv, awayFrom: base - SIMD3(0, 5, 0))
    }

    /// A box-shaped bar from `a` to `b`.
    public mutating func addBeam(from a: SIMD3<Float>, to b: SIMD3<Float>, width: Float, height: Float, paletteIndex: Int) {
        let d = b - a
        let length = simd_length(d)
        guard length > 1e-4 else { return }
        let unit = d / length
        var side = simd_cross(unit, SIMD3<Float>(0, 1, 0))
        side = simd_length(side) < 1e-4 ? SIMD3<Float>(1, 0, 0) : simd_normalize(side)
        // The cross-section is spanned by `side` and a second axis. For a beam that is not nearly upright it is the world's up (the box keeps
        // its top face level); for an upright one (a post) that would lie along the beam and the box would shrink to a flat plate that always
        // faces the same way, so the second axis is the one that is perpendicular to the beam and to `side`.
        let upAxis = abs(unit.y) > 0.9 ? simd_normalize(simd_cross(side, unit)) : SIMD3<Float>(0, 1, 0)
        side *= width / 2
        let up = upAxis * (height / 2)
        let corners = [a - side - up, a + side - up, a + side + up, a - side + up,
                       b - side - up, b + side - up, b + side + up, b - side + up]
        let centre = (a + b) / 2
        let uv = ObjectPalette.uv(paletteIndex)
        let faces: [[Int]] = [[0, 1, 2, 3], [5, 4, 7, 6], [4, 0, 3, 7], [1, 5, 6, 2], [3, 2, 6, 7], [4, 5, 1, 0]]
        for f in faces { addFlatQuad(corners[f[0]], corners[f[1]], corners[f[2]], corners[f[3]], uv: uv, awayFrom: centre) }
    }

    /// A rough boulder: an icosahedron with jittered corners, scaled per axis, two alternating colours.
    public mutating func addRock(center: SIMD3<Float>, scale: SIMD3<Float>, seed: UInt64, paletteA: Int, paletteB: Int) {
        let t: Float = (1 + Float(5).squareRoot()) / 2
        let raw: [SIMD3<Float>] = [[-1, t, 0], [1, t, 0], [-1, -t, 0], [1, -t, 0], [0, -1, t], [0, 1, t],
                                   [0, -1, -t], [0, 1, -t], [t, 0, -1], [t, 0, 1], [-t, 0, -1], [-t, 0, 1]]
        var random = DeterministicRandom(seed: seed)
        let corners = raw.map { v -> SIMD3<Float> in
            let jitter = Float(random.range(0.75, 1.15))
            return center + simd_normalize(v) * jitter * scale
        }
        let faces: [[Int]] = [[0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11], [1, 5, 9], [5, 11, 4], [11, 10, 2],
                              [10, 7, 6], [7, 1, 8], [3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9], [4, 9, 5],
                              [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1]]
        for (index, f) in faces.enumerated() {
            addFlatTriangle(corners[f[0]], corners[f[1]], corners[f[2]], uv: ObjectPalette.uv(index % 3 == 0 ? paletteB : paletteA),
                            awayFrom: center)
        }
    }
}

public enum TerrainMesh {
    /// The mesh of one terrain tile on a grid of `step` pixels, with skirts around it against cracks. Vertex heights come
    /// from `heightAt(worldPixelX, worldPixelY)`, which may reach one pixel into the neighbouring tile. `drop` lowers the
    /// whole mesh (coarse levels sit under finer ones). The texture covers the tile, row 0 = north.
    public static func build(tile: TileID, step: Int, frame: LocalFrame, baseHeight: Double, drop: Float, skirt: Float, flipV: Bool,
                             heightAt: (_ worldPixelX: Int, _ worldPixelY: Int) -> Float) -> MeshData {
        let n = HeightTile.size / max(step, 1)
        var mesh = MeshData()
        mesh.positions.reserveCapacity((n + 1) * (n + 1))
        for j in 0...n {
            for i in 0...n {
                let gx = tile.x * 256 + i * step, gy = tile.y * 256 + j * step
                let geo = TileMath.coordinate(pixelX: Double(gx), pixelY: Double(gy), zoom: tile.zoom)
                let local = frame.local(latitude: geo.latitude, longitude: geo.longitude)
                let y = heightAt(gx, gy) - Float(baseHeight) - drop
                mesh.positions.append(SIMD3(Float(local.x), y, Float(-local.y)))
                let u = Float(i * step) / 256, row = Float(j * step) / 256
                mesh.uvs.append(SIMD2(u, flipV ? 1 - row : row))
            }
        }
        func index(_ i: Int, _ j: Int) -> UInt32 { UInt32(j * (n + 1) + i) }
        for j in 0..<n {
            for i in 0..<n {
                let v00 = index(i, j), v10 = index(i + 1, j), v01 = index(i, j + 1), v11 = index(i + 1, j + 1)
                mesh.indices += [v00, v01, v10, v10, v01, v11]         // counter-clockwise seen from above
            }
        }
        // Skirts: a ring of vertices lowered by `skirt`, joined to the edge in both directions.
        var ring: [Int] = []
        for i in 0..<n { ring.append(Int(index(i, 0))) }
        for j in 0..<n { ring.append(Int(index(n, j))) }
        for i in stride(from: n, to: 0, by: -1) { ring.append(Int(index(i, n))) }
        for j in stride(from: n, to: 0, by: -1) { ring.append(Int(index(0, j))) }
        let skirtStart = mesh.positions.count
        for edge in ring {
            mesh.positions.append(mesh.positions[edge] - SIMD3<Float>(0, skirt, 0))
            mesh.uvs.append(mesh.uvs[edge])
        }
        for k in 0..<ring.count {
            let a = UInt32(ring[k]), b = UInt32(ring[(k + 1) % ring.count])
            let ad = UInt32(skirtStart + k), bd = UInt32(skirtStart + (k + 1) % ring.count)
            mesh.indices += [a, b, bd, a, bd, ad, a, bd, b, a, ad, bd]
        }
        return mesh
    }
}

/// A point along the road: the middle, the height of each edge, and the direction of travel (x, z in scene units).
public struct RoadStation: Sendable {
    public var center: SIMD3<Float>
    public var leftY: Float
    public var rightY: Float
    public var tangent: SIMD2<Float>

    public init(center: SIMD3<Float>, leftY: Float, rightY: Float, tangent: SIMD2<Float>) {
        self.center = center
        self.leftY = leftY
        self.rightY = rightY
        self.tangent = tangent
    }
}

public enum RoadMesh {
    private struct Row {
        var center: SIMD3<Float>
        var leftY: Float
        var rightY: Float
        var right: SIMD2<Float>      // x, z
        var v: Float
        var breakAfter: Bool
    }

    /// A ribbon along the stations (`spacing` metres apart, the first at distance `startDistance`). The texture repeats
    /// every `textureLength` metres; the vertices are doubled at each repeat so that no wrapping is needed.
    public static func build(stations: [RoadStation], width: Float, startDistance: Float, spacing: Float, textureLength: Float,
                             flipV: Bool) -> MeshData {
        guard stations.count >= 2, textureLength > 0 else { return MeshData() }
        func right(_ t: SIMD2<Float>) -> SIMD2<Float> {
            let length = max(simd_length(t), 1e-6)
            return SIMD2(-t.y / length, t.x / length)       // cross(forward, up)
        }
        var rows: [Row] = []
        func v(_ s: Float) -> Float { (s - (s / textureLength).rounded(.down) * textureLength) / textureLength }
        for k in 0..<(stations.count - 1) {
            let a = stations[k], b = stations[k + 1]
            let s0 = startDistance + Float(k) * spacing, s1 = s0 + spacing
            let ra = right(a.tangent), rb = right(b.tangent)
            if k == 0 { rows.append(Row(center: a.center, leftY: a.leftY, rightY: a.rightY, right: ra, v: v(s0), breakAfter: false)) }
            let c0 = Int((s0 / textureLength).rounded(.down)), c1 = Int((s1 / textureLength).rounded(.down))
            if c1 > c0 {
                for cell in (c0 + 1)...c1 {
                    let f = (Float(cell) * textureLength - s0) / (s1 - s0)
                    let center = a.center + (b.center - a.center) * f
                    let leftY = a.leftY + (b.leftY - a.leftY) * f, rightY = a.rightY + (b.rightY - a.rightY) * f
                    let r = ra + (rb - ra) * f
                    rows.append(Row(center: center, leftY: leftY, rightY: rightY, right: r, v: 1, breakAfter: true))
                    rows.append(Row(center: center, leftY: leftY, rightY: rightY, right: r, v: 0, breakAfter: false))
                }
            }
            // When the end of the segment is exactly on a texture repeat, the row that starts the new repeat is already there.
            let endsOnRepeat = c1 > c0 && abs(Float(c1) * textureLength - s1) < 1e-4
            if !endsOnRepeat {
                rows.append(Row(center: b.center, leftY: b.leftY, rightY: b.rightY, right: rb, v: v(s1), breakAfter: false))
            }
        }
        var mesh = MeshData()
        let half = width / 2
        for row in rows {
            let r3 = SIMD3<Float>(row.right.x, 0, row.right.y)
            var left = row.center - r3 * half, rightPoint = row.center + r3 * half
            left.y = row.leftY
            rightPoint.y = row.rightY
            let tv = flipV ? 1 - row.v : row.v
            mesh.positions += [left, rightPoint]
            mesh.uvs += [SIMD2(0, tv), SIMD2(1, tv)]
            mesh.normals += [SIMD3(0, 1, 0), SIMD3(0, 1, 0)]
        }
        for i in 0..<(rows.count - 1) where !rows[i].breakAfter {
            let l0 = UInt32(2 * i), r0 = l0 + 1, l1 = l0 + 2, r1 = l0 + 3
            mesh.indices += [l0, r0, r1, l0, r1, l1]
        }
        return mesh
    }
}

public enum SkyDomeMesh {
    /// A dome from 10 degrees below the horizon to the zenith, seen from the inside. UV: x = azimuth, y = elevation, the
    /// same mapping as `SkyBaker`.
    public static func build(radius: Float, rings: Int, segments: Int, flipV: Bool) -> MeshData {
        var mesh = MeshData()
        for i in 0...rings {
            let elevation = -10 + 100 * Double(i) / Double(rings)
            let e = Float(elevation * .pi / 180)
            let rowFraction = Float((90 - elevation) / 100)
            for j in 0...segments {
                let a = Float(j) / Float(segments) * 2 * .pi
                mesh.positions.append(SIMD3(sin(a) * cos(e), sin(e), -cos(a) * cos(e)) * radius)
                mesh.uvs.append(SIMD2(Float(j) / Float(segments), flipV ? 1 - rowFraction : rowFraction))
            }
        }
        let columns = segments + 1
        for i in 0..<rings {
            for j in 0..<segments {
                let p00 = UInt32(i * columns + j), p01 = p00 + 1, p10 = UInt32((i + 1) * columns + j), p11 = p10 + 1
                mesh.indices += [p00, p01, p11, p00, p11, p10]
            }
        }
        return mesh
    }
}
