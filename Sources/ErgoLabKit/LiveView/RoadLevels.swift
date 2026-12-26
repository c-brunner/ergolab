// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Where the ride's road does not follow the ground: over a mapped bridge it runs level between the ground heights at the two ends, through a
/// mapped tunnel level between the portals (but never above the ground). The road mesh (`SceneryChunk`) and the rider and camera (which must
/// stand on the road, not on the hill above a tunnel or in the valley under a bridge) use the same spans.
public struct RoadLevels: Sendable {
    public enum Mode: Sendable, Equatable { case ground, bridge, tunnel }

    public struct Span: Sendable {
        public var range: ClosedRange<Double>
        public var startGround: Double
        public var endGround: Double
        public var mode: Mode
    }

    public private(set) var spans: [Span] = []
    public init() {}

    /// How far a tunnel darkens the light before the portal, in metres.
    public static let fade = 15.0
    /// A search reaches this far beyond the asked range, so a long bridge or tunnel is found whole.
    public static let reach = 3000.0

    /// The spans of bridges and tunnels that the route follows within `from ... to` (widened by `reach`). A span whose portal heights are not
    /// known yet (terrain not loaded) is left out.
    public static func make(route: LocalRoute, landCover: LandCoverMap?, from: Double, to: Double,
                            heightAt: (_ east: Double, _ north: Double) -> Double?) -> RoadLevels {
        var levels = RoadLevels()
        guard let landCover, !route.isEmpty, !(landCover.bridges.isEmpty && landCover.tunnels.isEmpty) else { return levels }
        let lower = from - reach, upper = to + reach
        func add(_ ranges: [ClosedRange<Double>], _ mode: Mode) {
            for range in ranges {
                let a = route.point(at: range.lowerBound), b = route.point(at: range.upperBound)
                if let ha = heightAt(a.x, a.y), let hb = heightAt(b.x, b.y) {
                    levels.spans.append(Span(range: range, startGround: ha, endGround: hb, mode: mode))
                }
            }
        }
        add(BridgeMesh.routeIntervals(route: route, bridges: landCover.bridges, from: lower, to: upper), .bridge)
        add(TunnelMesh.routeIntervals(route: route, tunnels: landCover.tunnels, from: lower, to: upper), .tunnel)
        return levels
    }

    /// The height of the road at a distance along the route, and what kind of stretch it is. `ground` is the terrain height there.
    public func resolve(at distance: Double, ground: Double) -> (height: Double, mode: Mode) {
        if let span = spans.first(where: { $0.mode == .bridge && $0.range.contains(distance) }) {
            let share = (distance - span.range.lowerBound) / max(span.range.upperBound - span.range.lowerBound, 1)
            return (max(span.startGround + (span.endGround - span.startGround) * share, ground), .bridge)
        }
        if let span = spans.first(where: { $0.mode == .tunnel && $0.range.contains(distance) }) {
            let share = (distance - span.range.lowerBound) / max(span.range.upperBound - span.range.lowerBound, 1)
            return (TunnelMesh.level(share: share, startGround: span.startGround, endGround: span.endGround, ground: ground), .tunnel)
        }
        return (ground, .ground)
    }

    /// How dark it is at a distance: 0 in the open, 1 inside a tunnel, rising smoothly over `fade` metres before a portal.
    public func darkness(at distance: Double) -> Double {
        var best = 0.0
        for span in spans where span.mode == .tunnel {
            let outside = max(span.range.lowerBound - distance, distance - span.range.upperBound, 0)
            guard outside < Self.fade else { continue }
            let x = 1 - outside / Self.fade
            best = max(best, x * x * (3 - 2 * x))
        }
        return best
    }
}
