// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The light of the street lamps by night: a pool of light on the road and the ground under each lamp, and a shine around its head.
/// Drawn as see-through surfaces over what is there; nothing is really lit.
public enum LampLight {
    /// The head of a lamp and its place along the route (m).
    public struct Lamp: Sendable, Equatable {
        public var head: SIMD3<Float>
        public var along: Double
        public init(head: SIMD3<Float>, along: Double) { self.head = head; self.along = along }
    }

    static let radius = 8.5, shine: Float = 1.3
    /// Above the road (it has the same triangles; the patch of a joining street can stand out of it by some centimetres and hid the light) and above the ground.
    static let roadLift = 0.14, groundLift = 0.12
    public static let colour = SIMD3<Float>(1, 0.84, 0.56)
    public static let size = 64

    /// White, with two round soft spots as its opacity (2 `size` x `size`, RGBA): the pool on the left, the shine on the right.
    public static func pixels(strength: Float) -> [UInt8] {
        var pixels: [UInt8] = []
        for row in 0..<size {
            for column in 0..<size * 2 {
                let x = (Float(column % size) + 0.5) / Float(size) * 2 - 1, y = (Float(row) + 0.5) / Float(size) * 2 - 1, inside = max(1 - x * x - y * y, 0)
                let near = x * x + y * y, light = column < size ? 0.13 * inside * inside : inside * (0.6 * exp(-near / 0.02) + 0.28 * exp(-near / 0.16))
                pixels += [255, 255, 255, UInt8(min(light * strength, 1) * 255)]
            }
        }
        return pixels
    }

    /// `heightAt`: the ground before it is lowered beside the road.
    public static func mesh(lamps: [Lamp], route: LocalRoute, surfaces: RouteSurfaces, levels: RoadLevels = RoadLevels(), heightAt: (_ east: Double, _ north: Double) -> Double?) -> MeshData {
        var mesh = MeshData()
        for lamp in lamps {
            let middle = SIMD2(Double(lamp.head.x), Double(-lamp.head.z))
            let rows = sections(from: lamp.along - radius, to: lamp.along + radius, route: route, surfaces: surfaces, levels: levels, inTunnels: false, beside: { s in
                let p = route.point(at: s), t = route.tangent(at: s)
                return max(simd_dot(middle - p, SIMD2(t.y, -t.x)).magnitude + radius, surfaces.width(at: s) / 2 + 1)
            }, heightAt: heightAt)
            join(rows, into: &mesh) { _, _, q in
                let d = (q - middle) / radius
                return SIMD2(Float(0.25 + min(max(d.x, -1), 1) * 0.25), Float(0.5 + min(max(d.y, -1), 1) * 0.5))
            } shows: { uvs in uvs.contains { simd_distance($0 * SIMD2(2, 1), SIMD2(0.5, 0.5)) < 0.5 } }
            // The shine: an upright surface across the way, as the rider sees it.
            let t = route.tangent(at: lamp.along), across = SIMD3(Float(t.y), 0, Float(t.x)) * shine, up = SIMD3<Float>(0, shine, 0), c = lamp.head
            mesh.addTexturedQuad(c - across - up, c + across - up, c + across + up, c - across + up,
                                 uvA: SIMD2(0.5, 0), uvB: SIMD2(1, 0), uvC: SIMD2(1, 1), uvD: SIMD2(0.5, 1), awayFrom: c + simd_cross(across, up))
        }
        return mesh
    }

    // MARK: A surface on the road and the ground beside it

    /// A cross section of the road: points from left to right, `edges` on the road, the rest on the ground beside it.
    struct Section {
        struct Point { var position: SIMD3<Float>; var place: SIMD2<Double>; var lateral: Double }
        var along: Double
        var points: [Point]
    }
    /// Points on the ground on each side of a section.
    static let outside = 5

    /// The same cross sections as `SceneryChunk` has (every 3 m, straight from edge to edge), so the surface lies flat on the ribbon. `nil`: where the
    /// ground is not known, or in a tunnel. `beside`: how far a section reaches to the side.
    static func sections(from: Double, to: Double, route: LocalRoute, surfaces: RouteSurfaces, levels: RoadLevels, inTunnels: Bool, beside: (Double) -> Double,
                         heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Section?] {
        let spacing = SceneryChunk.stationSpacing, first = max(Int((from / spacing).rounded(.down)), 0), last = max(Int((to / spacing).rounded(.up)), first)
        return (first...last).filter { Double($0) * spacing <= route.totalMeters }.map { k in
            let s = Double(k) * spacing, p = route.point(at: s), t = route.tangent(at: s), right = SIMD2(t.y, -t.x), half = surfaces.width(at: s) / 2
            guard let ground = heightAt(p.x, p.y) else { return nil }
            let level = levels.resolve(at: s, ground: ground), centre = level.height
            guard level.mode != .tunnel || inTunnels else { return nil }
            let lift = surfaces.lift(at: s) + roadLift, reach = beside(s)
            func edge(_ side: Double) -> Double {
                level.mode != .ground ? centre : min(max(heightAt(p.x + right.x * half * side, p.y + right.y * half * side) ?? centre, centre - 0.6), centre + 0.6)
            }
            func point(_ lateral: Double, _ height: Double) -> Section.Point {
                let q = p + right * lateral
                return .init(position: SIMD3(Float(q.x), Float(height), Float(-q.y)), place: q, lateral: lateral)
            }
            func onGround(_ lateral: Double) -> Section.Point {
                let q = p + right * lateral
                // (On a bridge and in a tunnel there is nothing beside the road.)
                return point(lateral, level.mode != .ground ? -.infinity : (heightAt(q.x, q.y) ?? centre) - surfaces.trench(route: route, east: q.x, north: q.y) + groundLift)
            }
            let far = (0..<outside).map { half + 0.05 + max(reach - half, 0) * Double($0) / Double(outside - 1) }
            return Section(along: s, points: far.reversed().map { onGround(-$0) } + [point(-half, edge(-1) + lift), point(half, edge(1) + lift)] + far.map { onGround($0) })
        }
    }

    /// Joins the sections to a surface; a piece of it is left out when `shows` says so for the coordinates of its corners.
    static func join(_ sections: [Section?], into mesh: inout MeshData, uv: (_ along: Double, _ lateral: Double, _ place: SIMD2<Double>) -> SIMD2<Float>, shows: ([SIMD2<Float>]) -> Bool) {
        for (a, b) in zip(sections, sections.dropFirst()) {
            guard let a, let b else { continue }
            // (Between the road and the ground beside it there is a step: nothing is drawn there.)
            for i in 0..<a.points.count - 1 where i != outside - 1 && i != outside + 1 {
                let corners = [a.points[i], b.points[i], b.points[i + 1], a.points[i + 1]]
                guard corners.allSatisfy({ $0.position.y.isFinite }) else { continue }
                let uvs = corners.enumerated().map { n, c in uv(n == 0 || n == 3 ? a.along : b.along, c.lateral, c.place) }
                guard shows(uvs) else { continue }
                mesh.addTexturedQuad(corners[0].position, corners[1].position, corners[2].position, corners[3].position, uvA: uvs[0], uvB: uvs[1], uvC: uvs[2], uvD: uvs[3],
                                     awayFrom: corners[0].position - SIMD3(0, 20, 0))
            }
        }
    }
}
