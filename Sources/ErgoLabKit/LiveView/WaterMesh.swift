// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Splits a simple polygon (no holes) into triangles by ear clipping.
public enum PolygonTriangulator {
    /// Whether `point` lies inside the polygon (even-odd rule; a closing point equal to the first one is fine).
    public static func contains(_ ring: [SIMD2<Double>], _ point: SIMD2<Double>) -> Bool {
        guard ring.count >= 3 else { return false }
        var inside = false
        var previous = ring[ring.count - 1]
        for current in ring {
            if (current.y > point.y) != (previous.y > point.y),
               point.x < (previous.x - current.x) * (point.y - current.y) / (previous.y - current.y) + current.x {
                inside.toggle()
            }
            previous = current
        }
        return inside
    }

    /// Triangles as index triples into `ring` (a closing point equal to the first one is ignored). Counter-clockwise.
    public static func triangulate(_ ring: [SIMD2<Double>]) -> [Int] {
        var points = ring
        if points.count > 1, points.first == points.last { points.removeLast() }
        guard points.count >= 3 else { return [] }
        var order = Array(0..<points.count)
        if signedArea(points) < 0 { order.reverse() }

        func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Double {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        var result: [Int] = []
        while order.count > 3 {
            var clipped = false
            let count = order.count
            for i in 0..<count {
                let previous = order[(i + count - 1) % count], current = order[i], next = order[(i + 1) % count]
                let a = points[previous], b = points[current], c = points[next]
                if cross(a, b, c) <= 1e-9 { continue }                   // a reflex or flat corner is no ear
                var blocked = false
                for other in order where other != previous && other != current && other != next {
                    let p = points[other]
                    if cross(a, b, p) > 1e-9, cross(b, c, p) > 1e-9, cross(c, a, p) > 1e-9 { blocked = true; break }
                }
                if blocked { continue }
                result += [previous, current, next]
                order.remove(at: i)
                clipped = true
                break
            }
            if !clipped { order.remove(at: 0) }                          // a degenerate outline: drop a corner and go on
        }
        if order.count == 3 { result += order }
        return result
    }

    public static func signedArea(_ points: [SIMD2<Double>]) -> Double {
        var sum = 0.0
        for i in 0..<points.count {
            let a = points[i], b = points[(i + 1) % points.count]
            sum += a.x * b.y - b.x * a.y
        }
        return sum / 2
    }

    /// At most `maxPoints` points of the ring, evenly picked (clipping is slow for thousands of points).
    public static func simplify(_ ring: [SIMD2<Double>], maxPoints: Int) -> [SIMD2<Double>] {
        var points = ring
        if points.count > 1, points.first == points.last { points.removeLast() }
        guard points.count > maxPoints, maxPoints >= 3 else { return points }
        let step = Double(points.count) / Double(maxPoints)
        return (0..<maxPoints).map { points[min(Int(Double($0) * step), points.count - 1)] }
    }

    /// The ring without the points that lie within `tolerance` metres of the line between those that stay (Douglas-Peucker); with more than
    /// `maxPoints` left the tolerance grows.
    public static func reduce(_ ring: [SIMD2<Double>], tolerance: Double, maxPoints: Int) -> [SIMD2<Double>] {
        var points = ring
        if points.count > 1, points.first == points.last { points.removeLast() }
        guard points.count > 4 else { return points }
        // Two fixed points: the first one and the one farthest from it.
        let far = points.indices.max { simd_distance_squared(points[$0], points[0]) < simd_distance_squared(points[$1], points[0]) } ?? points.count / 2
        let closed = points + [points[0]]
        var tolerance = tolerance
        while true {
            var stays = [Bool](repeating: false, count: closed.count), open = [(0, far), (far, closed.count - 1)]
            stays[0] = true
            stays[far] = true
            while let (first, last) = open.popLast() {
                guard last > first + 1 else { continue }
                let a = closed[first], along = closed[last] - a, length = max(simd_length_squared(along), 1e-12)
                var worst = 0.0, place = first
                for i in (first + 1)..<last {
                    let off = closed[i] - a, away = simd_distance(off, along * min(max(simd_dot(off, along) / length, 0), 1))
                    if away > worst { (worst, place) = (away, i) }
                }
                if worst > tolerance {
                    stays[place] = true
                    open += [(first, place), (place, last)]
                }
            }
            let left = points.indices.filter { stays[$0] }
            if left.count <= max(maxPoints, 4) { return left.map { points[$0] } }
            tolerance *= 1.5
        }
    }
}

/// Flat water surfaces for lakes and ribbons for rivers, as meshes in scene units (x east, y up, z south).
/// The same lake in more than one window of the map: the number of points and the box of its outline (m).
public struct LakeKey: Hashable, Sendable {
    let count: Int, box: SIMD4<Int32>
    public init(ring: [SIMD2<Double>]) {
        var low = SIMD2(repeating: Double.infinity), high = -low
        for p in ring { low = simd_min(low, p); high = simd_max(high, p) }
        count = ring.count
        box = ring.isEmpty ? .zero : SIMD4(Int32(low.x.rounded()), Int32(low.y.rounded()), Int32(high.x.rounded()), Int32(high.y.rounded()))
    }
}

public enum WaterMesh {
    public struct Result: Sendable {
        /// Lakes and other water areas (colour table).
        public var mesh = MeshData()
        /// Rivers and streams, with coordinates for `StreamTexture`.
        public var streams = MeshData()
        /// Foam strips along the shores of the lakes (`WaterShine`).
        public var shore = MeshData()
        /// Places along the shores of the lakes, for the reeds (`ReedBelt`), and the lakes themselves, for the boats (`LakeBoats`).
        public var banks: [ReedBelt.Bank] = [], lakes: [LakeBoats.Lake] = []
        /// Lakes and rivers left out because the terrain heights there are not loaded yet.
        public var skipped = 0
        /// Triangles of a water area on a slope that were left out because the ground there is too steep for water (a mapped outline that
        /// reaches up a hillside would otherwise cover it with a pale sheet).
        public var steepLeftOut = 0
        /// The mouths of pipes and stepping stones (colour table of the objects), and the stretches of the ride that go through open water.
        public var objects = MeshData()
        public var fords: [ClosedRange<Double>] = []
    }

