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
    /// Above the road (whose triangles are split another way, so it needs some room) and above the ground.
    static let roadLift = 0.22, groundLift = 0.12
    public static let colour = SIMD3<Float>(1, 0.84, 0.56)
    public static let size = 64

    /// White, with two round soft spots as its opacity (2 `size` x `size`, RGBA): the pool on the left, the shine on the right.
    public static func pixels(strength: Float) -> [UInt8] {
        var pixels: [UInt8] = []
        for row in 0..<size {
            for column in 0..<size * 2 {
                let x = (Float(column % size) + 0.5) / Float(size) * 2 - 1, y = (Float(row) + 0.5) / Float(size) * 2 - 1, inside = max(1 - x * x - y * y, 0)
                let near = x * x + y * y, light = column < size ? 0.17 * inside * inside : inside * (0.6 * exp(-near / 0.02) + 0.28 * exp(-near / 0.16))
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
            // The same cross sections of the road as `SceneryChunk` has (every 3 m), so the pool lies flat on the ribbon.
            let spacing = SceneryChunk.stationSpacing, first = max(Int((lamp.along - radius) / spacing), 0), last = Int(((lamp.along + radius) / spacing).rounded(.up))
            // (`nil`: in a tunnel, or where the ground is not known.)
            var rows: [[(position: SIMD3<Float>, uv: SIMD2<Float>)]?] = []
            for k in first...max(last, first) where Double(k) * spacing <= route.totalMeters {
                let s = Double(k) * spacing, p = route.point(at: s), t = route.tangent(at: s), right = SIMD2(t.y, -t.x), half = surfaces.width(at: s) / 2
                guard let ground = heightAt(p.x, p.y) else { rows.append(nil); continue }
                let level = levels.resolve(at: s, ground: ground), centre = level.height
                guard level.mode != .tunnel else { rows.append(nil); continue }
                let lift = surfaces.lift(at: s) + roadLift, reach = max(simd_dot(middle - p, right).magnitude + radius, half + 1)
                func edge(_ side: Double) -> Double { level.mode == .bridge ? centre : min(max(heightAt(p.x + right.x * half * side, p.y + right.y * half * side) ?? centre, centre - 0.6), centre + 0.6) }
                func point(_ lateral: Double, _ height: Double) -> (SIMD3<Float>, SIMD2<Float>) {
                    let q = p + right * lateral, d = (q - middle) / radius
                    return (SIMD3(Float(q.x), Float(height), Float(-q.y)), SIMD2(Float(0.25 + min(max(d.x, -1), 1) * 0.25), Float(0.5 + min(max(d.y, -1), 1) * 0.5)))
                }
                func beside(_ lateral: Double) -> (SIMD3<Float>, SIMD2<Float>) {
                    let q = p + right * lateral
                    return point(lateral, (heightAt(q.x, q.y) ?? centre) - surfaces.trench(route: route, east: q.x, north: q.y) + groundLift)
                }
                let steps = 4
                let outside = (0...steps).map { half + 0.05 + (reach - half) * Double($0) / Double(steps) }
                rows.append(outside.reversed().map { beside(-$0) } + [point(-half, edge(-1) + lift), point(0, centre + lift), point(half, edge(1) + lift)] + outside.map { beside($0) })
            }
            for (a, b) in zip(rows, rows.dropFirst()) {
                guard let a, let b else { continue }
                for i in 0..<a.count - 1 {
                    // (Between the road and the ground beside it there is a step: nothing is drawn there.)
                    if i == 4 || i == 7 { continue }
                    let corners = [a[i], b[i], b[i + 1], a[i + 1]]
                    guard corners.contains(where: { simd_distance($0.uv * SIMD2(2, 1), SIMD2(0.5, 0.5)) < 0.5 }) else { continue }
                    let below = a[i].position - SIMD3(0, 20, 0)
                    mesh.addTexturedQuad(corners[0].position, corners[1].position, corners[2].position, corners[3].position,
                                         uvA: corners[0].uv, uvB: corners[1].uv, uvC: corners[2].uv, uvD: corners[3].uv, awayFrom: below)
                }
            }
            // The shine: an upright surface across the way, as the rider sees it.
            let t = route.tangent(at: lamp.along), across = SIMD3(Float(t.y), 0, Float(t.x)) * shine, up = SIMD3<Float>(0, shine, 0), c = lamp.head
            mesh.addTexturedQuad(c - across - up, c + across - up, c + across + up, c - across + up,
                                 uvA: SIMD2(0.5, 0), uvB: SIMD2(1, 0), uvC: SIMD2(1, 1), uvD: SIMD2(0.5, 1), awayFrom: c + simd_cross(across, up))
        }
        return mesh
    }
}
