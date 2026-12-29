// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Rivers, streams and canals as ribbons on the ground, and what happens where they meet the ride: under a road or a track the water runs through a
/// pipe with a stone mouth on both sides; over a narrow natural path it runs openly (a ford with stepping stones beside the line of the ride). Stretches
/// that the map says run in a pipe are not drawn, they only get their mouths.
public enum StreamMesh {
    /// What the ride's way is like, for the crossings.
    public struct Crossings: Sendable {
        var route: LocalRoute
        var surfaces: RouteSurfaces
        /// Bridges and tunnels of the ride: the water runs on below or above them.
        var levels: RoadLevels
        public init(route: LocalRoute, surfaces: RouteSurfaces, levels: RoadLevels) {
            self.route = route
            self.surfaces = surfaces
            self.levels = levels
        }
    }

    /// A path up to this width (m) on natural ground is waded.
    static let widestFord = 2.0
    /// Metres beside the ribbon of the way at which the water ends.
    static let margin = 0.5
    /// Mouths further away from the ride are not drawn.
    static let mouthReach = 200.0
    static let step = 8.0, fineStep = 0.5
    /// From this slope on (m per m) the water falls and is white; it also lies higher there, because the rock beside it is rough.
    static let falls = 0.5
    /// From this slope on it is lighter.
    static let rapids = 0.28

    public static func isFord(_ surface: RoadSurface, width: Double) -> Bool { surface.isNatural && surface != .gravelPath && width <= widestFord }

    private enum State { case open, ford, underWay, beside, house, outside, unknown }
    private struct Sample {
        var p: SIMD2<Double>
        var height = 0.0
        var state = State.open
        /// A corner of the mapped line.
        var isCorner = false
        var along = 0.0
    }
    private struct Key: Hashable {
        var x: Int, y: Int
        init(_ p: SIMD2<Double>) { x = Int((p.x * 10).rounded()); y = Int((p.y * 10).rounded()) }
    }

    static func add(_ waterways: [OSMWaterway], clip: (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double)?, crossings: Crossings?,
                    lift: Double, houses: (OSMWaterway) -> [[SIMD2<Double>]], heightAt: (_ east: Double, _ north: Double) -> Double?,
                    into result: inout WaterMesh.Result) {
        var pipeEnds: Set<Key> = []
        for way in waterways where way.isCovered { for end in [way.points.first, way.points.last] { if let end { pipeEnds.insert(Key(end)) } } }
        for way in waterways where !way.isCovered && way.points.count >= 2 {
            var samples = Self.samples(way, houses: houses(way), clip: clip, crossings: crossings, heightAt: heightAt)
            if samples.contains(where: { $0.state == .unknown }) { result.skipped += 1 }
            Self.dropBesideRuns(&samples)
            var i = 0
            while i < samples.count {
                guard samples[i].state == .open || samples[i].state == .ford else { i += 1; continue }
                var j = i
                while j + 1 < samples.count, samples[j + 1].state == .open || samples[j + 1].state == .ford { j += 1 }
                defer { i = j + 1 }
                guard j > i else { continue }
                let run = Self.simplified(Array(samples[i...j]))
                Self.addRibbon(run, width: way.width, lift: lift, heightAt: heightAt, into: &result.streams)
                guard let crossings else { continue }
                Self.addFords(samples[i...j], width: way.width, crossings: crossings, heightAt: heightAt, into: &result)
                // The mouths of the pipes at both ends of the open water.
                let startsAtPipe = i == 0 ? pipeEnds.contains(Key(samples[0].p)) : samples[i - 1].state == .underWay
                let endsAtPipe = j == samples.count - 1 ? pipeEnds.contains(Key(samples[j].p)) : samples[j + 1].state == .underWay
                if startsAtPipe { Self.addMouth(at: run[0], towards: run[1].p, width: way.width, crossings: crossings, into: &result.objects) }
                if endsAtPipe { Self.addMouth(at: run[run.count - 1], towards: run[run.count - 2].p, width: way.width, crossings: crossings, into: &result.objects) }
            }
        }
    }