    /// Steepest ground (rise over run, 0.35 = 19 degrees) on which a draped water triangle is still drawn.
    static let steepestWater = 0.35
    /// A shore at one height around a hill: the terrain inside an outline that varies more than this (middle half, metres) is no lake.
    static let widestLakeInterior = 8.0

    /// `heightAt` gives the terrain height at a local position, `nil` where it is not loaded. A lake lies a little above the
    /// low part of its shore (the elevation data is flat on a lake), a river a little above the ground.
    /// `clip` (local metres) is the part of the world that is drawn: a lake with a long outline (more than `detailedOutlinePoints` points) is
    /// filled in rows over its whole mapped outline, but only inside this box.
    public static func build(_ data: OSMData, clip: (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double)? = nil,
                             buildings: [[SIMD2<Double>]] = [], buildingMargin: Double = 3, levels: [LakeKey: Double] = [:], crossings: StreamMesh.Crossings? = nil,
                             heightAt: (_ east: Double, _ north: Double) -> Double?, lakeLift: Double = 0.25,
                             riverLift: Double = 0.15, drapeLift: Double = 0.35) -> Result {
        var result = Result()
        let uv = ObjectPalette.uv(ObjectPalette.Index.water)
        let up = SIMD3<Float>(0, 1, 0)

        for polygon in data.polygons where polygon.landClass == .water {
            let ring = PolygonTriangulator.simplify(polygon.ring, maxPoints: 300)
            guard ring.count >= 3, abs(PolygonTriangulator.signedArea(ring)) > 200 else { continue }
            var heights = ring.compactMap { heightAt($0.x, $0.y) }
            guard heights.count * 2 >= ring.count else { result.skipped += 1; continue }
            heights.sort()
            let spread = heights[heights.count * 3 / 4] - heights[heights.count / 4]
            // Only triangles inside the outline and outside the islands count: ear clipping of an outline that crosses itself (a ring joined
            // from pieces, or reduced to 300 points) can give triangles that lie outside it, and those flooded a village.
            let triangles = Self.insideTriangles(PolygonTriangulator.triangulate(ring), ring: ring, holes: polygon.holes)
            // A lake whose shore is steep has shore points at very different heights (they fall on the bank or in the water), so the
            // shore alone cannot tell a lake from a reservoir on a slope: the terrain inside the outline can (flat = a lake).
            let inner = Self.interior(ring, heightAt: heightAt)
            // A shore at one height can also surround a hill (an outline that was closed across a slope): then the terrain inside is
            // not flat either, and the area is not a lake.
            let flatShore = spread <= 3 && (inner?.spread ?? 0) <= Self.widestLakeInterior
            let inside = (inner.map { $0.spread <= 3 } ?? false) ? inner?.median : nil
            if flatShore || inside != nil {
                // A lake: the elevation data is flat on it, so one level a little above the low part of the shore (or the middle of the
                // flat terrain inside the outline).
                var levelHeight = flatShore ? heights[heights.count / 4] : (inside ?? heights[heights.count / 4])
                // Houses at the shore: the flat level stands above the coarse ground there (the elevation data is smoothed, the terrain
                // along the route is lowered), so water that reached a wall flooded the house. Buildings near the lake are cut out of the
                // surface (with a margin), which needs the row fill.
                // Another window of the map may have measured this lake already: one level, or the edge of a sheet shows where they overlap.
                let key = LakeKey(ring: polygon.ring)
                func shared(_ own: Double) -> Double { levels[key].flatMap { abs($0 - own) < Self.widestShare ? $0 : nil } ?? own }
                let nearby = Self.buildings(near: polygon.ring, clip: clip, in: buildings, margin: buildingMargin)
                if polygon.ring.count > Self.detailedOutlinePoints || !nearby.isEmpty {
                    // A long outline (a big lake such as the Woerthersee, 300 evenly picked points of it lie 150 m apart and cut across the
                    // bays, so the water covered the shore, the road and the houses): fill the real outline in rows, with the level from the
                    // shore near the drawn part.
                    if polygon.ring.count > Self.detailedOutlinePoints,
                       let local = Self.localShoreLevel(polygon.ring, clip: clip, heightAt: heightAt) { levelHeight = local }
                    let level = Float(shared(levelHeight + lakeLift))
                    Self.addRows(ring: polygon.ring, holes: polygon.holes, clip: clip, level: level, uv: uv, mesh: &result.mesh, obstacles: nearby)
                    WaterShine.addShore(ring: polygon.ring, holes: polygon.holes, clip: clip, level: Double(level), obstacles: nearby, heightAt: heightAt, into: &result.shore, banks: &result.banks)
                    result.lakes.append(.init(ring: polygon.ring, holes: polygon.holes, level: Double(level), key: key))
                    continue
                }
                let level = Float(shared(levelHeight + lakeLift))
                var index = 0
                while index + 2 < triangles.count {
                    let a = ring[triangles[index]], b = ring[triangles[index + 1]], c = ring[triangles[index + 2]]
                    let pa = SIMD3<Float>(Float(a.x), level, Float(-a.y)), pb = SIMD3<Float>(Float(b.x), level, Float(-b.y)),
                        pc = SIMD3<Float>(Float(c.x), level, Float(-c.y))
                    result.mesh.addFlatTriangle(pa, pb, pc, uv: uv, awayFrom: (pa + pb + pc) / 3 - up)
                    index += 3
                }
                WaterShine.addShore(ring: ring, holes: polygon.holes, clip: clip, level: Double(level), heightAt: heightAt, into: &result.shore, banks: &result.banks)
                result.lakes.append(.init(ring: ring, holes: polygon.holes, level: Double(level), key: key))
            } else {
                // A river bank or a reservoir on a slope: a flat level would float over the valley, so the surface follows the
                // terrain. The triangles are cut into small ones first so that they can follow it.
                // Its real outline: 300 evenly picked points of the Danube cut across the shore (water on the bank, dry strips of the river).
                let isLong = polygon.ring.count > Self.detailedOutlinePoints
                let outline = isLong ? PolygonTriangulator.reduce(polygon.ring, tolerance: Self.outlineTolerance, maxPoints: Self.mostOutlinePoints) : ring
                let parts = isLong ? Self.insideTriangles(PolygonTriangulator.triangulate(outline), ring: outline, holes: polygon.holes) : triangles
                // Houses beside it are left out of the surface (small triangles, so that the cut follows the walls).
                let houses = Self.buildings(near: polygon.ring, clip: clip, in: buildings, margin: buildingMargin)
                // (A wide river has a level, but its banks need small triangles all the same.)
                let maxEdge = isLong ? 25 : max(25, (abs(PolygonTriangulator.signedArea(ring)) / 3000).squareRoot())
                withoutActuallyEscaping(heightAt) { heightAt in
                    var draper = Draper(maxEdge: maxEdge, heightAt: heightAt, level: RiverLevel(ring: polygon.ring, holes: polygon.holes, heightAt: heightAt), lift: drapeLift, uv: uv, houses: houses)
                    for index in stride(from: 0, to: parts.count - 2, by: 3) { draper.add(outline[parts[index]], outline[parts[index + 1]], outline[parts[index + 2]]) }
                    result.mesh.append(draper.mesh())
                    result.steepLeftOut += draper.steep
                    if !draper.isComplete { result.skipped += 1 }
                }
            }
        }

        // Houses beside the river are cut out of it.
        StreamMesh.add(data.waterways, clip: clip, crossings: crossings, lift: riverLift,
                       houses: { Self.buildings(near: $0.points, clip: clip, in: buildings, margin: buildingMargin) }, heightAt: heightAt, into: &result)
        return result
    }

