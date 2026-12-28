// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// How fine the grid of the finest terrain level (zoom 14) is at each place: every height pixel near the route, every second one further
/// out, every fourth one beyond. A tile is cut into blocks of 16 x 16 pixels with one step each.
///
/// The step depends on the distance to the *route*, not to the rider: a tile is built once and never changes while riding (nothing pops),
/// and `TerrainSampler` can work out the drawn surface at any place without knowing where the rider is.
public struct TerrainDetail: Sendable {
    /// Height pixels along one side of a block (a multiple of every step).
    public static let blockSize = 16
    /// Within this distance of the route (m) the grid has the near step.
    public static let nearReach = 150.0
    /// Within this distance (m) it has at least step 2.
    public static let middleReach = 500.0
    public static let farStep = 4

    private struct Block: Hashable, Sendable { var x: Int32; var y: Int32 }
    private var steps: [Block: UInt8] = [:]

    /// `nearStep` is 1 (every pixel, about 6.5 m in the Alps) or 2.
    public init(route: LocalRoute, frame: LocalFrame, nearStep: Int) {
        let near = min(max(nearStep, 1), 2)
        mark(route: route, frame: frame, reach: Self.middleReach, spacing: 96, step: 2)
        if near < 2 { mark(route: route, frame: frame, reach: Self.nearReach, spacing: 24, step: near) }
    }

    /// Every block that comes closer than `reach` to the route gets `step`. The route is looked at every `spacing` metres.
    private mutating func mark(route: LocalRoute, frame: LocalFrame, reach: Double, spacing: Double, step: Int) {
        let size = Double(Self.blockSize)
        var next = -Double.infinity
        for i in route.cumulative.indices where route.cumulative[i] >= next || i == route.cumulative.count - 1 {
            next = route.cumulative[i] + spacing
            let geo = frame.geo(east: route.east[i], north: route.north[i])
            let p = TileMath.pixel(latitude: geo.latitude, longitude: geo.longitude, zoom: 14)
            // A spot of the route between two looks is at most half the spacing (and a route point) away from one of them.
            let radius = (reach + spacing / 2 + 4) / TileMath.metersPerPixel(latitude: geo.latitude, zoom: 14)
            let x0 = Int(((p.x - radius) / size).rounded(.down)), x1 = Int(((p.x + radius) / size).rounded(.down))
            let y0 = Int(((p.y - radius) / size).rounded(.down)), y1 = Int(((p.y + radius) / size).rounded(.down))
            for y in y0...y1 {
                let dy = max(Double(y) * size - p.y, p.y - Double(y + 1) * size, 0)
                for x in x0...x1 {
                    let dx = max(Double(x) * size - p.x, p.x - Double(x + 1) * size, 0)
                    if dx * dx + dy * dy <= radius * radius { steps[Block(x: Int32(x), y: Int32(y))] = UInt8(step) }
                }
            }
        }
    }

    /// The step of a block (block = world pixel / 16).
    public func step(blockX: Int, blockY: Int) -> Int {
        steps[Block(x: Int32(truncatingIfNeeded: blockX), y: Int32(truncatingIfNeeded: blockY))].map(Int.init) ?? Self.farStep
    }

    /// The height of a grid vertex as it is drawn. On the border of two blocks the finer one has vertices the coarser one does not have:
    /// those lie on the straight edge of the coarser block, so there is no gap and no step between the blocks.
    public func drawnHeight(gx: Int, gy: Int, sample: (Int, Int) -> Float?) -> Float? {
        let size = Self.blockSize
        let onColumn = gx % size == 0, onRow = gy % size == 0
        guard onColumn != onRow else { return sample(gx, gy) }           // inside a block, or a corner that every block has
        let bx = gx / size, by = gy / size
        let coarse = onColumn ? max(step(blockX: bx - 1, blockY: by), step(blockX: bx, blockY: by))
                              : max(step(blockX: bx, blockY: by - 1), step(blockX: bx, blockY: by))
        let rest = (onColumn ? gy : gx) % coarse
        guard rest != 0 else { return sample(gx, gy) }
        let (dx, dy) = onColumn ? (0, 1) : (1, 0)
        guard let a = sample(gx - dx * rest, gy - dy * rest),
              let b = sample(gx + dx * (coarse - rest), gy + dy * (coarse - rest)) else { return nil }
        return a + (b - a) * Float(rest) / Float(coarse)
    }
}

