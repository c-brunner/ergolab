// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Trains on the railways of the map. The pieces of track (`OSMRailway`) are joined into long paths; now and then a train of four carriages runs along
/// one of them. It never comes where the ride crosses the track while the rider is near: nobody can stop there.
public enum RailTraffic {
    /// A track that a train can follow (east, north), with a place every few metres.
    public struct Path: Sendable, Equatable {
        public var points: [SIMD2<Double>]
        public var along: [Double]
        /// The height of the rails where it does not follow the ground (bridges and tunnels), and how far they are raised above it elsewhere.
        var level: [Double?], raise: [Double]
        /// Parts inside a hill (m along the path).
        public var tunnels: [ClosedRange<Double>] = []
        /// Where the ride is on the track or nearly so: metres along the path and along the ride.
        public var meets: [SIMD2<Double>] = []
        public var length: Double { along.last ?? 0 }

        /// Metres along the path to the place on it that is nearest to a point, when it is within some metres of it.
        public func nearest(to p: SIMD2<Double>, within limit: Double) -> Double? {
            guard let k = points.indices.min(by: { simd_distance_squared(points[$0], p) < simd_distance_squared(points[$1], p) }), simd_distance(points[k], p) < limit else { return nil }
            return along[k]
        }
    }

    static let spacing = 6.0, shortest = 700.0, railTop = 0.4
    /// Nearer than this to the middle of the ride's way a train would touch the rider (m).
    static let danger = 4.6

    // MARK: Paths

    /// `tunnels`, `bridges`: stretches of the ride inside a hill and on a bridge (`StreetMesh.build` raises the railway bridges over the ride with them).
    public static func paths(railways: [OSMRailway], route: LocalRoute, tunnels: [OSMTunnel] = [], bridges: [OSMBridge] = [], limit: Int = 4,
                             heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Path] {
        var lines: [OSMRailway] = []
        // (Neighbouring pieces of the course bring the same line twice.)
        var known = Set<[Int]>()
        for line in railways where !line.isPlatform && line.points.count >= 2 {
            let a = key(line.points[0]), b = key(line.points[line.points.count - 1]), ends = a.lexicographicallyPrecedes(b) ? a + b : b + a
            if known.insert(ends + [line.points.count]).inserted { lines.append(line) }
        }
        guard !lines.isEmpty, !route.isEmpty else { return [] }
        let rises = StreetMesh.railRises(lines, route: route, tunnels: tunnels, bridges: bridges, heightAt: heightAt)
        return chains(lines).compactMap { chain in path(chain, lines: lines, raises: rises.raises, ramps: rises.ramps, route: route, heightAt: heightAt) }
            .filter { $0.length >= shortest }.sorted { $0.length > $1.length }.prefix(limit).map { $0 }
    }

    private static func key(_ p: SIMD2<Double>) -> [Int] { [Int((p.x * 4).rounded()), Int((p.y * 4).rounded())] }