    /// The outlines of the buildings whose box touches the box of the lake (and the drawn box), grown by `margin` metres around their middle.
    static func buildings(near lake: [SIMD2<Double>], clip: (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double)?,
                          in buildings: [[SIMD2<Double>]], margin: Double) -> [[SIMD2<Double>]] {
        guard !buildings.isEmpty, !lake.isEmpty else { return [] }
        var lo = lake[0], hi = lake[0]
        for point in lake { lo = SIMD2(min(lo.x, point.x), min(lo.y, point.y)); hi = SIMD2(max(hi.x, point.x), max(hi.y, point.y)) }
        if let clip { lo = SIMD2(max(lo.x, clip.minEast), max(lo.y, clip.minNorth)); hi = SIMD2(min(hi.x, clip.maxEast), min(hi.y, clip.maxNorth)) }
        var result: [[SIMD2<Double>]] = []
        for ring in buildings where ring.count >= 3 {
            var bl = ring[0], bh = ring[0], sum = SIMD2<Double>(0, 0)
            for point in ring { bl = SIMD2(min(bl.x, point.x), min(bl.y, point.y)); bh = SIMD2(max(bh.x, point.x), max(bh.y, point.y)); sum += point }
            guard bh.x + margin >= lo.x, bl.x - margin <= hi.x, bh.y + margin >= lo.y, bl.y - margin <= hi.y else { continue }
            let centre = sum / Double(ring.count)
            let radius = max(ring.reduce(0.0) { $0 + hypot($1.x - centre.x, $1.y - centre.y) } / Double(ring.count), 1)
            let grow = 1 + margin / radius
            result.append(ring.map { centre + ($0 - centre) * grow })
        }
        return result
    }

