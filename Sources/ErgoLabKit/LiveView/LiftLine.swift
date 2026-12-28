// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The moving part of a cable car or chair lift: cabins or chairs that hang on a closed loop of cable, up on one side, around the wheel at the
/// top, down on the other side and around at the bottom. Where every one of them is follows from the time alone.
public struct LiftLine: Sendable, Equatable {
    public let carrier: LiftCarrier
    /// The closed loop in scene coordinates (the last point is the first one again) and the way from its start to every point, in metres.
    let loop: [SIMD3<Float>]
    let travelled: [Float]
    /// For every piece of the loop: whether a carrier fits there (over a hilltop it would hang in the ground, over the ride's road too low).
    let isFree: [Bool]
    public var length: Float { travelled[travelled.count - 1] }
    /// How many cabins or chairs there are, evenly spread.
    public let count: Int

    public struct Place: Sendable, Equatable {
        /// Where the carrier hangs on the cable.
        public var position: SIMD3<Float>
        /// Its turn about the vertical axis (a carrier of `LiftLine.mesh` looks along -z).
        public var yaw: Float
        public var isFree: Bool
    }

    /// The most carriers on one lift: a longer one has them further apart.
    public static let limit = 60
    /// Usual distance between two carriers on the cable, in metres.
    static func spacing(_ carrier: LiftCarrier) -> Float { carrier == .cabin ? 70 : 28 }
    /// Metres per second.
    static func speed(_ carrier: LiftCarrier) -> Double { carrier == .cabin ? 5 : 2.5 }
    /// How far a carrier hangs below its cable (hanger and body).
    static func hang(_ carrier: LiftCarrier) -> Float { carrier == .cabin ? 3.1 : 2.1 }
    /// Least height of a carrier over the ground and over the ride's road.
    static let groundClearance: Float = 0.5, roadClearance: Float = 4.6

    /// `up` and `down` are the two cables, both from the bottom to the top. `nil` for a line that is too short.
    init?(carrier: LiftCarrier, up: [SIMD3<Float>], down: [SIMD3<Float>], heightAt: (_ east: Double, _ north: Double) -> Double?,
          avoiding route: LocalRoute? = nil) {
        guard carrier != .none, up.count >= 2, down.count >= 2, let bottom = up.first, let top = up.last, let topBack = down.last, let bottomBack = down.first,
              simd_distance(bottom, top) > 40 else { return nil }
        /// A half circle from one cable to the other, on the far side of `inside`.
        func turn(from a: SIMD3<Float>, to b: SIMD3<Float>, inside: SIMD3<Float>) -> [SIMD3<Float>] {
            let middle = (a + b) / 2, half = a - middle
            var out = middle - inside
            out.y = 0
            guard simd_length(out) > 0.01 else { return [] }
            out = simd_normalize(out) * simd_length(half)
            return (1..<6).map { middle + half * cos(Float($0) / 6 * .pi) + out * sin(Float($0) / 6 * .pi) }
        }
        var points = up + turn(from: top, to: topBack, inside: up[up.count - 2]) + down.reversed()
        points += turn(from: bottomBack, to: bottom, inside: down[1]) + [bottom]
        var way: [Float] = [0]
        for (a, b) in zip(points, points.dropFirst()) { way.append(way[way.count - 1] + simd_distance(a, b)) }
        let hang = Self.hang(carrier)
        func fits(_ p: SIMD3<Float>) -> Bool {
            let east = Double(p.x), north = Double(-p.z)
            guard let ground = heightAt(east, north) else { return true }
            let gap = p.y - hang - Float(ground)
            if gap < Self.groundClearance { return false }
            if gap < Self.roadClearance, let route, !route.isEmpty, route.distanceToRoute(east: east, north: north, limit: 8) < 6 { return false }
            return true
        }
        let free = points.map(fits)
        self.carrier = carrier
        loop = points
        travelled = way
        isFree = zip(free, free.dropFirst()).map { $0 && $1 }
        count = min(max(Int(way[way.count - 1] / Self.spacing(carrier)), 2), Self.limit)
    }

    /// Two pieces of the course bring the same lift: these are the same.
    public func isSameLift(as other: LiftLine) -> Bool {
        carrier == other.carrier && simd_distance(loop[0], other.loop[0]) < 5 && abs(length - other.length) < 20
    }

    /// Where a carrier is after some seconds.
    public func place(_ index: Int, at time: Double) -> Place {
        let total = Double(length)
        var along = (time * Self.speed(carrier) + Double(index) * total / Double(count)).truncatingRemainder(dividingBy: total)
        if along < 0 { along += total }
        let target = Float(along)
        var low = 0, high = loop.count - 2
        while low < high {
            let middle = (low + high + 1) / 2
            if travelled[middle] <= target { low = middle } else { high = middle - 1 }
        }
        let a = loop[low], b = loop[low + 1]
        let share = min(max((target - travelled[low]) / max(travelled[low + 1] - travelled[low], 1e-4), 0), 1)
        return Place(position: a + (b - a) * share, yaw: atan2(-(b.x - a.x), -(b.z - a.z)), isFree: isFree[low])
    }

    /// One cabin or chair, hanging below the origin and looking along -z.
    public static func mesh(_ carrier: LiftCarrier) -> MeshData {
        var mesh = MeshData()
        typealias Index = ObjectPalette.Index
        let hang = hang(carrier), right = SIMD3<Float>(1, 0, 0), forward = SIMD3<Float>(0, 0, -1), base = SIMD3<Float>(0, -hang, 0)
        func box(_ up: Float, _ back: Float, _ halfRight: Float, _ halfForward: Float, _ height: Float, _ colour: Int) {
            mesh.addOrientedBox(base: base + SIMD3(0, up, back), right: right, forward: forward, halfRight: halfRight, halfForward: halfForward,
                                height: height, paletteIndex: colour)
        }
        mesh.addBeam(from: .zero, to: SIMD3(0, -(hang - (carrier == .cabin ? 2.2 : 0.4)), 0), width: 0.08, height: 0.08, paletteIndex: Index.metal)
        if carrier == .cabin {
            box(0, 0, 1.1, 1.3, 2.2, Index.postRed)
            box(0.8, 0, 1.12, 1.32, 0.8, Index.window)
            box(2.2, 0, 0.9, 1.1, 0.15, Index.roofGrey)
        } else {
            box(0, 0, 0.8, 0.3, 0.1, Index.postRed)
            box(0.1, 0.28, 0.8, 0.04, 0.6, Index.postRed)
        }
        return mesh
    }
}