    /// The lines put together end to end, straight on where there is a choice. `isBack`: the line is followed from its end to its start.
    static func chains(_ lines: [OSMRailway]) -> [[(line: Int, isBack: Bool)]] {
        var ends: [[Int]: [(line: Int, isBack: Bool)]] = [:]
        for (i, line) in lines.enumerated() {
            ends[key(line.points[0]), default: []].append((i, false))
            ends[key(line.points[line.points.count - 1]), default: []].append((i, true))
        }
        func ordered(_ step: (line: Int, isBack: Bool)) -> [SIMD2<Double>] { step.isBack ? lines[step.line].points.reversed() : lines[step.line].points }
        func length(_ line: OSMRailway) -> Double { zip(line.points, line.points.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) } }
        var used = Set<Int>(), chains: [[(line: Int, isBack: Bool)]] = []
        /// What goes on from the end of a step.
        func next(_ step: (line: Int, isBack: Bool)) -> (line: Int, isBack: Bool)? {
            let points = ordered(step), end = points[points.count - 1], ahead = simd_normalize(end - points[points.count - 2])
            return ends[key(end)]?.filter { !used.contains($0.line) }.map { candidate -> (step: (line: Int, isBack: Bool), cosine: Double) in
                let q = ordered(candidate)
                return (candidate, simd_dot(ahead, simd_normalize(q[1] - q[0])))
            }.filter { $0.cosine > 0.85 }.max { $0.cosine < $1.cosine }?.step
        }
        for i in lines.indices.sorted(by: { length(lines[$0]) > length(lines[$1]) }) where !used.contains(i) {
            used.insert(i)
            var forward = [(line: i, isBack: false)], back = [(line: i, isBack: true)]
            while let step = next(forward[forward.count - 1]) { used.insert(step.line); forward.append(step) }
            while let step = next(back[back.count - 1]) { used.insert(step.line); back.append(step) }
            chains.append(back.dropFirst().reversed().map { ($0.line, !$0.isBack) } + forward)
        }
        return chains
    }

    private static func path(_ chain: [(line: Int, isBack: Bool)], lines: [OSMRailway], raises: [Int: Double], ramps: Overpass.Ramps, route: LocalRoute,
                             heightAt: (_ east: Double, _ north: Double) -> Double?) -> Path? {
        var path = Path(points: [], along: [], level: [], raise: [])
        for step in chain {
            let line = lines[step.line]
            let points = StreetMesh.resample(step.isBack ? line.points.reversed() : line.points, spacing: spacing)
            guard points.count >= 2 else { continue }
            var walked = [0.0]
            for (a, b) in zip(points, points.dropFirst()) { walked.append(walked[walked.count - 1] + simd_distance(a, b)) }
            let total = walked[walked.count - 1], from = path.length
            var level = [Double?](repeating: nil, count: points.count), raise = [Double](repeating: 0, count: points.count)
            if line.isBridge && total <= 800 || line.isTunnel {
                // (Without the heights of its ends the track cannot be followed any further: what there is so far counts.)
                guard let a = heightAt(points[0].x, points[0].y), let b = heightAt(points[points.count - 1].x, points[points.count - 1].y) else { break }
                level = walked.map { a + (b - a) * $0 / max(total, 1) + (raises[step.line] ?? 0) }
                if line.isTunnel { path.tunnels.append(from...(from + total)) }
            } else if !ramps.isEmpty {
                raise = ramps.raises(points, on: line.points)
            }
            for k in points.indices where !(k == 0 && !path.points.isEmpty) {
                path.points.append(points[k])
                path.along.append(from + walked[k])
                path.level.append(level[k])
                path.raise.append(raise[k])
                if level[k] == nil, let hit = route.nearest(east: points[k].x, north: points[k].y, limit: danger), hit.distance < danger {
                    path.meets.append(SIMD2(from + walked[k], hit.along))
                }
            }
        }
        return path.points.count >= 2 ? path : nil
    }

    /// The top of the rails at a place along a path (scene coordinates).
    public static func place(_ path: Path, at s: Double, heightAt: (_ east: Double, _ north: Double) -> Double?) -> SIMD3<Float>? {
        guard path.along.count >= 2 else { return nil }
        var low = 0, high = path.along.count - 2
        while low < high {
            let middle = (low + high + 1) / 2
            if path.along[middle] <= s { low = middle } else { high = middle - 1 }
        }
        let t = min(max((s - path.along[low]) / max(path.along[low + 1] - path.along[low], 1e-6), 0), 1)
        /// (The rails are straight between two places, and so is their height.)
        func height(_ i: Int) -> Double? { path.level[i] ?? heightAt(path.points[i].x, path.points[i].y).map { $0 + path.raise[i] } }
        guard let a = height(low), let b = height(low + 1) else { return nil }
        let p = path.points[low] + (path.points[low + 1] - path.points[low]) * t
        return SIMD3(Float(p.x), Float(a + (b - a) * t + railTop), Float(-p.y))
    }

    // MARK: Trains

    public static let carriages = 4
    static let carriageLength = 18.0, gap = 0.7, bogie = 6.4, speed = 24.0
    /// Metres over which a carriage appears and vanishes, and how far away from the rider that has to be.
    static let fading = 110.0, farAway = 1100.0
    /// Where the map knows no more of a track nearer than this to the rider, no train runs on it: it would come out of nothing (m).
    static let hidden = 550.0

    public struct Train: Sendable {
        public var path: Path
        /// Runs from the end of the path to its start.
        public var isBack: Bool
        /// Where its front begins and ends (m in its direction).
        public var from: Double, to: Double
        public var length: Double { Double(carriages) * (carriageLength + gap) }

        public func front(at time: Double) -> Double { from + speed * time }
        public func isGone(at time: Double) -> Bool { front(at: time) - length > to }
        /// Along the path, for metres in the direction of the train.
        func onPath(_ s: Double) -> Double { isBack ? path.length - s : s }

        /// Seconds until the front is at a place of the path, and until the end has passed it (both can be negative).
        public func passes(_ place: Double, at time: Double) -> (front: Double, end: Double) {
            let s = isBack ? path.length - place : place
            return ((s - front(at: time)) / speed, (s + length - front(at: time)) / speed)
        }
    }

    public struct Pose: Sendable {
        public var position: SIMD3<Float>, orientation: simd_quatf
        /// 0 ... 1; 0 also inside a tunnel.
        public var clear: Float
    }

    /// Where carriage `k` is (0 = the first one). The meshes look along -z; the last one is the first one turned round.
    public static func pose(_ train: Train, carriage k: Int, at time: Double, heightAt: (_ east: Double, _ north: Double) -> Double?) -> Pose? {
        let middle = train.front(at: time) - (Double(k) + 0.5) * (carriageLength + gap)
        guard middle > bogie, middle < train.path.length - bogie else { return nil }
        guard let front = place(train.path, at: train.onPath(middle + bogie), heightAt: heightAt), let back = place(train.path, at: train.onPath(middle - bogie), heightAt: heightAt) else { return nil }
        let half = carriageLength / 2, s = train.onPath(middle)
        let isInside = train.path.tunnels.contains { $0.lowerBound < s - half && $0.upperBound > s + half }
        let clear = smoothstep(0, Float(fading), Float(middle - train.from + train.length)) * smoothstep(0, Float(fading), Float(train.to - middle))
        let way = simd_normalize(front - back), yaw = atan2(-way.x, -way.z), pitch = asin(min(max(way.y, -1), 1))
        var turn = simd_quatf(angle: yaw, axis: [0, 1, 0]) * simd_quatf(angle: pitch, axis: [1, 0, 0])
        if k == carriages - 1 { turn = turn * simd_quatf(angle: .pi, axis: [0, 1, 0]) }
        return Pose(position: (front + back) / 2, orientation: turn, clear: isInside ? 0 : clear)
    }

    /// A train on a path, seen from a rider at `distance` of the ride who goes at most one and a half times as fast as `riderSpeed` (m/s). `nil` when the track is
    /// too far away, or when the rider could be on it while the train comes.
    public static func train(on path: Path, isBack: Bool, route: LocalRoute, distance: Double, riderSpeed: Double) -> Train? {
        // The part of the track that is near the next kilometre and a half of the ride.
        var near: [Double] = []
        for ahead in stride(from: 0.0, through: 1500, by: 150) where distance + ahead < route.totalMeters {
            let p = route.point(at: distance + ahead)
            if let k = path.points.indices.min(by: { simd_distance_squared(path.points[$0], p) < simd_distance_squared(path.points[$1], p) }), simd_distance(path.points[k], p) < 300 { near.append(path.along[k]) }
        }
        guard let low = near.min(), let high = near.max() else { return nil }
        let here = route.point(at: distance), length = Double(carriages) * (carriageLength + gap)
        // It comes from as far away as it needs to be, not from the end of the line.
        func isFar(_ s: Double) -> Bool {
            guard let k = path.along.firstIndex(where: { $0 >= s }) else { return true }
            return simd_distance(path.points[k], here) > farAway
        }
        var train = Train(path: path, isBack: isBack, from: length + bogie, to: path.length - bogie)
        let first = isBack ? path.length - high : low, last = isBack ? path.length - low : high
        var s = first
        while s > length + bogie, !isFar(train.onPath(s)) { s -= 50 }
        train.from = max(s, length + bogie)
        s = last
        while s < path.length - bogie, !isFar(train.onPath(s)) { s += 50 }
        train.to = min(s + 400, path.length - bogie)
        guard train.to - train.from > 300 else { return nil }
        // (Both ends are far away or inside a hill.)
        for end in [train.from - length, train.to] {
            let s = train.onPath(end)
            guard !path.tunnels.contains(where: { $0.contains(s) }), let k = path.along.firstIndex(where: { $0 >= s }) else { continue }
            if simd_distance(path.points[k], here) < hidden { return nil }
        }
        let isFree = path.meets.allSatisfy { meet in
            let passing = train.passes(meet.x, at: 0)
            guard passing.end > 0, train.front(at: passing.front) < train.to + length else { return true }
            return meet.y < distance - 25 || meet.y > distance + riderSpeed * 1.5 * (passing.end + 6) + 40
        }
        return isFree ? train : nil
    }

    // MARK: Meshes

    private typealias Index = ObjectPalette.Index
    /// The lamps in front of the first carriage.
    public static let lamps = [SIMD3<Float>(-0.95, 1.07, -9.02), SIMD3<Float>(0.95, 1.07, -9.02)]

    /// A carriage over the rails, looking along -z: the first one has a cab at its front. Green and cream: no colours of a real railway.
    public static func mesh(isFirst: Bool) -> MeshData {
        var mesh = MeshData()
        let half = Float(carriageLength / 2), wide: Float = 1.4, floor: Float = 0.55, belt: Float = 1.45, top: Float = 2.45, roof: Float = 3.1, edge: Float = 3.45
        let nose: Float = isFirst ? 1.5 : 0
        func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ colour: Int) { mesh.addFlatQuad(a, b, c, d, uv: ObjectPalette.uv(colour), awayFrom: SIMD3(0, 1.9, 0)) }
        /// The front end of the body at a height: a cab leans back.
        func end(_ y: Float) -> Float { -half + nose * smoothstep(1.2, 3.4, y) }
        let rows: [(low: Float, high: Float, colour: Int)] = [(floor, belt, Index.shutterGreen), (belt, top, Index.windowLit), (top, roof, Index.trimLight)]
        for x in [-wide, wide] {
            for row in rows { quad(SIMD3(x, row.low, end(row.low)), SIMD3(x, row.high, end(row.high)), SIMD3(x, row.high, half), SIMD3(x, row.low, half), row.colour) }
            quad(SIMD3(x, roof, end(roof)), SIMD3(x * 0.62, edge, end(edge)), SIMD3(x * 0.62, edge, half), SIMD3(x, roof, half), Index.metal)
            // Pillars between the windows, two doors.
            let out = x * 1.006
            for k in 0..<7 {
                let z = -half + 3.4 + Float(k) * 2.1
                quad(SIMD3(out, belt, z - 0.16), SIMD3(out, belt, z + 0.16), SIMD3(out, top, z + 0.16), SIMD3(out, top, z - 0.16), Index.trimLight)
            }
            for z in [-half + 5.5, half - 4] {
                let far = x * 1.012
                quad(SIMD3(far, floor, z - 0.65), SIMD3(far, floor, z + 0.65), SIMD3(far, top + 0.1, z + 0.65), SIMD3(far, top + 0.1, z - 0.65), Index.flowerYellow)
                quad(SIMD3(far * 1.004, belt, z - 0.5), SIMD3(far * 1.004, belt, z + 0.5), SIMD3(far * 1.004, top, z + 0.5), SIMD3(far * 1.004, top, z - 0.5), Index.windowLit)
            }
        }
        quad(SIMD3(-wide * 0.62, edge, end(edge)), SIMD3(wide * 0.62, edge, end(edge)), SIMD3(wide * 0.62, edge, half), SIMD3(-wide * 0.62, edge, half), Index.metal)
        // Both ends.
        for row in rows {
            quad(SIMD3(-wide, row.low, end(row.low)), SIMD3(wide, row.low, end(row.low)), SIMD3(wide, row.high, end(row.high)), SIMD3(-wide, row.high, end(row.high)), isFirst || row.colour != Index.windowLit ? row.colour : Index.trimLight)
            quad(SIMD3(-wide, row.low, half), SIMD3(wide, row.low, half), SIMD3(wide, row.high, half), SIMD3(-wide, row.high, half), row.colour == Index.windowLit ? Index.trimLight : row.colour)
        }
        for z in [end(roof), half] { quad(SIMD3(-wide, roof, z), SIMD3(wide, roof, z), SIMD3(wide * 0.62, edge, z), SIMD3(-wide * 0.62, edge, z), Index.metal) }
        if isFirst {
            for x: Float in [-0.95, 0.95] {
                let z = end(1.05) - 0.03
                quad(SIMD3(x - 0.16, 0.95, z), SIMD3(x + 0.16, 0.95, z), SIMD3(x + 0.16, 1.2, z), SIMD3(x - 0.16, 1.2, z), Index.lampGlass)
            }
        }
        // Under the floor: two bogies and what hangs between them.
        let right = SIMD3<Float>(1, 0, 0), forward = SIMD3<Float>(0, 0, -1)
        for z in [-Float(bogie), Float(bogie)] { mesh.addOrientedBox(base: SIMD3(0, 0.02, z), right: right, forward: forward, halfRight: 1.05, halfForward: 1.5, height: 0.6, paletteIndex: Index.tyre) }
        mesh.addOrientedBox(base: SIMD3(0, 0.22, 0), right: right, forward: forward, halfRight: 1.2, halfForward: 3.6, height: 0.4, paletteIndex: Index.post)
        return mesh
    }
}