    /// Outlines with more points than this are filled in rows (`addRows`) instead of by ear clipping on a reduced outline.
    static let detailedOutlinePoints = 300
    /// A level from another window is taken when it differs from the own one by less than this (m).
    public static let widestShare = 0.6

    /// The level of a lake from the shore points inside the drawn box (a little around it): the lower quarter of their heights; `nil` with fewer
    /// than 8 known heights.
    static func localShoreLevel(_ ring: [SIMD2<Double>], clip: (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double)?,
                                heightAt: (Double, Double) -> Double?) -> Double? {
        var heights: [Double] = []
        for point in ring {
            if let clip, point.x < clip.minEast - 200 || point.x > clip.maxEast + 200 || point.y < clip.minNorth - 200 || point.y > clip.maxNorth + 200 { continue }
            if let h = heightAt(point.x, point.y) { heights.append(h) }
        }
        guard heights.count >= 8 else { return nil }
        heights.sort()
        return heights[heights.count / 4]
    }

    /// Fills the outline (minus the holes) with horizontal strips of at most `maxRows` rows, each strip a rectangle per span between the
    /// outline's crossings (even-odd rule, so islands stay out). The ends of a span follow the outline from the lower to the upper border of
    /// the strip (a trapezoid), except next to a cut-out building, where they stay vertical; strips are 3 m high (more for an outline that is
    /// more than `maxRows * 3` m high); only the part inside `clip` is built.
    static func addRows(ring: [SIMD2<Double>], holes: [[SIMD2<Double>]], clip: (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double)?,
                        level: Float, uv: SIMD2<Float>, mesh: inout MeshData, rowHeight: Double = 3, maxRows: Int = 1500,
                        obstacles: [[SIMD2<Double>]] = []) {
        var lowY = Double.infinity, highY = -Double.infinity
        for point in ring { lowY = min(lowY, point.y); highY = max(highY, point.y) }
        if let clip { lowY = max(lowY, clip.minNorth); highY = min(highY, clip.maxNorth) }
        guard highY - lowY > 0.5 else { return }
        let step = max(rowHeight, (highY - lowY) / Double(maxRows))
        let rows = Int(((highY - lowY) / step).rounded(.up))
        var crossings = [[Double]](repeating: [], count: rows)
        // `phase` 0.5: the scanlines through the middle of the rows (rows of them); 0: through the row borders (rows + 1 of them).
        func forEachCrossing(_ points: [SIMD2<Double>], phase: Double = 0.5, lines: Int? = nil, _ body: (Int, Double) -> Void) {
            guard points.count >= 3 else { return }
            let count = lines ?? rows
            var previous = points[points.count - 1]
            for current in points {
                defer { previous = current }
                let (lo, hi) = previous.y <= current.y ? (previous, current) : (current, previous)
                guard hi.y > lo.y, hi.y > lowY, lo.y < highY else { continue }
                // The scanlines whose y lies in [lo.y, hi.y).
                let first = max(Int(((lo.y - lowY) / step - phase).rounded(.up)), 0)
                let last = min(Int(((hi.y - lowY) / step - phase).rounded(.up)) - 1, count - 1)
                guard first <= last else { continue }
                for row in first...last {
                    let y = lowY + (Double(row) + phase) * step
                    body(row, lo.x + (y - lo.y) / (hi.y - lo.y) * (hi.x - lo.x))
                }
            }
        }
        func add(_ points: [SIMD2<Double>]) { forEachCrossing(points) { crossings[$0].append($1) } }
        add(ring)
        for hole in holes { add(hole) }
        // The same outline cut along the row borders: a span whose two borders still have the same number of crossings gets slanted ends
        // (a trapezoid), so that a diagonal shore is a straight line and not a staircase of 3 m steps.
        var borders = [[Double]](repeating: [], count: rows + 1)
        func addBorders(_ points: [SIMD2<Double>]) { forEachCrossing(points, phase: 0, lines: rows + 1) { borders[$0].append($1) } }
        addBorders(ring)
        for hole in holes { addBorders(hole) }
        // The spans of each row that a building covers (every building on its own, even-odd), cut out of the water below.
        var cuts = [[(Double, Double)]](repeating: [], count: rows)
        for obstacle in obstacles {
            var local: [Int: [Double]] = [:]
            forEachCrossing(obstacle) { local[$0, default: []].append($1) }
            for (row, values) in local {
                let sorted = values.sorted()
                var k = 0
                while k + 1 < sorted.count { cuts[row].append((sorted[k], sorted[k + 1])); k += 2 }
            }
        }
        let up = SIMD3<Float>(0, 1, 0)
        for row in 0..<rows {
            let xs = crossings[row].sorted()
            let y0 = lowY + Double(row) * step, y1 = min(y0 + step, highY)
            var spans: [(Double, Double)] = []
            var i = 0
            while i + 1 < xs.count { spans.append((xs[i], xs[i + 1])); i += 2 }
            for cut in cuts[row] {
                var rest: [(Double, Double)] = []
                for span in spans {
                    if cut.1 <= span.0 || cut.0 >= span.1 { rest.append(span); continue }
                    if cut.0 > span.0 { rest.append((span.0, cut.0)) }
                    if cut.1 < span.1 { rest.append((cut.1, span.1)) }
                }
                spans = rest
            }
            // The ends of the spans at the lower and the upper border of the row, when nothing was cut out of this row and the outline keeps its
            // shape from one border to the other (the same number of crossings, and each span overlaps its partner).
            var lower = spans.map { $0 }, upper = spans.map { $0 }
            if cuts[row].isEmpty {
                let b0 = borders[row].sorted(), b1 = borders[row + 1].sorted()
                if b0.count == xs.count, b1.count == xs.count, y1 - y0 > step * 0.999 {
                    var ok = true
                    var low: [(Double, Double)] = [], high: [(Double, Double)] = []
                    var k = 0
                    while k + 1 < xs.count {
                        low.append((b0[k], b0[k + 1])); high.append((b1[k], b1[k + 1]))
                        if low[low.count - 1].1 < high[high.count - 1].0 || high[high.count - 1].1 < low[low.count - 1].0 { ok = false }
                        k += 2
                    }
                    if ok { lower = low; upper = high }
                }
            }
            for (spanIndex, span) in spans.enumerated() {
                var x0 = lower[spanIndex].0, x1 = lower[spanIndex].1
                var u0 = upper[spanIndex].0, u1 = upper[spanIndex].1
                if let clip {
                    x0 = max(x0, clip.minEast); x1 = min(x1, clip.maxEast)
                    u0 = max(u0, clip.minEast); u1 = min(u1, clip.maxEast)
                }
                guard span.1 - span.0 > 0.01, x1 - x0 > 0.01 || u1 - u0 > 0.01 else { continue }
                x1 = max(x1, x0); u1 = max(u1, u0)
                let sw = SIMD3<Float>(Float(x0), level, Float(-y0)), se = SIMD3<Float>(Float(x1), level, Float(-y0))
                let ne = SIMD3<Float>(Float(u1), level, Float(-y1)), nw = SIMD3<Float>(Float(u0), level, Float(-y1))
                let centre = (sw + ne) / 2 - up
                mesh.addFlatTriangle(sw, se, ne, uv: uv, awayFrom: centre)
                mesh.addFlatTriangle(sw, ne, nw, uv: uv, awayFrom: centre)
            }
        }
    }

