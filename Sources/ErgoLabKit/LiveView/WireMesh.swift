// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Power lines and lifts from the map: a pole at every point of the way (a wooden pole with a short arm for a minor line, a tall metal pylon with
/// a wide arm for a high-voltage line, a pylon with an arm for a cable car, chair lift or drag lift) and cables that sag between the poles
/// (two or three, thin dark beams). Poles that would stand on the ride's road are left out; the cables stay.
public enum WireMesh {
    public struct Result: Sendable {
        public var mesh = MeshData()
        /// The cabins and chairs, which move: the scene draws them (`LiftLine`), the mesh has only the poles and cables.
        public var lifts: [LiftLine] = []
        /// Lines left out because the terrain height at one of their poles is not loaded yet.
        public var skipped = 0
        public var count = 0
    }

    struct Style {
        var poleHeight: Float
        var poleHalf: Float
        var armHalf: Float
        var offsets: [Double]
        var wood: Bool
        var cable: Float
    }

    static func style(_ kind: WireKind) -> Style {
        switch kind {
        case .powerHigh: return Style(poleHeight: 24, poleHalf: 0.3, armHalf: 3.2, offsets: [-3, 0, 3], wood: false, cable: 0.06)
        case .powerLow: return Style(poleHeight: 9, poleHalf: 0.12, armHalf: 1.0, offsets: [-0.9, 0.9], wood: true, cable: 0.04)
        case .lift: return Style(poleHeight: 9, poleHalf: 0.25, armHalf: 1.4, offsets: [-1.2, 1.2], wood: false, cable: 0.06)
        }
    }

    /// How far a cable sags in the middle of a span, as a share of the span.
    public static let sagShare = 0.02
    /// Nearest a pole may stand to the middle of the ride's road.
    public static let poleClearance: Double = 4

    public static func build(wires: [OSMWire], heightAt: (_ east: Double, _ north: Double) -> Double?, avoiding route: LocalRoute? = nil,
                             limit: Int = 80) -> Result {
        var result = Result()
        for wire in wires.prefix(limit) where wire.points.count >= 2 {
            let look = Self.style(wire.kind)
            let points = wire.points
            var heights: [Double] = []
            for point in points {
                guard let h = heightAt(point.x, point.y) else { break }
                heights.append(h)
            }
            guard heights.count == points.count else { result.skipped += 1; continue }
            func unit(_ v: SIMD2<Double>) -> SIMD2<Double> {
                let length = hypot(v.x, v.y)
                return length > 1e-9 ? v / length : SIMD2(1, 0)
            }
            func direction(_ i: Int) -> SIMD2<Double> {
                var d = SIMD2<Double>(0, 0)
                if i > 0 { d += unit(points[i] - points[i - 1]) }
                if i + 1 < points.count { d += unit(points[i + 1] - points[i]) }
                return unit(d)
            }
            let paletteIndex = look.wood ? ObjectPalette.Index.wallWood : ObjectPalette.Index.metal
            let armHeight = look.poleHeight - 0.65
            for i in 0..<points.count {
                if let route, !route.isEmpty,
                   route.distanceToRoute(east: points[i].x, north: points[i].y, limit: poleClearance + 1) < poleClearance { continue }
                let d = direction(i)
                let along = SIMD3<Float>(Float(d.x), 0, Float(-d.y))
                let across = SIMD3<Float>(Float(-d.y), 0, Float(-d.x))
                let base = SIMD3<Float>(Float(points[i].x), Float(heights[i]) - 0.05, Float(-points[i].y))
                result.mesh.addOrientedBox(base: base, right: across, forward: along, halfRight: look.poleHalf, halfForward: look.poleHalf,
                                           height: look.poleHeight + 0.05, paletteIndex: paletteIndex)
                result.mesh.addOrientedBox(base: base + SIMD3(0, armHeight, 0), right: across, forward: along, halfRight: look.armHalf,
                                           halfForward: 0.06, height: 0.12, paletteIndex: paletteIndex)
            }
            var cables: [[SIMD3<Float>]] = []
            for offset in look.offsets {
                // The points of the cable: straight pieces of up to 15 m that sag between the poles.
                var cable: [SIMD3<Float>] = []
                for i in 0..<(points.count - 1) {
                    let a = points[i], b = points[i + 1]
                    let span = hypot(b.x - a.x, b.y - a.y)
                    guard span > 2 else { continue }
                    let da = direction(i), db = direction(i + 1)
                    let na = SIMD2<Double>(-da.y, da.x), nb = SIMD2<Double>(-db.y, db.x)
                    let sag = Float(span * sagShare)
                    let pieces = max(2, Int((span / 15).rounded(.up)))
                    let start = SIMD3<Float>(Float(a.x + na.x * offset), Float(heights[i]) + armHeight, Float(-(a.y + na.y * offset)))
                    let end = SIMD3<Float>(Float(b.x + nb.x * offset), Float(heights[i + 1]) + armHeight, Float(-(b.y + nb.y * offset)))
                    if cable.isEmpty { cable.append(start) }
                    for k in 1...pieces {
                        let t = Float(k) / Float(pieces)
                        var p = start + (end - start) * t
                        p.y -= sag * 4 * t * (1 - t)
                        result.mesh.addBeam(from: cable[cable.count - 1], to: p, width: look.cable, height: look.cable, paletteIndex: ObjectPalette.Index.tyre)
                        cable.append(p)
                    }
                }
                cables.append(cable)
            }
            // Up on the right-hand cable, down on the other one (lifts are drawn from the valley to the mountain).
            if wire.kind == .lift, wire.carrier != .none, let up = cables.first, let down = cables.last,
               let lift = LiftLine(carrier: wire.carrier, up: up, down: down, heightAt: heightAt, avoiding: route) {
                result.lifts.append(lift)
            }
            result.count += 1
        }
        return result
    }
}