/// The barriers and the red lights of a level crossing (`LevelCrossingMesh`), which follow the trains.
public enum CrossingGate {
    /// Seconds before the train at which the lights begin and the arms go down, how long an arm takes, and seconds after the train until they open.
    static let lights = 24.0, arms = 19.0, moving = 6.0, after = 2.5

    public struct State: Sendable, Equatable {
        /// 0 = open (upright), 1 = closed.
        public var closed: Float
        public var isBlinking: Bool
        public static let open = State(closed: 0, isBlinking: false)
    }

    /// From the seconds until the front of a train is there and until its end has passed.
    public static func state(front: Double, end: Double) -> State {
        guard front < lights, end > -(after + moving) else { return .open }
        let down = smoothstep(Float(arms), Float(arms - moving), Float(front)), up = smoothstep(Float(-after - moving), Float(-after), Float(end))
        return State(closed: min(down, up), isBlinking: end > -after - moving * 0.5)
    }

    /// One arm: the foot of its post, and the direction it points in across the road when it is closed.
    public struct Arm: Sendable, Equatable {
        public var foot: SIMD3<Float>, across: SIMD3<Float>, length: Float
    }
    static let pivot: Float = 0.95

    /// Two half barriers, each across the lane that leads towards the rails.
    public static func arms(_ crossing: LevelCrossingMesh.Crossing, route: LocalRoute, roadWidth: Double, heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Arm] {
        let t = route.tangent(at: crossing.along), sine = max(abs(t.x * crossing.direction.y - t.y * crossing.direction.x), 0.35), before = 3.4 / sine + (roadWidth / 2) * (1 - sine * sine).squareRoot() / sine
        return [1.0, -1.0].compactMap { way in
            let s = crossing.along - way * before, d = route.tangent(at: s) * way, right = SIMD2(d.y, -d.x), p = route.point(at: s) + right * (roadWidth / 2 + 0.7)
            guard s > 0, s < route.totalMeters, let h = heightAt(p.x, p.y) else { return nil }
            return Arm(foot: SIMD3(Float(p.x), Float(h) - 0.05, Float(-p.y)), across: SIMD3(Float(-right.x), 0, Float(right.y)), length: Float(roadWidth / 2 + 0.5))
        }
    }

