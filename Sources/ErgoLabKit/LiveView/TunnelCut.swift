// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The inside of the tunnels of the ride's road, cut out of the ground. The road runs straight from portal to portal (`RoadLevels`); where the hill over
/// it is lower than the roof, the surface of the ground went through the tube and lay on the road.
public struct TunnelCut: Sendable {
    /// What a tunnel was cut with. When it changes (portal heights that came later, another width), the ground has to be built again.
    public struct Key: Sendable, Equatable {
        public var range: ClosedRange<Double>
        public var startGround, endGround, width: Double

        /// `nil` for a stretch that is not a tunnel.
        public init?(_ span: RoadLevels.Span, surfaces: RouteSurfaces) {
            guard span.mode == .tunnel else { return nil }
            (range, startGround, endGround) = (span.range, span.startGround, span.endGround)
            width = surfaces.width(at: (span.range.lowerBound + span.range.upperBound) / 2)
        }
    }

    /// A half space: what has `dot(normal, p) > offset` is outside.
    private struct Plane { var normal: SIMD3<Float>, offset: Float }
    /// The tube between two road stations: outside of one of the planes is outside of the room.
    private struct Room { var planes: [Plane], low: SIMD2<Float>, high: SIMD2<Float> }
    private struct Corner { var position: SIMD3<Float>, uv: SIMD2<Float> }

    private static let cell: Float = 32
    private var rooms: [Room] = []
    private var cells: [SIMD2<Int32>: [Int]] = [:]
    public private(set) var keys: [Key] = []
    public var isEmpty: Bool { rooms.isEmpty }

    /// The road stations are those of `SceneryChunk`. (x east, y up from `baseHeight`, z south.)
    public init(route: LocalRoute, surfaces: RouteSurfaces, levels: RoadLevels, baseHeight: Double = 0, heightAt: (_ east: Double, _ north: Double) -> Double?) {
        let spacing = SceneryChunk.stationSpacing
        func station(_ k: Int) -> (centre: SIMD3<Float>, right: SIMD3<Float>, half: Float)? {
            let d = Double(k) * spacing, p = route.point(at: d), t = route.tangent(at: d)
            guard d <= route.totalMeters, let ground = heightAt(p.x, p.y) else { return nil }
            let level = levels.resolve(at: d, ground: ground)
            guard level.mode == .tunnel else { return nil }
            // (The cut ends inside the walls and the roof.)
            return (SIMD3(Float(p.x), Float(level.height - baseHeight + surfaces.lift(at: d)), Float(-p.y)), SIMD3(Float(t.y), 0, Float(t.x)),
                    Float(surfaces.width(at: d) / 2) + TunnelMesh.sideRoom + TunnelMesh.thickness / 2)
        }
        for span in levels.spans {
            guard let key = Key(span, surfaces: surfaces) else { continue }
            keys.append(key)
            let first = Int((span.range.lowerBound / spacing).rounded(.up)), last = Int((span.range.upperBound / spacing).rounded(.down))
            guard last > first else { continue }
            for k in first..<last {
                guard let a = station(k), let b = station(k + 1) else { continue }
                let corners = [a.centre - a.right * a.half, a.centre + a.right * a.half, b.centre + b.right * b.half, b.centre - b.right * b.half]
                let middle = (a.centre + b.centre) / 2, up = SIMD3<Float>(0, 1, 0)
                var planes: [Plane] = []
                for i in 0..<4 {
                    let p = corners[i], side = corners[(i + 1) % 4] - p
                    var normal = simd_cross(SIMD3(side.x, 0, side.z), up)
                    guard simd_length(normal) > 1e-4 else { continue }
                    normal = simd_normalize(normal)
                    if simd_dot(normal, middle - p) > 0 { normal = -normal }
                    planes.append(Plane(normal: normal, offset: simd_dot(normal, p)))
                }
                // The roof and the floor slope like the road.
                let along = SIMD3(b.centre.x - a.centre.x, 0, b.centre.z - a.centre.z), run = simd_length_squared(along)
                guard planes.count == 4, run > 1e-4 else { continue }
                let slope = along * ((b.centre.y - a.centre.y) / run), roof = up - slope, level = simd_dot(roof, a.centre)
                planes.append(Plane(normal: roof, offset: level + TunnelMesh.clearHeight + TunnelMesh.thickness / 2))
                planes.append(Plane(normal: -roof, offset: -(level - TunnelMesh.underFloor)))
                var low = SIMD2<Float>(repeating: .infinity), high = -low
                for c in corners { low = simd_min(low, SIMD2(c.x, c.z)); high = simd_max(high, SIMD2(c.x, c.z)) }
                for cell in Self.cells(low, high) { cells[cell, default: []].append(rooms.count) }
                rooms.append(Room(planes: planes, low: low, high: high))
            }
        }
    }