    /// The triangles (corner indices, three at a time) whose middle lies inside the outline and in none of its holes.
    static func insideTriangles(_ indices: [Int], ring: [SIMD2<Double>], holes: [[SIMD2<Double>]]) -> [Int] {
        var kept: [Int] = []
        var index = 0
        while index + 2 < indices.count {
            let a = ring[indices[index]], b = ring[indices[index + 1]], c = ring[indices[index + 2]]
            let middle = (a + b + c) / 3
            if PolygonTriangulator.contains(ring, middle), !holes.contains(where: { PolygonTriangulator.contains($0, middle) }) {
                kept.append(contentsOf: indices[index..<(index + 3)])
            }
            index += 3
        }
        return kept
    }

    /// The height of the flat terrain inside an outline, or `nil` when the terrain inside is not flat (or too little of it is known).
    /// A grid of up to 20 x 20 points over the bounding box; the points inside the outline are sorted and the middle half must lie
    /// within 3 m (the elevation data is flat on a lake). The level is the median.
    static func interiorLevel(_ ring: [SIMD2<Double>], heightAt: (Double, Double) -> Double?) -> Double? {
        guard let found = Self.interior(ring, heightAt: heightAt), found.spread <= 3 else { return nil }
        return found.median
    }

    /// The spread (middle half) and the median of the terrain heights inside an outline, or `nil` when too little of it is known.
    static func interior(_ ring: [SIMD2<Double>], heightAt: (Double, Double) -> Double?) -> (spread: Double, median: Double)? {
        var low = ring[0], high = ring[0]
        for point in ring { low = simd_min(low, point); high = simd_max(high, point) }
        let steps = 20
        var heights: [Double] = []
        for i in 0..<steps {
            for j in 0..<steps {
                let point = SIMD2(low.x + (high.x - low.x) * (Double(i) + 0.5) / Double(steps),
                                  low.y + (high.y - low.y) * (Double(j) + 0.5) / Double(steps))
                guard PolygonTriangulator.contains(ring, point), let height = heightAt(point.x, point.y) else { continue }
                heights.append(height)
            }
        }
        guard heights.count >= 20 else { return nil }
        heights.sort()
        return (heights[heights.count * 3 / 4] - heights[heights.count / 4], heights[heights.count / 2])
    }

