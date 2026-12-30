// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Balconies and dormers of the houses people live in. The map hardly ever knows them, so they are chosen from the place, like the shutters: the same
/// house always looks the same.
struct HouseDetail {
    typealias Index = ObjectPalette.Index
    /// The outline, counter-clockwise, and the ground at its corners.
    var ring: [SIMD2<Double>]
    var ground: [Double]
    var centre: SIMD2<Double>
    /// Unit vector along the ridge.
    var axis: SIMD2<Double>
    var halfWidth: Double
    /// Lowest ground, wall height up to the eaves and from there to the ridge (0 = flat roof).
    var level: Double
    var wall: Double
    var rise: Double
    var seed: Int
    var wallIndex: Int
    var roofIndex: Int
    /// Whether nothing else stands at a place (the neighbour's wall).
    var isOpen: (SIMD2<Double>) -> Bool

    static let depth = 1.1
    private static let storey = 2.9, doorHeight = 2.05, panel = 0.95

    static func isSomebodyIn(house: Int) -> Bool { WallTexture.hash(house, 0, 81) > 0.17 }
    /// Whether there is light in a window after sunset: in about four of ten, and in none of every sixth house.
    static func isLit(house: Int, window: Int) -> Bool { isSomebodyIn(house: house) && WallTexture.hash(house, window, 82) < 0.45 }

    private var side: SIMD2<Double> { SIMD2(-axis.y, axis.x) }
    private func roofHeight(_ p: SIMD2<Double>) -> Double {
        level + wall + (rise > 0 ? rise * (1 - min(abs(simd_dot(p - centre, side)) / halfWidth, 1)) : 0)
    }
    private func scene(_ p: SIMD2<Double>, _ h: Double) -> SIMD3<Float> { SIMD3(Float(p.x), Float(h), Float(-p.y)) }
    private var storeys: Int { min(max(Int((wall - 0.5) / Self.storey + 0.05), 1), 10) }

    // MARK: Balconies

    /// The wall for the balconies: the longest one that does not look north, on nearly level ground, with open air in front of it.
    func balconyEdge() -> Int? {
        ring.indices.filter { i in
            let j = (i + 1) % ring.count
            let d = ring[j] - ring[i], length = simd_length(d)
            guard length >= 6.4, abs(ground[i] - ground[j]) <= 0.8 else { return false }
            let outward = SIMD2(d.y, -d.x) / length
            guard outward.y < 0.35 else { return false }
            return [0.1, 0.5, 0.9].allSatisfy { share in
                [Self.depth, 2.5].allSatisfy { reach in
                    let p = ring[i] + d * share + outward * reach
                    return isOpen(p) && !PolygonTriangulator.contains(ring, p)
                }
            }
        }.max { a, b in
            simd_distance(ring[a], ring[(a + 1) % ring.count]) < simd_distance(ring[b], ring[(b + 1) % ring.count])
        }
    }

    /// Houses with two or three storeys: one long wooden balcony on an upper storey (two on some). Blocks: small ones, one above the other.
    func balconies() -> MeshData {
        var mesh = MeshData()
        guard storeys >= 2, let edge = balconyEdge() else { return mesh }
        let next = (edge + 1) % ring.count
        let a = ring[edge], d = ring[next] - a, length = simd_length(d), along = d / length
        let base = (ground[edge] + ground[next]) / 2
        let columns = max(Int(length / 3.2), 1), column = length / Double(columns)
        if storeys >= 4 || rise == 0 {
            guard storeys >= 3, seed % 4 != 0 else { return mesh }
            // On every second row of windows; the door stands in for the window.
            for n in stride(from: columns % 2 == 0 ? 0 : 1, to: columns, by: 2).prefix(8) {
                for floor in 1..<storeys {
                    let middle = (Double(n) + 0.5) * column
                    add(from: a + along * (middle - 1.2), to: a + along * (middle + 1.2), floor: base + Self.storey * Double(floor), doors: [1.2], wood: false,
                        to: &mesh)
                }
            }
            return mesh
        }
        guard seed % 5 < 3 else { return mesh }
        for floor in 1..<storeys where floor == 1 || seed % 2 == 0 {
            let height = base + Self.storey * Double(floor)
            // As long as the wall, but no further than the roof lets somebody stand (a gable end gets narrow at the top).
            var from = 0.5, to = length - 0.5
            func fits(_ x: Double) -> Bool { roofHeight(a + along * x) >= height + 2.2 }
            while from < to, !fits(from) { from += 0.25 }
            while to > from, !fits(to) { to -= 0.25 }
            guard to - from >= 3 else { continue }
            if to - from > 14 { (from, to) = ((from + to) / 2 - 7, (from + to) / 2 + 7) }
            // The doors stand between two rows of windows.
            let doors = (1..<max(columns, 1)).map { Double($0) * column }.filter { $0 > from + 0.6 && $0 < to - 0.6 }
            let door = doors.min { abs($0 - (from + to) / 2) < abs($1 - (from + to) / 2) }
            add(from: a + along * from, to: a + along * to, floor: height, doors: door.map { [$0 - from] } ?? [], wood: true, to: &mesh)
        }
        return mesh
    }