    private typealias Index = ObjectPalette.Index
    /// The post, standing at the origin.
    public static func postMesh() -> MeshData {
        var mesh = MeshData()
        mesh.addOrientedBox(base: .zero, right: SIMD3(1, 0, 0), forward: SIMD3(0, 0, -1), halfRight: 0.16, halfForward: 0.16, height: pivot + 0.18, paletteIndex: Index.metal)
        return mesh
    }
    /// The arm along +x from its pivot, red and white, with a weight behind it.
    public static func armMesh(length: Float) -> MeshData {
        var mesh = MeshData()
        let parts = max(Int((length / 0.6).rounded()), 2), step = length / Float(parts)
        for k in 0..<parts { mesh.addBeam(from: SIMD3(Float(k) * step, 0, -0.22), to: SIMD3(Float(k + 1) * step, 0, -0.22), width: 0.05, height: 0.11, paletteIndex: k % 2 == 0 ? Index.postRed : Index.postWhite) }
        mesh.addBeam(from: SIMD3(-0.75, 0, -0.22), to: SIMD3(0, 0, -0.22), width: 0.07, height: 0.12, paletteIndex: Index.metal)
        mesh.addBeam(from: SIMD3(-0.8, -0.05, -0.22), to: SIMD3(-0.5, -0.05, -0.22), width: 0.16, height: 0.3, paletteIndex: Index.post)
        return mesh
    }
    public static func pivotPlace(_ arm: Arm) -> SIMD3<Float> { arm.foot + SIMD3(0, pivot, 0) }
    public static func turn(_ arm: Arm, closed: Float) -> simd_quatf {
        simd_quatf(angle: atan2(-arm.across.z, arm.across.x), axis: [0, 1, 0]) * simd_quatf(angle: (1 - closed) * 1.45, axis: [0, 0, 1])
    }

    /// The two red lights of each crossbuck by turns, seen from the rider: which of the two is on.
    public static func light(time: Double) -> Int { Int((time * 1.6).rounded(.down)) & 1 }
}