    /// The outline of draped water with more than `detailedOutlinePoints` points keeps to the mapped one within this (m), with at most so many points.
    static let outlineTolerance = 3.0, mostOutlinePoints = 1200

    /// How far (m) the surface of draped water may lie below and above the one with all of its small triangles. Hardly any lower: the ground of a
    /// flat bank is only just under the water and would come through. A little higher is not seen.
    static let drapeTolerance = (below: 0.005, above: 0.03)

    /// A part of draped water: drawn already (or left out), or still one triangle with its corners on the ground, at most `below` and `above` metres off the small ones.
    private enum Drape { case done, whole(SIMD3<Double>, below: Double, above: Double) }

    private struct Draper {
        let maxEdge: Double, heightAt: (Double, Double) -> Double?, level: RiverLevel, lift: Double, uv: SIMD2<Float>
        /// The houses by the squares of 50 m that their boxes touch.
        private var houses: [SIMD2<Int>: [[SIMD2<Double>]]] = [:]
        var steep = 0, isComplete = true
        /// The triangles that stay, and the height of every corner of them.
        private var pieces: [(SIMD2<Double>, SIMD2<Double>, SIMD2<Double>)] = [], corners: [SIMD2<Double>: Double] = [:]

        init(maxEdge: Double, heightAt: @escaping (Double, Double) -> Double?, level: RiverLevel, lift: Double, uv: SIMD2<Float>, houses: [[SIMD2<Double>]]) {
            (self.maxEdge, self.heightAt, self.level, self.lift, self.uv) = (maxEdge, heightAt, level, lift, uv)
            for house in houses where !house.isEmpty {
                let low = Self.square(house.reduce(house[0]) { simd_min($0, $1) }), high = Self.square(house.reduce(house[0]) { simd_max($0, $1) })
                for x in low.x...high.x { for y in low.y...high.y { self.houses[SIMD2(x, y), default: []].append(house) } }
            }
        }

