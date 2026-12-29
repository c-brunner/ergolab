// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Bridges that cross over the ride. The elevation data knows neither the cutting of a road under a railway nor the dam of the tracks: both ends of
/// the bridge and the road under it are about as high, and the deck lay across the road at the height of the handlebar. Such a deck is raised until the
/// ride fits under it (or, where the ride is in a tunnel, onto its roof), and the tracks and streets that lead to it climb up on ramps.
struct Overpass {
    /// Clear height over the road in the open, and what a tunnel needs (its clear height and roof).
    static let headroom = 4.6
    static let tunnelHeadroom = Double(TunnelMesh.clearHeight + TunnelMesh.thickness)
    /// A smaller gap than this is left as it is.
    static let smallest = 0.3

    /// How many metres a deck has to be raised (0 for one that does not cross the ride or is high enough); `nil` when terrain heights are missing.
    /// `tunnels`, `bridges`: the stretches of the route in a tunnel and on a bridge of its own.
    static func raise(of points: [SIMD2<Double>], lift: Double, route: LocalRoute?, tunnels: [ClosedRange<Double>], bridges: [ClosedRange<Double>],
                      heightAt: (Double, Double) -> Double?) -> Double? {
        guard let route, let first = points.first, let last = points.last else { return 0 }
        let samples = StreetMesh.resample(points, spacing: 2)
        var walked = [0.0]
        for i in samples.indices.dropFirst() { walked.append(walked[i - 1] + simd_distance(samples[i - 1], samples[i])) }
        guard let total = walked.last, total > 0 else { return 0 }
        var extra = 0.0
        for (i, p) in samples.enumerated() {
            guard let near = route.nearest(east: p.x, north: p.y, limit: 4), near.distance < 4 else { continue }
            if bridges.contains(where: { $0.contains(near.along) }) { continue }
            guard let from = heightAt(first.x, first.y), let to = heightAt(last.x, last.y) else { return nil }
            let place = route.point(at: near.along)
            guard var road = heightAt(place.x, place.y) else { return nil }
            var room = headroom
            if let tunnel = tunnels.first(where: { $0.contains(near.along) }) {
                let a = route.point(at: tunnel.lowerBound), b = route.point(at: tunnel.upperBound)
                guard let start = heightAt(a.x, a.y), let end = heightAt(b.x, b.y) else { return nil }
                let share = (near.along - tunnel.lowerBound) / max(tunnel.upperBound - tunnel.lowerBound, 1)
                road = TunnelMesh.level(share: share, startGround: start, endGround: end, ground: road)
                room = tunnelHeadroom
            }
            let deck = from + (to - from) * walked[i] / total + lift
            // (Far below the road: then it is the ride that crosses over the bridge.)
            if deck < road - 3 { continue }
            extra = max(extra, road + Double(SceneryChunk.roadLift) + room + 0.05 + Double(BridgeMesh.slab) - deck)
        }
        return extra > smallest ? extra : 0
    }

    /// The ways that lead to raised bridges, and how far they are raised with them.
    struct Ramps {
        private struct Key: Hashable { var x: Int, y: Int }
        private static func key(_ p: SIMD2<Double>) -> Key { Key(x: Int((p.x * 50).rounded()), y: Int((p.y * 50).rounded())) }

        private struct Climb { var extra: Double; var length: Double; var distances: [Key: Double] }
        private var climbs: [Climb] = []
        var isEmpty: Bool { climbs.isEmpty }

        init() {}

