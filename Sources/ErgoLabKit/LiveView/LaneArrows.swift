// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Where the lanes of a road lead, from the `turn:lanes` tags of the map, in one direction of travel.
public struct OSMTurnLanes: Sendable, Equatable {
    public struct Moves: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let left = Moves(rawValue: 1), slightLeft = Moves(rawValue: 2), through = Moves(rawValue: 4), slightRight = Moves(rawValue: 8), right = Moves(rawValue: 16)

        /// "through;right": arrows this lane has. Merging lanes, turning round and `none` have none here.
        static func read(_ text: Substring) -> Moves {
            text.split(separator: ";").reduce(into: []) { moves, word in
                switch word.trimmingCharacters(in: .whitespaces) {
                case "left", "sharp_left": moves.insert(.left)
                case "slight_left": moves.insert(.slightLeft)
                case "through": moves.insert(.through)
                case "slight_right": moves.insert(.slightRight)
                case "right", "sharp_right": moves.insert(.right)
                default: break
                }
            }
        }
    }

    /// The way in the direction the lanes are driven in, and the lanes from left to right.
    public var points: [SIMD2<Double>]
    public var lanes: [Moves]
    public init(points: [SIMD2<Double>], lanes: [Moves]) {
        self.points = points
        self.lanes = lanes
    }

    /// The lanes of a way, for each direction that has arrows. `turn:lanes` alone counts on one-way streets only (on others it does not say for whom).
    public static func make(tags: [String: String], points: [SIMD2<Double>]) -> [OSMTurnLanes] {
        guard points.count >= 2 else { return [] }
        func lanes(_ value: String?) -> [Moves]? {
            guard let value else { return nil }
            let read = value.split(separator: "|", omittingEmptySubsequences: false).map { Moves.read($0) }
            return read.contains { !$0.isEmpty } ? read : nil
        }
        let oneWay = tags["oneway"] == "yes" || tags["junction"] == "roundabout"
        var result: [OSMTurnLanes] = []
        if let ahead = lanes(tags["turn:lanes:forward"] ?? (oneWay ? tags["turn:lanes"] : nil)) { result.append(OSMTurnLanes(points: points, lanes: ahead)) }
        if let back = lanes(tags["turn:lanes:backward"]) { result.append(OSMTurnLanes(points: points.reversed(), lanes: back)) }
        return result
    }
}

/// White arrows on the ride's lane before junctions. The live view draws one lane in each direction, so of the mapped lanes the one is shown that the
/// ride uses: the arrow says where the lane leads that one has to be in for this course.
public enum LaneArrows {
    public struct Arrow: Sendable, Equatable {
        /// Metres along the route of the foot of the arrow.
        public var along: Double
        public var moves: OSMTurnLanes.Moves
    }

    public static let length = 4.6
    /// Metres from the head of the last arrow to the end of the way, and between two arrows.
    static let beforeEnd = 8.0, spacing = 32.0
    static let lift: Float = 0.05

