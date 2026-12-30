// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Level crossings: where the ride's road crosses a railway line from the map. The rails run over the road (with a plank deck between them,
/// so the rider rolls over them), and a crossbuck (two white beams on a post, red lights below) stands on each side of the road in front of
/// the crossing, looking at the rider. Railways that run along the road (angle under about 25 degrees) are not crossings.
public enum LevelCrossingMesh {
    public struct Crossing: Sendable, Equatable {
        /// The spot on the route where the rails cross it.
        public var position: SIMD2<Double>
        /// Distance along the route there.
        public var along: Double
        /// Direction of the rails (unit, local east/north).
        public var direction: SIMD2<Double>
    }

    public struct Result: Sendable {
        public var mesh = MeshData()
        /// Crossings left out because the terrain height there is not loaded yet.
        public var skipped = 0
        public var count = 0
    }

    /// Smallest angle (cosine) between rails and road for a crossing: the rails must be more than about 25 degrees off the road's direction.
    public static let maximumCosine: Double = 0.9
    /// Two crossings nearer than this along the route are one (a double track is drawn as one crossing).
    public static let mergeDistance: Double = 12
    /// How far in front of the rails the crossbuck stands (m).
    public static let signDistance: Double = 6
    public static let signHeight: Float = 2.4

    /// The places where the route crosses a railway line (platforms, bridges and tunnels do not count), in the order of the lines.
    public static func crossings(railways: [OSMRailway], route: LocalRoute) -> [Crossing] {
        var found: [Crossing] = []
        guard !route.isEmpty else { return found }
        for line in railways where !line.isPlatform && !line.isBridge && !line.isTunnel && line.points.count >= 2 {
            for i in 0..<(line.points.count - 1) {
                let a = line.points[i], b = line.points[i + 1]
                let length = hypot(b.x - a.x, b.y - a.y)
                guard length > 0.5 else { continue }
                let direction = (b - a) / length
                var at = 0.0
                while at <= length {
                    let p = a + direction * at
                    at += 1.0
                    guard let hit = route.nearest(east: p.x, north: p.y, limit: 3), hit.distance < 0.8 else { continue }
                    let t = route.tangent(at: hit.along)
                    guard abs(t.x * direction.x + t.y * direction.y) < maximumCosine else { continue }
                    if found.contains(where: { abs($0.along - hit.along) < mergeDistance }) { continue }
                    found.append(Crossing(position: route.point(at: hit.along), along: hit.along, direction: direction))
                }
            }
        }
        return found
    }

    public static func build(crossings: [Crossing], route: LocalRoute, roadWidth: Double, heightAt: (_ east: Double, _ north: Double) -> Double?,
                             limit: Int = 40) -> Result {
        var result = Result()
        for crossing in crossings {
            guard result.count < limit else { break }
            guard let h = heightAt(crossing.position.x, crossing.position.y) else { result.skipped += 1; continue }
            build(into: &result.mesh, crossing: crossing, route: route, roadWidth: roadWidth, groundY: Float(h), heightAt: heightAt)
            result.count += 1
        }
        return result
    }

    static func build(into mesh: inout MeshData, crossing: Crossing, route: LocalRoute, roadWidth: Double, groundY: Float,
                      heightAt: (Double, Double) -> Double?) {
        func scene(_ p: SIMD2<Double>, _ y: Float) -> SIMD3<Float> { SIMD3(Float(p.x), y, Float(-p.y)) }
        let t = route.tangent(at: crossing.along)
        let d = crossing.direction
        let metal = ObjectPalette.Index.metal
        // Rails: across the road, two beams 1.44 m apart, along the rail direction; a plank deck between them and a little beyond.
        // The rails run to 5 m from the middle of the road, where the ballast of the street mesh begins.
        let reach = max(roadWidth / 2 + 1.2, 5)
        let deckReach = roadWidth / 2 + 1.0
        let side = SIMD2<Double>(-t.y, t.x)
        let railForward = SIMD3<Float>(Float(d.x), 0, Float(-d.y))
        let railRight = SIMD3<Float>(Float(d.y), 0, Float(d.x))
        let deckBase = scene(crossing.position, groundY + 0.03)
        mesh.addOrientedBox(base: deckBase, right: railRight, forward: railForward, halfRight: 1.1, halfForward: Float(deckReach),
                            height: 0.03, paletteIndex: ObjectPalette.Index.tyre)
        for offset in [-0.72, 0.72] {
            let centre = crossing.position + SIMD2(d.y, -d.x) * offset
            mesh.addBeam(from: scene(centre - d * reach, groundY + 0.09), to: scene(centre + d * reach, groundY + 0.09), width: 0.12, height: 0.07,
                         paletteIndex: metal)
        }
        // Crossbucks on both sides of the road, in front of the crossing, facing the rider.
        for sideSign in [-1.0, 1.0] {
            let spot = crossing.position - t * signDistance + side * (sideSign * (roadWidth / 2 + 1.6))
            let y = Float(heightAt(spot.x, spot.y) ?? Double(groundY)) - 0.05
            let facing = SIMD3<Float>(Float(-t.x), 0, Float(t.y))
            let right = SIMD3<Float>(Float(-t.y), 0, Float(-t.x))
            mesh.addOrientedBox(base: scene(spot, y), right: right, forward: facing, halfRight: 0.05, halfForward: 0.05, height: signHeight,
                                paletteIndex: metal)
            let hub = scene(spot, y + signHeight - 0.45) + facing * 0.06
            let up = SIMD3<Float>(0, 0.4, 0)
            mesh.addBeam(from: hub - right * 0.55 - up, to: hub + right * 0.55 + up, width: 0.1, height: 0.1, paletteIndex: ObjectPalette.Index.postWhite)
            mesh.addBeam(from: hub - right * 0.55 + up, to: hub + right * 0.55 - up, width: 0.1, height: 0.1, paletteIndex: ObjectPalette.Index.postWhite)
            // Two red lamps under the cross.
            for lamp: Float in [-0.22, 0.22] {
                mesh.addOrientedBox(base: scene(spot, y + signHeight - 1.15) + facing * 0.08 + right * lamp, right: right, forward: facing,
                                    halfRight: 0.09, halfForward: 0.03, height: 0.18, paletteIndex: ObjectPalette.Index.postRed)
            }
        }
    }

    /// The red lamps of both crossbucks, two and two (left, right): where a lit disc lies in front of each, and its turn (a disc looks along +z).
    public static func lamps(_ crossing: Crossing, route: LocalRoute, roadWidth: Double, heightAt: (_ east: Double, _ north: Double) -> Double?) -> [(position: SIMD3<Float>, yaw: Float)] {
        let t = route.tangent(at: crossing.along), side = SIMD2<Double>(-t.y, t.x), facing = SIMD3<Float>(Float(-t.x), 0, Float(t.y)), right = SIMD3<Float>(Float(-t.y), 0, Float(-t.x))
        return [-1.0, 1.0].flatMap { sign -> [(position: SIMD3<Float>, yaw: Float)] in
            let spot = crossing.position - t * signDistance + side * (sign * (roadWidth / 2 + 1.6))
            guard let h = heightAt(spot.x, spot.y) else { return [] }
            let base = SIMD3(Float(spot.x), Float(h) - 0.05 + signHeight - 1.15 + 0.09, Float(-spot.y)) + facing * 0.125
            return [Float(-0.22), 0.22].map { (base + right * $0, atan2(facing.x, facing.z)) }
        }
    }
}