        /// `length`: metres of way in which the full height is reached.
        init(ways: [[SIMD2<Double>]], bridges: [(points: [SIMD2<Double>], extra: Double)], length: Double, route: LocalRoute?) {
            let raised = bridges.filter { $0.extra > 0 }
            guard !raised.isEmpty else { return }
            var next: [Key: [(key: Key, metres: Double)]] = [:], places: [Key: SIMD2<Double>] = [:]
            for way in ways {
                for (a, b) in zip(way, way.dropFirst()) {
                    let ka = Self.key(a), kb = Self.key(b), metres = simd_distance(a, b)
                    next[ka, default: []].append((kb, metres))
                    next[kb, default: []].append((ka, metres))
                    places[ka] = a
                    places[kb] = b
                }
            }
            for bridge in raised {
                var distances: [Key: Double] = [:], open: [Key: Double] = [:], reach = length
                for end in [bridge.points.first, bridge.points.last].compactMap({ $0 }) { open[Self.key(end)] = 0 }
                while let nearest = open.min(by: { $0.value < $1.value }) {
                    open[nearest.key] = nil
                    distances[nearest.key] = nearest.value
                    // A way that comes down to the ride's road has to be on the ground there.
                    if nearest.value > 10, let route, let p = places[nearest.key], route.distanceToRoute(east: p.x, north: p.y, limit: 8) < 8 {
                        reach = min(reach, nearest.value)
                    }
                    guard nearest.value < reach else { continue }
                    for step in next[nearest.key] ?? [] where distances[step.key] == nil {
                        open[step.key] = min(open[step.key] ?? .infinity, nearest.value + step.metres)
                    }
                }
                climbs.append(Climb(extra: bridge.extra, length: reach, distances: distances))
            }
        }

        private static func height(_ climb: Climb, _ distance: Double) -> Double { climb.extra * (1 - smoothstep(0, climb.length, distance)) }

        /// For a point that ways share.
        func raise(at node: SIMD2<Double>) -> Double {
            let key = Self.key(node)
            return climbs.reduce(0) { best, climb in climb.distances[key].map { max(best, Self.height(climb, $0)) } ?? best }
        }

        /// For places on a way (`samples`, on the line of `way`).
        func raises(_ samples: [SIMD2<Double>], on way: [SIMD2<Double>]) -> [Double] {
            var out = [Double](repeating: 0, count: samples.count)
            for climb in climbs {
                let ends = way.map { climb.distances[Self.key($0)] }
                guard ends.contains(where: { $0 != nil }) else { continue }
                for (n, p) in samples.enumerated() {
                    // The segment that the place lies on.
                    var best = Double.infinity, distance = Double.infinity
                    for i in 0..<(way.count - 1) {
                        let a = way[i], ab = way[i + 1] - a, square = simd_dot(ab, ab)
                        guard square > 1e-9 else { continue }
                        let u = min(max(simd_dot(p - a, ab) / square, 0), 1), off = simd_distance(p, a + ab * u)
                        guard off < best else { continue }
                        best = off
                        let metres = square.squareRoot()
                        distance = min((ends[i] ?? .infinity) + u * metres, (ends[i + 1] ?? .infinity) + (1 - u) * metres)
                    }
                    if distance < climb.length { out[n] = max(out[n], Self.height(climb, distance)) }
                }
            }
            return out
        }
    }

    /// The walls that carry a ramp, from both edges of the way down into the ground.
    static func walls(_ points: [SIMD2<Double>], heights: [Double], raised: [Double], width: Double, lift: Double, heightAt: (Double, Double) -> Double?,
                      into mesh: inout MeshData) {
        guard raised.count == points.count, raised.contains(where: { $0 > 0.05 }) else { return }
        let uv = ObjectPalette.uv(ObjectPalette.Index.wallStone)
        for i in 0..<(points.count - 1) where max(raised[i], raised[i + 1]) > 0.05 {
            let a = StreetMesh.edges(points, i, width: width, offset: 0), b = StreetMesh.edges(points, i + 1, width: width, offset: 0)
            let middle = (points[i] + points[i + 1]) / 2, inside = SIMD3(Float(middle.x), Float(heights[i]), Float(-middle.y))
            for (from, to) in [(a.left, b.left), (a.right, b.right)] {
                let low = heightAt(from.x, from.y) ?? heights[i], lowNext = heightAt(to.x, to.y) ?? heights[i + 1]
                func at(_ p: SIMD2<Double>, _ y: Double) -> SIMD3<Float> { SIMD3(Float(p.x), Float(y), Float(-p.y)) }
                mesh.addFlatQuad(at(from, low - 0.4), at(to, lowNext - 0.4), at(to, lowNext + lift + raised[i + 1]), at(from, low + lift + raised[i]), uv: uv, awayFrom: inside)
            }
        }
    }
}
