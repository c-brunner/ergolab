// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The coarse terrain levels (zoom 12 and 10) around the finer ones. A tile of a finer level covers exactly one of the 4 x 4 blocks of a tile
/// two zoom levels below, and where it is drawn that block is left out (`CoarseMesh.cut`): every place is drawn by one level only. So the
/// coarse levels need not be lowered to stay out of sight, and where the fine terrain ends the coarse one is sewn to its edge.
/// (Until 28 Dec 2026 they lay whole under the finer levels, lowered near the route: the fine terrain then ended in a wall on a mountainside.)
public enum CoarseTerrain {
    /// Blocks along one side of a coarse tile.
    public static let blocksPerSide = 4

    /// The tile of the next coarser level that `tile` lies in.
    public static func parent(of tile: TileID) -> TileID { TileID(zoom: tile.zoom - 2, x: tile.x >> 2, y: tile.y >> 2) }

    /// The blocks in and around a coarse tile that finer tiles draw.
    public struct Cover: Equatable, Sendable {
        private var bits: UInt64 = 0

        /// Asks for the 4 x 4 blocks of the tile and the ring of blocks around it.
        public init(of tile: TileID, isDrawn: (TileID) -> Bool) {
            for row in -1...blocksPerSide {
                for column in -1...blocksPerSide
                where isDrawn(TileID(zoom: tile.zoom + 2, x: tile.x * blocksPerSide + column, y: tile.y * blocksPerSide + row)) {
                    bits |= Self.bit(column, row)
                }
            }
        }

        /// Column and row from -1 (the block west or north of the tile) to 4 (east or south of it).
        public func isDrawn(_ column: Int, _ row: Int) -> Bool { bits & Self.bit(column, row) != 0 }

        private static func bit(_ column: Int, _ row: Int) -> UInt64 { 1 << UInt64((row + 1) * (blocksPerSide + 2) + column + 1) }
    }

    /// Texture pixels per height pixel (each direction) of a zoom 12 tile by the distance of its nearest part from the route: 4 is the sharpness
    /// of the finest terrain (6.5 m), which such a tile can border on.
    public static func textureDetail(distanceToRoute: Double) -> Int { distanceToRoute < 3000 ? 4 : 2 }

    /// The haze of zoom 12 at a distance from the route. Close to the route it borders on the finest terrain, which has none, and is seen from
    /// 2 km away: with the full haze of the ring it looked like a picture pasted beside it.
    public static func middleHaze(full: Float, distanceToRoute: Double) -> Float {
        let t = Float(min(max((distanceToRoute - 2500) / 4500, 0), 1))
        return full * (0.15 + 0.85 * t * t * (3 - 2 * t))
    }
}

/// The surface of one coarse terrain tile, from which the blocks that a finer tile draws can be cut out again and again.
public struct CoarseMesh: Sendable {
    private let tile: TileID
    private let step: Int
    private let surface: MeshData
    /// Grid cells along one side of the tile.
    private let cells: Int
    private let skirt: Float

    /// `step` is at most 64 height pixels (one block).
    public init(tile: TileID, step: Int, frame: LocalFrame, skirt: Float, flipV: Bool, heightAt: (_ worldPixelX: Int, _ worldPixelY: Int) -> Float) {
        surface = TerrainMesh.build(tile: tile, step: step, frame: frame, baseHeight: 0, skirt: 0, flipV: flipV, heightAt: heightAt)
        cells = HeightTile.size / step
        self.tile = tile
        self.step = step
        self.skirt = skirt
    }