    /// One balcony between two points of a wall (outside is to the right of the way from the first to the second one).
    private func add(from a: SIMD2<Double>, to b: SIMD2<Double>, floor: Double, doors: [Double], wood: Bool, to mesh: inout MeshData) {
        let length = simd_distance(a, b), along = (b - a) / length, outward = SIMD2(along.y, -along.x)
        let onWood = wallIndex == Index.wallWood
        let boards = ObjectPalette.uv(wood ? (onWood ? Index.shutterBrown : Index.balconyWood) : ([Index.wallWhite, Index.wallStone, Index.wallConcrete].contains(wallIndex) && seed % 2 == 0 ? Index.shutterBrown : Index.metal))
        let trim = ObjectPalette.uv(wood ? (onWood ? Index.balconyWood : Index.shutterBrown) : Index.trimLight)
        let slab = ObjectPalette.uv(wood ? Index.wallWood : Index.trimLight), under = ObjectPalette.uv(wood ? Index.wallWood : Index.platform)
        func p(_ x: Double, _ out: Double, _ up: Double) -> SIMD3<Float> { scene(a + along * x + outward * out, floor + up) }
        /// A box without its back: seen from outside, from above and from below.
        func box(_ x0: Double, _ x1: Double, _ o0: Double, _ o1: Double, _ u0: Double, _ u1: Double, _ uv: SIMD2<Float>, bottom: SIMD2<Float>? = nil) {
            let inside = p((x0 + x1) / 2, (o0 + o1) / 2, (u0 + u1) / 2)
            mesh.addFlatQuad(p(x0, o1, u0), p(x1, o1, u0), p(x1, o1, u1), p(x0, o1, u1), uv: uv, awayFrom: inside)
            mesh.addFlatQuad(p(x0, o0, u0), p(x0, o1, u0), p(x0, o1, u1), p(x0, o0, u1), uv: uv, awayFrom: inside)
            mesh.addFlatQuad(p(x1, o0, u0), p(x1, o1, u0), p(x1, o1, u1), p(x1, o0, u1), uv: uv, awayFrom: inside)
            mesh.addFlatQuad(p(x0, o0, u1), p(x1, o0, u1), p(x1, o1, u1), p(x0, o1, u1), uv: uv, awayFrom: inside)
            if let bottom { mesh.addFlatQuad(p(x0, o0, u0), p(x1, o0, u0), p(x1, o1, u0), p(x0, o1, u0), uv: bottom, awayFrom: inside) }
        }
        box(0, length, 0, Self.depth, -0.18, 0, slab, bottom: under)
        // The panels in front and at both ends (thin boxes, open to the slab), a hand rail, and posts that divide the front.
        box(0, length, Self.depth - 0.05, Self.depth, 0.08, Self.panel - 0.06, boards, bottom: boards)
        mesh.addFlatQuad(p(0, Self.depth - 0.05, 0.08), p(length, Self.depth - 0.05, 0.08), p(length, Self.depth - 0.05, Self.panel), p(0, Self.depth - 0.05, Self.panel),
                         uv: boards, awayFrom: p(length / 2, Self.depth, 0.5))
        for x in [0.0, length] {
            for direction in [-1.0, 1.0] {
                mesh.addFlatQuad(p(x, 0, 0.08), p(x, Self.depth, 0.08), p(x, Self.depth, Self.panel), p(x, 0, Self.panel), uv: boards,
                                 awayFrom: p(x + direction, 0.5, 0.5))
            }
        }
        box(-0.04, length + 0.04, Self.depth - 0.09, Self.depth + 0.04, Self.panel - 0.06, Self.panel + 0.02, trim, bottom: trim)
        let posts = max(Int((length / 1.7).rounded()), 1)
        for n in 0...posts {
            let x = 0.05 + (length - 0.1) * Double(n) / Double(posts)
            mesh.addFlatQuad(p(x - 0.05, Self.depth + 0.02, -0.18), p(x + 0.05, Self.depth + 0.02, -0.18), p(x + 0.05, Self.depth + 0.02, Self.panel),
                             p(x - 0.05, Self.depth + 0.02, Self.panel), uv: trim, awayFrom: p(x, 0, 0.5))
        }
        // The glass doors, in front of a window's frame and sill.
        for x in doors {
            let inside = p(x, -1, 1)
            let glass = Self.isLit(house: seed, window: 100 + Int(floor)) ? Index.windowLit : Index.window
            for (half, out, top, index) in [(0.52, 0.13, Self.doorHeight + 0.07, Index.frameWhite), (0.44, 0.15, Self.doorHeight, glass)] {
                mesh.addFlatQuad(p(x - half, out, 0), p(x + half, out, 0), p(x + half, out, top), p(x - half, out, top), uv: ObjectPalette.uv(index),
                                 awayFrom: inside)
            }
        }
    }