        private static func square(_ p: SIMD2<Double>) -> SIMD2<Int> { SIMD2(Int((p.x / 50).rounded(.down)), Int((p.y / 50).rounded(.down))) }

        /// Near houses the triangles are smaller, so that the cut follows the walls.
        private static let edgeAtHouses = 12.0

        /// Where the bank of a wide river bulges between the corners of a triangle, the triangles go down to this size.
        private static let edgeAtBanks = 7.0

        /// Whether the ground in the middle of a triangle of a wide river, or of one of its edges, reaches up to the water (nearly).
        private func groundComesThrough(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Bool {
            guard !level.isEmpty, let ga = heightAt(a.x, a.y), let gb = heightAt(b.x, b.y), let gc = heightAt(c.x, c.y) else { return false }
            let ha = level.surface(at: a, ground: ga), hb = level.surface(at: b, ground: gb), hc = level.surface(at: c, ground: gc)
            func isOver(_ p: SIMD2<Double>, _ height: Double) -> Bool { heightAt(p.x, p.y).map { $0 > height + lift - 0.05 } ?? false }
            return isOver((a + b) / 2, (ha + hb) / 2) || isOver((b + c) / 2, (hb + hc) / 2) || isOver((c + a) / 2, (hc + ha) / 2) || isOver((a + b + c) / 3, (ha + hb + hc) / 3)
        }

        /// Whether the box of a triangle (at most 50 m wide) touches a square with a house.
        private func touchesHouses(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Bool {
            guard !houses.isEmpty else { return false }
            let low = Self.square(simd_min(a, simd_min(b, c))), high = Self.square(simd_max(a, simd_max(b, c)))
            for x in low.x...high.x { for y in low.y...high.y where houses[SIMD2(x, y)] != nil { return true } }
            return false
        }

        private func isInHouse(_ p: SIMD2<Double>) -> Bool { houses[Self.square(p)]?.contains { PolygonTriangulator.contains($0, p) } ?? false }

        mutating func add(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) {
            if case .whole(let heights, _, _) = drape(a, b, c, depth: 0) { keep(a, b, c, heights) }
        }

        /// The surface. A large triangle beside small ones is cut where they have a corner on its edge: without that, points of the ground shine through the joints.
        func mesh() -> MeshData {
            var mesh = MeshData(), left = pieces
            while let (a, b, c) = left.popLast() {
                if let m = corner(between: a, b) { left += [(a, m, c), (m, b, c)] }
                else if let m = corner(between: b, c) { left += [(b, m, a), (m, c, a)] }
                else if let m = corner(between: c, a) { left += [(c, m, b), (m, a, b)] }
                else if let ha = corners[a], let hb = corners[b], let hc = corners[c] { draw(a, b, c, SIMD3(ha, hb, hc), &mesh) }
            }
            return mesh
        }

        /// (Edges are only ever cut in the middle, on both sides of them: a corner on an edge means that there is one in its middle.)
        private func corner(between a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double>? {
            let m = (a + b) / 2
            return m != a && m != b && corners[m] != nil ? m : nil
        }

        private mutating func keep(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, _ heights: SIMD3<Double>) {
            pieces.append((a, b, c))
            (corners[a], corners[b], corners[c]) = (heights.x, heights.y, heights.z)
        }

        /// A triangle cut (across its longest edge, again and again) until its edges are at most `maxEdge` long, each corner at the terrain height plus `lift`.
        /// Two halves that lie in one plane (nearly: `drapeTolerance`) are put together again, so level water has few triangles.
        private mutating func drape(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, depth: Int) -> Drape {
            let ab = simd_distance(a, b), bc = simd_distance(b, c), ca = simd_distance(c, a)
            let longest = max(ab, bc, ca)
            if longest > maxEdge || (longest > Self.edgeAtHouses && longest <= 50 && touchesHouses(a, b, c))
                || (longest > Self.edgeAtBanks && longest <= maxEdge && groundComesThrough(a, b, c)), depth < 30 {
                // The longest edge runs from p to q; r is the corner opposite to it. The corners keep their order (and so the winding).
                let turn = ab >= bc && ab >= ca ? 0 : (bc >= ca ? 1 : 2)
                let (p, q, r) = turn == 0 ? (a, b, c) : (turn == 1 ? (b, c, a) : (c, a, b))
                let m = (p + q) / 2
                let first = drape(p, m, r, depth: depth + 1), second = drape(m, q, r, depth: depth + 1)
                if case .whole(let one, let below1, let above1) = first, case .whole(let two, let below2, let above2) = second {          // (heights at p, m, r and at m, q, r)
                    let step = (one.x + two.y) / 2 - one.y, below = max(below1, below2) + max(-step, 0), above = max(above1, above2) + max(step, 0)
                    if below <= drapeTolerance.below, above <= drapeTolerance.above {
                        let (hp, hq, hr) = (one.x, two.y, one.z)
                        return .whole(turn == 0 ? SIMD3(hp, hq, hr) : (turn == 1 ? SIMD3(hr, hp, hq) : SIMD3(hq, hr, hp)), below: below, above: above)
                    }
                }
                if case .whole(let heights, _, _) = first { keep(p, m, r, heights) }
                if case .whole(let heights, _, _) = second { keep(m, q, r, heights) }
                return .done
            }
            // A triangle that touches a house is left out.
            if !houses.isEmpty, isInHouse((a + b + c) / 3) || isInHouse(a) || isInHouse(b) || isInHouse(c) { return .done }
            // A corner where the terrain is not loaded: that part is left out.
            guard let ha = heightAt(a.x, a.y), let hb = heightAt(b.x, b.y), let hc = heightAt(c.x, c.y) else { isComplete = false; return .done }
            // Water does not lie on a hillside: where the ground is steep the triangle is left out.
            // (The low bank of a level river belongs to it: gaps there showed as stripes of ground in the Danube.)
            if max(ha, hb, hc) - min(ha, hb, hc) > steepestWater * max(ab, bc, ca, 1), !level.isBank(at: (a + b + c) / 3, ground: max(ha, hb, hc)) {
                steep += 1
                return .done
            }
            if level.isEmpty { return .whole(SIMD3(ha, hb, hc), below: 0, above: 0) }
            return .whole(SIMD3(level.surface(at: a, ground: ha), level.surface(at: b, ground: hb), level.surface(at: c, ground: hc)), below: 0, above: 0)
        }

        private func draw(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, _ heights: SIMD3<Double>, _ mesh: inout MeshData) {
            let pa = SIMD3<Float>(Float(a.x), Float(heights.x + lift), Float(-a.y)), pb = SIMD3<Float>(Float(b.x), Float(heights.y + lift), Float(-b.y)),
                pc = SIMD3<Float>(Float(c.x), Float(heights.z + lift), Float(-c.y))
            mesh.addFlatTriangle(pa, pb, pc, uv: uv, awayFrom: (pa + pb + pc) / 3 - SIMD3<Float>(0, 1, 0))
        }
    }
}