    /// The mesh without the blocks that finer tiles draw. Its border with them is sewn to their edge: the vertices there take the heights of
    /// the finer level (`fineHeight`, asked for world pixels two zoom levels up), one per coarse height pixel, which is the grid that the
    /// finer level has away from the route. Every open edge also has a skirt, for the finer grid near the route and the ends of the data.
    public func cut(cover: CoarseTerrain.Cover, fineHeight: (_ worldPixelX: Int, _ worldPixelY: Int) -> Float?) -> MeshData {
        let side = CoarseTerrain.blocksPerSide, size = cells / side
        var mesh = MeshData()
        mesh.positions = surface.positions
        mesh.uvs = surface.uvs
        mesh.indices.reserveCapacity(surface.indices.count)
        func vertex(_ i: Int, _ j: Int) -> Int { j * (cells + 1) + i }
        /// The fine height at a coarse height pixel of the tile.
        func fine(_ x: Int, _ y: Int) -> Float? { fineHeight((tile.x * HeightTile.size + x) * 4, (tile.y * HeightTile.size + y) * 4) }

        // Grid vertices on the edge of a finer tile.
        for row in 0...side {
            for column in 0...side {
                for k in 0..<size {
                    func sew(_ i: Int, _ j: Int, _ touches: Bool) {
                        if touches, i <= cells, j <= cells, let y = fine(i * step, j * step) { mesh.positions[vertex(i, j)].y = y }
                    }
                    let above = cover.isDrawn(column, row - 1), below = cover.isDrawn(column, row)
                    let left = cover.isDrawn(column - 1, row), corner = cover.isDrawn(column - 1, row - 1)
                    sew(column * size + k, row * size, above || below || (k == 0 && (left || corner)))
                    if k > 0 { sew(column * size, row * size + k, left || below) }
                }
            }
        }

        /// The vertices from one grid vertex to the next along the edge of a finer tile, with the ones between them.
        func sewnEdge(_ i0: Int, _ j0: Int, _ i1: Int, _ j1: Int) -> [UInt32] {
            let a = vertex(i0, j0), b = vertex(i1, j1)
            var edge = [UInt32(a)]
            for k in 1..<max(step, 1) {
                let t = Float(k) / Float(step)
                var position = mesh.positions[a] + (mesh.positions[b] - mesh.positions[a]) * t
                if let y = fine(i0 * step + (i1 - i0) * k, j0 * step + (j1 - j0) * k) { position.y = y }
                edge.append(UInt32(mesh.positions.count))
                mesh.positions.append(position)
                mesh.uvs.append(mesh.uvs[a] + (mesh.uvs[b] - mesh.uvs[a]) * t)
            }
            return edge + [UInt32(b)]
        }

        for row in 0..<side {
            for column in 0..<side where !cover.isDrawn(column, row) {
                let north = cover.isDrawn(column, row - 1), south = cover.isDrawn(column, row + 1)
                let west = cover.isDrawn(column - 1, row), east = cover.isDrawn(column + 1, row)
                let i0 = column * size, j0 = row * size, i1 = i0 + size, j1 = j0 + size
                for j in j0..<j1 {
                    for i in i0..<i1 {
                        let n = north && j == j0, s = south && j == j1 - 1, w = west && i == i0, e = east && i == i1 - 1
                        guard n || s || w || e else {
                            let first = (j * cells + i) * 6                 // six indices per cell, row by row
                            mesh.indices += surface.indices[first..<(first + 6)]
                            continue
                        }
                        // A cell on the border: a fan around its middle. The corners in the order west, south, east, north (faces up).
                        let sides: [(sewn: Bool, from: (Int, Int), to: (Int, Int))] = [
                            (w, (i, j), (i, j + 1)), (s, (i, j + 1), (i + 1, j + 1)), (e, (i + 1, j + 1), (i + 1, j)), (n, (i + 1, j), (i, j))
                        ]
                        // The middle lies on the diagonal of the two triangles that the cell had.
                        let d0 = vertex(i + 1, j), d1 = vertex(i, j + 1), middle = UInt32(mesh.positions.count)
                        mesh.positions.append((mesh.positions[d0] + mesh.positions[d1]) / 2)
                        mesh.uvs.append((mesh.uvs[d0] + mesh.uvs[d1]) / 2)
                        for part in sides {
                            let edge = part.sewn ? sewnEdge(part.from.0, part.from.1, part.to.0, part.to.1)
                                                 : [UInt32(vertex(part.from.0, part.from.1)), UInt32(vertex(part.to.0, part.to.1))]
                            for k in 0..<(edge.count - 1) { mesh.indices += [middle, edge[k], edge[k + 1]] }
                            if part.sewn { addSkirt(to: &mesh, edge: edge) }
                        }
                    }
                }
                if row == 0, !north { addSkirt(to: &mesh, edge: (i0...i1).map { UInt32(vertex($0, 0)) }) }
                if row == side - 1, !south { addSkirt(to: &mesh, edge: (i0...i1).map { UInt32(vertex($0, cells)) }) }
                if column == 0, !west { addSkirt(to: &mesh, edge: (j0...j1).map { UInt32(vertex(0, $0)) }) }
                if column == side - 1, !east { addSkirt(to: &mesh, edge: (j0...j1).map { UInt32(vertex(cells, $0)) }) }
            }
        }
        return mesh
    }

    /// A wall `skirt` deep below a row of vertices, visible from both sides.
    private func addSkirt(to mesh: inout MeshData, edge: [UInt32]) {
        guard skirt > 0 else { return }
        let start = UInt32(mesh.positions.count)
        for index in edge {
            mesh.positions.append(mesh.positions[Int(index)] - SIMD3<Float>(0, skirt, 0))
            mesh.uvs.append(mesh.uvs[Int(index)])
        }
        for k in 0..<(edge.count - 1) {
            let a = edge[k], b = edge[k + 1], ad = start + UInt32(k), bd = ad + 1
            mesh.indices += [a, b, bd, a, bd, ad, a, bd, b, a, ad, bd]
        }
    }
}