    private static func cells(_ low: SIMD2<Float>, _ high: SIMD2<Float>) -> [SIMD2<Int32>] {
        let a = SIMD2<Int32>((low / cell).rounded(.down)), b = SIMD2<Int32>((high / cell).rounded(.down))
        return (a.x...b.x).flatMap { x in (a.y...b.y).map { SIMD2(x, $0) } }
    }

    /// The ground without what lies inside a tunnel. Triangles that touch none stay as they are. (For meshes without normals, like the terrain.)
    public func apply(to mesh: MeshData) -> MeshData {
        guard !rooms.isEmpty, mesh.normals.isEmpty else { return mesh }
        var result = mesh
        result.indices.removeAll(keepingCapacity: true)
        for t in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
            let indices = mesh.indices[t..<t + 3]
            let corners = indices.map { Corner(position: mesh.positions[Int($0)], uv: mesh.uvs[Int($0)]) }
            let flat = corners.map { SIMD2($0.position.x, $0.position.z) }
            let low = simd_min(simd_min(flat[0], flat[1]), flat[2]), high = simd_max(simd_max(flat[0], flat[1]), flat[2])
            var near = Set<Int>()
            for cell in Self.cells(low, high) { for room in cells[cell] ?? [] where all(rooms[room].low .<= high) && all(rooms[room].high .>= low) { near.insert(room) } }
            var pieces = [corners], isCut = false
            for room in near.sorted() {
                var left: [[Corner]] = []
                for piece in pieces {
                    if let outside = Self.outside(piece, of: rooms[room]) { left += outside; isCut = true } else { left.append(piece) }
                }
                pieces = left
            }
            guard isCut else { result.indices += indices; continue }
            for piece in pieces {
                let base = UInt32(result.positions.count)
                result.positions += piece.map(\.position)
                result.uvs += piece.map(\.uv)
                for i in 1..<(piece.count - 1) { result.indices += [base, base + UInt32(i), base + UInt32(i + 1)] }
            }
        }
        return result
    }

    /// The parts of a convex polygon outside of a room; `nil` when nothing of it is inside.
    private static func outside(_ polygon: [Corner], of room: Room) -> [[Corner]]? {
        var rest = polygon, parts: [[Corner]] = []
        for plane in room.planes {
            let away = rest.map { simd_dot(plane.normal, $0.position) - plane.offset }
            if away.allSatisfy({ $0 > -1e-3 }) { return nil }
            if away.allSatisfy({ $0 < 1e-3 }) { continue }
            var inner: [Corner] = [], outer: [Corner] = []
            for i in rest.indices {
                let j = (i + 1) % rest.count
                if away[i] <= 0 { inner.append(rest[i]) }
                if away[i] >= 0 { outer.append(rest[i]) }
                if away[i] * away[j] < 0 {
                    let share = away[i] / (away[i] - away[j])
                    let cut = Corner(position: simd_mix(rest[i].position, rest[j].position, SIMD3(repeating: share)), uv: simd_mix(rest[i].uv, rest[j].uv, SIMD2(repeating: share)))
                    inner.append(cut)
                    outer.append(cut)
                }
            }
            if outer.count >= 3 { parts.append(outer) }
            guard inner.count >= 3 else { return nil }
            rest = inner
        }
        return parts
    }
}