    // MARK: Dormers

    static let dormerWall = 1.0, dormerRise = 0.38, dormerHalf = 0.72

    /// Where the dormers stand: metres along the ridge from the middle, and the side of the roof (-1 or 1).
    func dormerPlaces() -> [(along: Double, side: Double)] {
        guard rise > 0, storeys >= 2, ring.count <= 12, (seed / 11) % 5 < 2 else { return [] }
        let slope = rise / halfWidth, front = halfWidth * 0.74
        // Its ridge has to run into the roof before the ridge of the house.
        guard front - (Self.dormerWall + Self.dormerRise) / slope > 0.2 else { return [] }
        let reach = ring.map { abs(simd_dot($0 - centre, axis)) }.max() ?? 0
        guard reach >= 4 else { return [] }
        let count = min(Int(reach / 3.5), 3)
        var places: [(Double, Double)] = []
        for n in 0..<count {
            let along = (Double(n) - Double(count - 1) / 2) * 2 * reach / Double(count + 1) * 1.1
            for side in [-1.0, 1.0] {
                let corners = [(-1.1, front + 0.6), (1.1, front + 0.6), (-1.1, 0.3), (1.1, 0.3)]
                if corners.allSatisfy({ PolygonTriangulator.contains(ring, centre + axis * (along + $0.0) + self.side * (side * $0.1)) }) { places.append((along, side)) }
            }
        }
        return places
    }

    func dormers() -> MeshData {
        var mesh = MeshData()
        let slope = rise / halfWidth, front = halfWidth * 0.74, half = Self.dormerHalf
        let foot = level + wall + rise - slope * front, eaves = foot + Self.dormerWall, top = eaves + Self.dormerRise
        let backEaves = front - Self.dormerWall / slope, backTop = front - (Self.dormerWall + Self.dormerRise) / slope
        for place in dormerPlaces() {
            func p(_ x: Double, _ out: Double, _ h: Double) -> SIMD3<Float> { scene(centre + axis * (place.along + x) + side * (place.side * out), h) }
            let inside = p(0, (front + backEaves) / 2, foot + 0.3)
            let walls = ObjectPalette.uv(wallIndex), roof = ObjectPalette.uv(roofIndex), trim = ObjectPalette.uv(Index.trimLight)
            // The front with its small gable, and the two cheeks.
            mesh.addFlatQuad(p(-half, front, foot), p(half, front, foot), p(half, front, eaves), p(-half, front, eaves), uv: walls, awayFrom: inside)
            mesh.addFlatTriangle(p(-half, front, eaves), p(half, front, eaves), p(0, front, top), uv: walls, awayFrom: inside)
            for x in [-half, half] {
                mesh.addFlatTriangle(p(x, front, foot), p(x, front, eaves), p(x, backEaves, eaves), uv: walls, awayFrom: inside)
            }
            // The roof reaches 20 cm over the front and 12 cm over the cheeks, where it goes on falling; its underside is seen from the road.
            let over = 0.12, drop = Self.dormerRise / half * over, rim = front + 0.2
            for x in [-1.0, 1.0] {
                let edge = x * (half + over), low = eaves - drop, back = front - (low - foot) / slope
                let corners = [p(0, rim, top), p(0, backTop, top), p(edge, back, low), p(edge, rim, low)]
                mesh.addFlatQuad(corners[0], corners[1], corners[2], corners[3], uv: roof, awayFrom: inside)
                mesh.addFlatQuad(corners[0], corners[1], corners[2], corners[3], uv: ObjectPalette.uv(Index.wallWood), awayFrom: p(0, front, top + 20))
                // The board at the front.
                mesh.addFlatQuad(p(0, rim, top), p(edge, rim, low), p(edge, rim, low - 0.1), p(0, rim, top - 0.1), uv: trim, awayFrom: inside)
            }
            let glass = Self.isLit(house: seed, window: 200 + Int(place.along * place.side)) ? Index.windowLit : Index.window
            for (w, out, bottom, height, index) in [(0.50, 0.02, 0.14, 0.86, Index.frameWhite), (0.41, 0.04, 0.22, 0.70, glass)] {
                mesh.addFlatQuad(p(-w, front + out, foot + bottom), p(w, front + out, foot + bottom), p(w, front + out, foot + bottom + height),
                                 p(-w, front + out, foot + bottom + height), uv: ObjectPalette.uv(index), awayFrom: inside)
            }
        }
        return mesh
    }
}