extension TerrainMesh {
    /// The mesh of a zoom 14 tile whose grid gets coarser away from the route (`TerrainDetail`). Same conventions as `build(tile:step:...)`;
    /// the surface is watertight: where a finer block touches a coarser one, the coarser triangles are split at the finer one's vertices.
    public static func build(tile: TileID, detail: TerrainDetail, frame: LocalFrame, skirt: Float, flipV: Bool,
                             heightAt: (_ worldPixelX: Int, _ worldPixelY: Int) -> Float) -> MeshData {
        let size = HeightTile.size, block = TerrainDetail.blockSize, blocks = size / block
        let originX = tile.x * size, originY = tile.y * size
        let firstBlockX = originX / block, firstBlockY = originY / block
        var mesh = MeshData()
        var vertices = [UInt32](repeating: .max, count: (size + 1) * (size + 1))

        /// The vertex at a pixel of the tile (0 ... 256), made when it is first needed.
        func vertex(_ x: Int, _ y: Int) -> UInt32 {
            let slot = y * (size + 1) + x
            if vertices[slot] != .max { return vertices[slot] }
            let gx = originX + x, gy = originY + y
            let geo = TileMath.coordinate(pixelX: Double(gx), pixelY: Double(gy), zoom: tile.zoom)
            let local = frame.local(latitude: geo.latitude, longitude: geo.longitude)
            let height = detail.drawnHeight(gx: gx, gy: gy) { heightAt($0, $1) } ?? heightAt(gx, gy)
            let index = UInt32(mesh.positions.count)
            mesh.positions.append(SIMD3(Float(local.x), height, Float(-local.y)))
            let u = Float(x) / Float(size), row = Float(y) / Float(size)
            mesh.uvs.append(SIMD2(u, flipV ? 1 - row : row))
            vertices[slot] = index
            return index
        }
        /// The vertices from one pixel to another along a row or column, `step` apart, both ends included.
        func chain(_ from: (x: Int, y: Int), _ to: (x: Int, y: Int), _ step: Int) -> [UInt32] {
            let count = (abs(to.x - from.x) + abs(to.y - from.y)) / step
            let dx = (to.x - from.x).signum() * step, dy = (to.y - from.y).signum() * step
            return (0...count).map { vertex(from.x + dx * $0, from.y + dy * $0) }
        }
        /// The triangle (p, q, r) whose edges p to q (`out`) and r to p (`back`) may have more vertices between their ends.
        func addCorner(out: [UInt32], back: [UInt32]) {
            let r = back[0], first = out[1]
            for k in 1..<back.count { mesh.indices += [first, back[k - 1], back[k]] }
            for k in 2..<max(out.count, 2) { mesh.indices += [out[k - 1], out[k], r] }
        }

        for bj in 0..<blocks {
            for bi in 0..<blocks {
                let wx = firstBlockX + bi, wy = firstBlockY + bj
                let step = detail.step(blockX: wx, blockY: wy)
                let west = min(step, detail.step(blockX: wx - 1, blockY: wy)), east = min(step, detail.step(blockX: wx + 1, blockY: wy))
                let north = min(step, detail.step(blockX: wx, blockY: wy - 1)), south = min(step, detail.step(blockX: wx, blockY: wy + 1))
                for cy in stride(from: 0, to: block, by: step) {
                    for cx in stride(from: 0, to: block, by: step) {
                        let x0 = bi * block + cx, y0 = bj * block + cy, x1 = x0 + step, y1 = y0 + step
                        let w = cx == 0 ? west : step, e = cx + step == block ? east : step
                        let n = cy == 0 ? north : step, s = cy + step == block ? south : step
                        if w == step, e == step, n == step, s == step {
                            let v00 = vertex(x0, y0), v10 = vertex(x1, y0), v01 = vertex(x0, y1), v11 = vertex(x1, y1)
                            mesh.indices += [v00, v01, v10, v10, v01, v11]         // counter-clockwise seen from above
                        } else {
                            addCorner(out: chain((x0, y0), (x0, y1), w), back: chain((x1, y0), (x0, y0), n))
                            addCorner(out: chain((x1, y1), (x1, y0), e), back: chain((x0, y1), (x1, y1), s))
                        }
                    }
                }
            }
        }

        guard skirt > 0 else { return mesh }
        // The outline of the tile, clockwise from the north-west corner, with every vertex the surface has there.
        var ring: [UInt32] = []
        func side(inner: (x: Int, y: Int), outer: (x: Int, y: Int), from: (x: Int, y: Int), to: (x: Int, y: Int)) {
            let step = min(detail.step(blockX: firstBlockX + inner.x, blockY: firstBlockY + inner.y),
                           detail.step(blockX: firstBlockX + outer.x, blockY: firstBlockY + outer.y))
            ring += chain(from, to, step).dropLast()
        }
        for k in 0..<blocks { side(inner: (k, 0), outer: (k, -1), from: (k * block, 0), to: ((k + 1) * block, 0)) }
        for k in 0..<blocks { side(inner: (blocks - 1, k), outer: (blocks, k), from: (size, k * block), to: (size, (k + 1) * block)) }
        for k in (0..<blocks).reversed() { side(inner: (k, blocks - 1), outer: (k, blocks), from: ((k + 1) * block, size), to: (k * block, size)) }
        for k in (0..<blocks).reversed() { side(inner: (0, k), outer: (-1, k), from: (0, (k + 1) * block), to: (0, k * block)) }
        addSkirt(to: &mesh, ring: ring, depth: skirt)
        return mesh
    }

    /// A ring of vertices `depth` below the edge of a tile, joined to it in both directions (against cracks between tiles).
    static func addSkirt(to mesh: inout MeshData, ring: [UInt32], depth: Float) {
        let start = mesh.positions.count
        for edge in ring {
            mesh.positions.append(mesh.positions[Int(edge)] - SIMD3<Float>(0, depth, 0))
            mesh.uvs.append(mesh.uvs[Int(edge)])
        }
        for k in 0..<ring.count {
            let next = (k + 1) % ring.count
            let a = ring[k], b = ring[next], ad = UInt32(start + k), bd = UInt32(start + next)
            mesh.indices += [a, b, bd, a, bd, ad, a, bd, b, a, ad, bd]
        }
    }
}