    /// The arrows of the ways that the route follows in their direction.
    public static func arrows(_ ways: [OSMTurnLanes], route: LocalRoute) -> [Arrow] {
        var found: [Arrow] = []
        for way in ways {
            guard let first = way.points.first, let last = way.points.last,
                  let end = route.nearest(east: last.x, north: last.y, limit: 10), let start = route.nearest(east: first.x, north: first.y, limit: 10) else { continue }
            // The route runs along it, not across or against it (and not the other pass of a loop).
            let run = zip(way.points, way.points.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
            guard end.along > start.along, abs(end.along - start.along - run) < max(run * 0.25, 10) else { continue }
            guard let moves = lane(way.lanes, turn: turn(route, at: end.along)), !moves.isEmpty else { continue }
            var foot = end.along - beforeEnd - length
            for _ in 0..<2 where foot >= start.along {
                found.append(Arrow(along: foot, moves: moves))
                foot -= spacing
            }
        }
        var result: [Arrow] = []
        // From the junction backwards, so that the arrow next to it wins.
        for arrow in found.sorted(by: { $0.along > $1.along }) where !result.contains(where: { $0.along - arrow.along < spacing * 0.6 }) { result.append(arrow) }
        return result.reversed()
    }

    /// How the route goes on at the end of a way: the change of direction in radians, positive to the right.
    static func turn(_ route: LocalRoute, at along: Double) -> Double {
        let before = route.tangent(at: max(along - 12, 0)), after = route.tangent(at: min(along + 18, route.totalMeters))
        return atan2(before.y * after.x - before.x * after.y, simd_dot(before, after))
    }

    /// The lane for a turn: the rightmost one that leads there. `nil`: the map has none.
    static func lane(_ lanes: [OSMTurnLanes.Moves], turn: Double) -> OSMTurnLanes.Moves? {
        let wanted: [OSMTurnLanes.Moves]
        switch turn {
        case ..<(-0.8): wanted = [.left, .slightLeft]
        case ..<(-0.35): wanted = [.slightLeft, .left, .through]
        case 0.8...: wanted = [.right, .slightRight]
        case 0.35...: wanted = [.slightRight, .right, .through]
        default: wanted = [.through]
        }
        for move in wanted { if let lane = lanes.last(where: { $0.contains(move) }) { return lane } }
        return nil
    }

    /// The triangles of an arrow in metres: x to the right of the middle of the lane, y along the road from the foot of the arrow.
    static func shape(_ moves: OSMTurnLanes.Moves) -> [[SIMD2<Double>]] {
        var triangles: [[SIMD2<Double>]] = []
        /// A bar with a head at its end.
        func arrow(from a: SIMD2<Double>, to b: SIMD2<Double>, width: Double, head: Double, headLength: Double) {
            let d = simd_normalize(b - a), side = SIMD2(d.y, -d.x), neck = b - d * headLength
            // (In pieces of at most 1.6 m, so that it can follow the road.)
            let parts = max(Int((simd_distance(a, neck) / 1.6).rounded(.up)), 1)
            for i in 0..<parts {
                let p = a + (neck - a) * (Double(i) / Double(parts)), q = a + (neck - a) * (Double(i + 1) / Double(parts)), w = side * (width / 2)
                triangles += [[p - w, p + w, q + w], [p - w, q + w, q - w]]
            }
            triangles.append([neck - side * head, neck + side * head, b])
        }
        func stem(to y: Double) {
            let parts = max(Int((y / 1.6).rounded(.up)), 1), w = SIMD2(0.09, 0)
            for i in 0..<parts {
                let p = SIMD2(0, y * Double(i) / Double(parts)), q = SIMD2(0, y * Double(i + 1) / Double(parts))
                triangles += [[p - w, p + w, q + w], [p - w, q + w, q - w]]
            }
        }
        let ahead = moves.contains(.through)
        // Beside an arrow straight on the branch leaves lower.
        let knee = ahead ? 1.5 : 2.6
        if ahead { arrow(from: .zero, to: SIMD2(0, length), width: 0.18, head: 0.36, headLength: 1.5) } else { stem(to: knee + 0.1) }
        for (move, side, reach) in [(OSMTurnLanes.Moves.left, -1.0, SIMD2(1.05, 0.35)), (.slightLeft, -1, SIMD2(0.85, 1.35)), (.right, 1, SIMD2(1.05, 0.35)), (.slightRight, 1, SIMD2(0.85, 1.35))]
        where moves.contains(move) {
            let from = SIMD2(0, knee)
            arrow(from: from, to: from + SIMD2(reach.x * side, reach.y), width: 0.22, head: 0.42, headLength: 0.6)
        }
        return triangles
    }

    /// Adds an arrow; `place` gives the point of the road's surface at a distance along the route and metres to the right of its middle.
    static func add(_ arrow: Arrow, laneMiddle: Double, into mesh: inout MeshData, place: (_ along: Double, _ right: Double) -> SIMD3<Float>?) {
        let uv = ObjectPalette.uv(ObjectPalette.Index.postWhite), up = SIMD3<Float>(0, lift, 0)
        for triangle in shape(arrow.moves) {
            let p = triangle.compactMap { place(arrow.along + $0.y, laneMiddle + $0.x) }
            guard p.count == 3 else { continue }
            mesh.addFlatTriangle(p[0] + up, p[1] + up, p[2] + up, uv: uv, awayFrom: (p[0] + p[1] + p[2]) / 3 - SIMD3(0, 1, 0))
        }
    }
}

/// A traffic light of the map beside the route. Nobody can stop an indoor bike at a red light, so it turns green in time: red from far away, red and yellow
/// as a warning, then green for the rider.
public struct TrafficLight: Sendable, Equatable {
    public enum Phase: Sendable { case red, redYellow, green }
    /// Which of the three lamps, from the top.
    public enum Lamp: Int, CaseIterable, Sendable { case red, yellow, green }

    public var base: SIMD3<Float>
    /// Unit direction (x, z) its face looks in.
    public var facing: SIMD2<Float>
    /// Metres along the route of the first light of its junction: they all change together.
    public var along: Double

    static let headBottom: Float = 2.5
    static let greenFrom = 55.0, yellowFrom = 75.0

    public func phase(rider distance: Double) -> Phase {
        let left = along - distance
        return left > Self.yellowFrom ? .red : (left > Self.greenFrom ? .redYellow : .green)
    }

    public static func shines(_ lamp: Lamp, in phase: Phase) -> Bool {
        switch lamp {
        case .red: return phase != .green
        case .yellow: return phase == .redYellow
        case .green: return phase == .green
        }
    }

    /// The middle of a lamp in front of the head.
    public func place(_ lamp: Lamp) -> SIMD3<Float> {
        base + SIMD3(facing.x, 0, facing.y) * 0.145 + SIMD3(0, Self.headBottom + 0.17 + Float(2 - lamp.rawValue) * 0.28, 0)
    }

    /// Lights less than 60 m apart along the route belong to one junction and get the distance of its first.
    static func together(_ lights: [TrafficLight]) -> [TrafficLight] {
        var result: [TrafficLight] = [], previous = -Double.infinity, first = 0.0
        for var light in lights.sorted(by: { $0.along < $1.along }) {
            if light.along - previous >= 60 { first = light.along }
            previous = light.along
            light.along = first
            result.append(light)
        }
        return result
    }
}