    /// Points along the line, close together where the ride is near, with what the water does there.
    private static func samples(_ way: OSMWaterway, houses: [[SIMD2<Double>]], clip: (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double)?,
                                crossings: Crossings?, heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Sample] {
        var samples: [Sample] = []
        func add(_ p: SIMD2<Double>, direction: SIMD2<Double>, isCorner: Bool, nearRide: Bool) {
            var sample = Sample(p: p, isCorner: isCorner)
            defer { samples.append(sample) }
            if let clip, p.x < clip.minEast || p.x > clip.maxEast || p.y < clip.minNorth || p.y > clip.maxNorth { sample.state = .outside; return }
            guard let height = heightAt(p.x, p.y) else { sample.state = .unknown; return }
            sample.height = height
            if houses.contains(where: { PolygonTriangulator.contains($0, p) }) { sample.state = .house; return }
            guard nearRide, let crossings, let near = crossings.route.nearest(east: p.x, north: p.y) else { return }
            let width = crossings.surfaces.width(at: near.along)
            guard near.distance < width / 2 + margin + way.width / 2 * abs(simd_dot(crossings.route.tangent(at: near.along), direction)),
                  crossings.levels.resolve(at: near.along, ground: height).mode == .ground else { return }
            sample.along = near.along
            if abs(simd_dot(crossings.route.tangent(at: near.along), direction)) > 0.85 {
                sample.state = .beside
            } else {
                sample.state = isFord(crossings.surfaces.surface(at: near.along), width: width) ? .ford : .underWay
            }
        }
        var last = SIMD2<Double>(1, 0)
        for i in 0..<(way.points.count - 1) {
            let a = way.points[i], d = way.points[i + 1] - a, length = simd_length(d)
            guard length > 0.05 else { continue }
            last = d / length
            let coarse = max(1, Int((length / (houses.isEmpty ? step : 4)).rounded(.up)))
            for c in 0..<coarse {
                let from = Double(c) / Double(coarse), to = Double(c + 1) / Double(coarse), middle = a + d * ((from + to) / 2)
                let isNear = crossings.map { $0.route.distanceToRoute(east: middle.x, north: middle.y) < 16 } ?? false
                let fine = isNear ? max(1, Int((length / Double(coarse) / fineStep).rounded(.up))) : 1
                for f in 0..<fine {
                    add(a + d * (from + (to - from) * Double(f) / Double(fine)), direction: last, isCorner: c == 0 && f == 0, nearRide: isNear)
                }
            }
        }
        if let end = way.points.last { add(end, direction: last, isCorner: true, nearRide: true) }
        return samples
    }

    /// A line that runs along the ride and touches it (the map is a few metres off) is left out there, without mouths; where it only bends while it
    /// crosses, the crossing counts.
    private static func dropBesideRuns(_ samples: inout [Sample]) {
        var i = 0
        while i < samples.count {
            guard [.beside, .ford, .underWay].contains(samples[i].state) else { i += 1; continue }
            var j = i
            while j + 1 < samples.count, [.beside, .ford, .underWay].contains(samples[j + 1].state) { j += 1 }
            let crossing = samples[i...j].map(\.state).filter { $0 != .beside }
            let state: State = crossing.count * 2 > j - i + 1 ? (crossing.contains(.underWay) ? .underWay : .ford) : .beside
            for k in i...j { samples[k].state = state }
            i = j + 1
        }
    }

    /// Without the points that lie on a straight line between their neighbours (in height within 4 cm).
    private static func simplified(_ run: [Sample]) -> [Sample] {
        guard run.count > 2 else { return run }
        var kept = [run[0]], first = 0
        for i in 1..<(run.count - 1) {
            let a = run[first], b = run[i + 1], span = max(simd_distance(a.p, b.p), 1e-6)
            let isStraight = !run[i].isCorner && run[(first + 1)...i].allSatisfy {
                abs($0.height - (a.height + (b.height - a.height) * simd_distance(a.p, $0.p) / span)) < 0.04
            }
            if !isStraight { kept.append(run[i]); first = i }
        }
        return kept + [run[run.count - 1]]
    }

    private static func scene(_ p: SIMD2<Double>, _ height: Double) -> SIMD3<Float> { SIMD3(Float(p.x), Float(height), Float(-p.y)) }

    private static func addRibbon(_ run: [Sample], width: Double, lift: Double, heightAt: (_ east: Double, _ north: Double) -> Double?, into mesh: inout MeshData) {
        /// The slope of the piece that starts at a point.
        func slope(_ i: Int) -> Double {
            guard i >= 0, i + 1 < run.count else { return 0 }
            return abs(run[i + 1].height - run[i].height) / max(simd_distance(run[i].p, run[i + 1].p), 0.1)
        }
        var edges: [(left: SIMD3<Float>, right: SIMD3<Float>)] = []
        for i in run.indices {
            let before = i > 0 ? simd_normalize(run[i].p - run[i - 1].p) : simd_normalize(run[1].p - run[0].p)
            let after = i + 1 < run.count ? simd_normalize(run[i + 1].p - run[i].p) : before
            let sum = before + after, direction = simd_length(sum) > 0.1 ? simd_normalize(sum) : after
            // The sides of the two pieces meet in one point (not further out than in a right angle).
            let half = width / 2 / max(simd_dot(direction, after), 0.7)
            let side = SIMD2(-direction.y, direction.x) * half
            // A stream lies in the slope that it crosses, a river is level.
            let steep = max(slope(i - 1), slope(i)), lift = steep > falls ? lift + 0.6 * min(steep, 2) : lift
            func corner(_ p: SIMD2<Double>) -> SIMD3<Float> {
                scene(p, (width <= 3 ? heightAt(p.x, p.y) ?? run[i].height : run[i].height) + lift)
            }
            edges.append((corner(run[i].p + side), corner(run[i].p - side)))
        }
        // (The map draws waterways in the direction of the flow.)
        var along = 0.0
        for i in 0..<(edges.count - 1) {
            let a = edges[i], b = edges[i + 1]
            let look: StreamLook = slope(i) > falls ? .falls : (slope(i) > rapids ? .rapid : (width > 3 ? .river : .calm))
            let next = along + Double(simd_distance(scene(run[i].p, run[i].height), scene(run[i + 1].p, run[i + 1].height))) * StreamTexture.perMetre(look)
            let left = StreamTexture.u(look, across: 0), right = StreamTexture.u(look, across: 1), v0 = Float(along), v1 = Float(next)
            mesh.addTexturedQuad(a.left, a.right, b.right, b.left, uvA: SIMD2(left, v0), uvB: SIMD2(right, v0), uvC: SIMD2(right, v1), uvD: SIMD2(left, v1),
                                 awayFrom: (a.left + b.right) / 2 - SIMD3<Float>(0, 5, 0))
            along = next
        }
    }

    /// The dark mouth of a pipe in a low wall across the end of the open water.
    private static func addMouth(at end: Sample, towards open: SIMD2<Double>, width: Double, crossings: Crossings, into mesh: inout MeshData) {
        guard crossings.route.distanceToRoute(east: end.p.x, north: end.p.y, limit: mouthReach) < mouthReach else { return }
        let d = simd_normalize(open - end.p), forward = SIMD3<Float>(Float(d.x), 0, Float(-d.y)), right = SIMD3<Float>(-forward.z, 0, forward.x)
        // Lower beside a path, which itself lies hardly above the ground.
        let near = crossings.route.nearest(east: end.p.x, north: end.p.y, limit: 12)
        let top: Float = near.map { crossings.surfaces.isPath(at: $0.along) } ?? false ? 0.5 : 0.75
        let half = Float(min(width, 4)) / 2, ground = scene(end.p, end.height), deep: Float = 0.8
        typealias Index = ObjectPalette.Index
        mesh.addOrientedBox(base: ground - SIMD3(0, deep, 0), right: right, forward: forward, halfRight: half + 0.45, halfForward: 0.16, height: deep + top,
                            paletteIndex: Index.wallStone)
        mesh.addOrientedBox(base: ground + SIMD3(0, top, 0), right: right, forward: forward, halfRight: half + 0.55, halfForward: 0.22, height: 0.09,
                            paletteIndex: Index.plinth)
        mesh.addOrientedBox(base: ground, right: right, forward: forward, halfRight: half * 0.62, halfForward: 0.175, height: top - 0.1, paletteIndex: Index.tyre)
    }

    /// The stretches of the ride that go through open water, and stepping stones on both sides of its line.
    private static func addFords(_ samples: ArraySlice<Sample>, width: Double, crossings: Crossings, heightAt: (_ east: Double, _ north: Double) -> Double?,
                                 into result: inout WaterMesh.Result) {
        var i = samples.startIndex
        while i < samples.endIndex {
            guard samples[i].state == .ford else { i += 1; continue }
            var j = i
            while j + 1 < samples.endIndex, samples[j + 1].state == .ford { j += 1 }
            defer { i = j + 1 }
            let along = samples[i...j].map(\.along).sorted()
            let middle = along[along.count / 2], from = max(middle - width / 2 - 0.2, 0), to = min(middle + width / 2 + 0.2, crossings.route.totalMeters)
            guard to > from else { continue }
            result.fords.append(from...to)
            var random = DeterministicRandom(seed: DeterministicRandom.seed(Int(middle * 10), 53, 7))
            var at = from + 0.2, side = 1.0
            while at < to {
                let p = crossings.route.point(at: at), t = crossings.route.tangent(at: at)
                let place = p + SIMD2(t.y, -t.x) * side * random.range(0.42, 0.6), size = Float(random.range(0.17, 0.24))
                if let ground = heightAt(place.x, place.y) {
                    result.objects.addRock(center: scene(place, ground + 0.13), scale: SIMD3(size, 0.13, size * 1.1), seed: random.next(),
                                           paletteA: ObjectPalette.Index.rock, paletteB: ObjectPalette.Index.rockDark)
                }
                at += random.range(0.4, 0.55)
                side = -side
            }
        }
    }
}
