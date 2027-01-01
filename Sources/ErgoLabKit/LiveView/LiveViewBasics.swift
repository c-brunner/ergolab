// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

// Pure logic of the live view playground (see Plans/live-view-plan.md): coordinates, map tiles, terrain heights,
// the route in local metres and the follow camera. Nothing here depends on RealityKit, so CI can test it.

/// A flat east/north frame in metres around an origin. Fine for a route a few dozen kilometres long.
public struct LocalFrame: Sendable, Equatable {
    public static let metersPerDegreeLatitude = 111_132.0
    public let origin: GeoPoint
    private let metersPerDegreeLongitude: Double

    public init(origin: GeoPoint) {
        self.origin = origin
        self.metersPerDegreeLongitude = 111_320.0 * cos(origin.latitude * .pi / 180)
    }

    /// x = metres east of the origin, y = metres north of it.
    public func local(latitude: Double, longitude: Double) -> SIMD2<Double> {
        SIMD2((longitude - origin.longitude) * metersPerDegreeLongitude,
              (latitude - origin.latitude) * Self.metersPerDegreeLatitude)
    }

    public func local(_ point: GeoPoint) -> SIMD2<Double> { local(latitude: point.latitude, longitude: point.longitude) }

    public func geo(east: Double, north: Double) -> (latitude: Double, longitude: Double) {
        (origin.latitude + north / Self.metersPerDegreeLatitude, origin.longitude + east / metersPerDegreeLongitude)
    }
}

/// A web-mercator map tile (the "slippy map" scheme).
public struct TileID: Hashable, Sendable {
    public let zoom: Int
    public let x: Int
    public let y: Int

    public init(zoom: Int, x: Int, y: Int) {
        self.zoom = zoom
        self.x = x
        self.y = y
    }

    public var east: TileID { TileID(zoom: zoom, x: x + 1, y: y) }
    public var south: TileID { TileID(zoom: zoom, x: x, y: y + 1) }
    public var southEast: TileID { TileID(zoom: zoom, x: x + 1, y: y + 1) }
    public var path: String { "\(zoom)/\(x)/\(y)" }
}

public enum TileMath {
    public static let tileSize = 256

    public static func worldPixels(zoom: Int) -> Double { Double(tileSize) * Double(1 << zoom) }

    /// Position in world pixels (origin top left, y grows to the south) at a zoom level.
    public static func pixel(latitude: Double, longitude: Double, zoom: Int) -> (x: Double, y: Double) {
        let world = worldPixels(zoom: zoom)
        let lat = min(max(latitude, -85.0511), 85.0511) * .pi / 180
        return ((longitude + 180) / 360 * world, (1 - asinh(tan(lat)) / .pi) / 2 * world)
    }

    public static func coordinate(pixelX: Double, pixelY: Double, zoom: Int) -> (latitude: Double, longitude: Double) {
        let world = worldPixels(zoom: zoom)
        let longitude = pixelX / world * 360 - 180
        let latitude = atan(sinh(.pi * (1 - 2 * pixelY / world))) * 180 / .pi
        return (latitude, longitude)
    }

    public static func tile(latitude: Double, longitude: Double, zoom: Int) -> TileID {
        let p = pixel(latitude: latitude, longitude: longitude, zoom: zoom)
        let count = 1 << zoom
        return TileID(zoom: zoom, x: min(max(Int(p.x / Double(tileSize)), 0), count - 1),
                      y: min(max(Int(p.y / Double(tileSize)), 0), count - 1))
    }

    /// Ground metres per pixel at a latitude.
    public static func metersPerPixel(latitude: Double, zoom: Int) -> Double {
        40_075_016.686 * cos(latitude * .pi / 180) / worldPixels(zoom: zoom)
    }

    /// Web-mercator metres per pixel (the same everywhere at one zoom level): a continuous scale for noise.
    public static func mercatorMetersPerPixel(zoom: Int) -> Double { 40_075_016.686 / worldPixels(zoom: zoom) }

    /// Free elevation tiles on the AWS open data registry ("Terrarium" encoding).
    public static func terrariumURL(_ tile: TileID) -> URL {
        URL(string: "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/\(tile.path).png")!
    }

    /// Terrarium: height in metres = red * 256 + green + blue / 256 - 32768.
    public static func height(red: UInt8, green: UInt8, blue: UInt8) -> Float {
        Float(red) * 256 + Float(green) + Float(blue) / 256 - 32768
    }
}

/// The heights of one 256 x 256 terrain tile in metres above sea level; row 0 is the northern edge.
public struct HeightTile: Sendable {
    public static let size = 256
    public let id: TileID
    public let heights: [Float]

    public init(id: TileID, heights: [Float]) {
        precondition(heights.count == Self.size * Self.size)
        self.id = id
        self.heights = heights
    }

    /// From the pixels (RGBA, 8 bit) of a Terrarium PNG.
    public init?(id: TileID, rgba: [UInt8]) {
        guard rgba.count == Self.size * Self.size * 4 else { return nil }
        var out = [Float](repeating: 0, count: Self.size * Self.size)
        for i in 0..<out.count {
            out[i] = TileMath.height(red: rgba[4 * i], green: rgba[4 * i + 1], blue: rgba[4 * i + 2])
        }
        self.init(id: id, heights: out)
    }
}

/// Heights from the tiles that are loaded. Samples the same step grid and triangles as the terrain mesh (`steps`), so that the road
/// and the plants sit on the surface that is drawn and not on the finer data below it.
public struct TerrainSampler: Sendable {
    public var tiles: [TileID: HeightTile] = [:]
    public let frame: LocalFrame
    /// Pixels between two mesh vertices at each zoom level.
    public var steps: [Int: Int] = [14: 2, 12: 4, 10: 4]
    /// The grid of zoom 14 where it gets coarser away from the route; `nil` = `steps[14]` everywhere.
    public var detail: TerrainDetail?

    public init(frame: LocalFrame) { self.frame = frame }

    /// The height at a world pixel of a zoom level; `nil` when that tile is not loaded.
    public func pixelHeight(zoom: Int, gx: Int, gy: Int) -> Float? {
        guard gx >= 0, gy >= 0, let tile = tiles[TileID(zoom: zoom, x: gx >> 8, y: gy >> 8)] else { return nil }
        return tile.heights[(gy & 255) * HeightTile.size + (gx & 255)]
    }

    public func height(east: Double, north: Double, zoom: Int) -> Double? {
        let g = frame.geo(east: east, north: north)
        let p = TileMath.pixel(latitude: g.latitude, longitude: g.longitude, zoom: zoom)
        let detail = zoom == 14 ? self.detail : nil
        let step = detail?.step(blockX: Int(p.x) / TerrainDetail.blockSize, blockY: Int(p.y) / TerrainDetail.blockSize) ?? max(steps[zoom] ?? 1, 1)
        func vertex(_ gx: Int, _ gy: Int) -> Float? {
            guard let detail else { return pixelHeight(zoom: zoom, gx: gx, gy: gy) }
            return detail.drawnHeight(gx: gx, gy: gy) { pixelHeight(zoom: zoom, gx: $0, gy: $1) }
        }
        let fx = p.x / Double(step), fy = p.y / Double(step)
        let ix = Int(fx.rounded(.down)), iy = Int(fy.rounded(.down))
        let tx = fx - Double(ix), ty = fy - Double(iy)
        guard let h00 = vertex(ix * step, iy * step),
              let h10 = vertex((ix + 1) * step, iy * step),
              let h01 = vertex(ix * step, (iy + 1) * step),
              let h11 = vertex((ix + 1) * step, (iy + 1) * step) else { return nil }
        // The same two triangles as `TerrainMesh` (the diagonal runs from the south-west to the north-east corner), not a bilinear blend,
        // which on a steep, rough slope lies metres above or below the drawn surface (plants and stones floated).
        if tx + ty <= 1 {
            return Double(h00) + tx * Double(h10 - h00) + ty * Double(h01 - h00)
        }
        return Double(h11) + (1 - tx) * Double(h01 - h11) + (1 - ty) * Double(h10 - h11)
    }

    /// The finest data that is loaded at a position.
    public func height(east: Double, north: Double) -> Double? {
        for zoom in [14, 12, 10] {
            if let h = height(east: east, north: north, zoom: zoom) { return h }
        }
        return nil
    }

    /// Only the finest level (what the road and the plants need).
    public func nearHeight(east: Double, north: Double) -> Double? { height(east: east, north: north, zoom: 14) }
}

/// A route in local metres, resampled to an even spacing, with the distance along it.
public struct LocalRoute: Sendable {
    public let east: [Double]
    public let north: [Double]
    public let cumulative: [Double]
    /// The route points sorted into a grid of square cells (for "how far is this spot from the road?").
    private let grid: [GridKey: [Int32]]
    private static let cellSize = 24.0
    /// A route point about every 100 m and the last one, for distances of kilometres (`farDistance`).
    private let sparse: [SIMD2<Double>]

    private struct GridKey: Hashable, Sendable { var x: Int32; var y: Int32 }

    /// `smoothing` passes of a (1, 2, 1) / 4 filter over the points (the ends stay): a route from a routing service has sharp jogs where it
    /// goes round a kerb or a roundabout, and the road ribbon (6 m wide) folds there. Three passes at 3 m round a corner over about 8 m
    /// and move a curve of 10 m radius by under a metre; the length along the route stays the same (so distances still match the course).
    public init(points: [GeoPoint], frame: LocalFrame, spacing: Double = 3, smoothing: Int = 0) {
        let samples = CourseMath.resample(points, spacing: spacing)
        var e: [Double] = [], n: [Double] = [], c: [Double] = []
        for sample in samples {
            let p = frame.local(sample)
            if let lastE = e.last, let lastN = n.last, let lastC = c.last {
                let length = hypot(p.x - lastE, p.y - lastN)
                if length < 0.01 { continue }
                c.append(lastC + length)
            } else {
                c.append(0)
            }
            e.append(p.x)
            n.append(p.y)
        }
        if smoothing > 0, e.count >= 3, let original = c.last {
            for _ in 0..<smoothing {
                var softE = e, softN = n
                for i in 1..<(e.count - 1) {
                    softE[i] = (e[i - 1] + 2 * e[i] + e[i + 1]) / 4
                    softN[i] = (n[i - 1] + 2 * n[i] + n[i + 1]) / 4
                }
                e = softE
                n = softN
            }
            var along: [Double] = [0]
            for i in 1..<e.count { along.append(along[i - 1] + hypot(e[i] - e[i - 1], n[i] - n[i - 1])) }
            let scale = (along.last ?? 0) > 0 ? original / (along.last ?? original) : 1
            c = along.map { $0 * scale }
        }
        east = e
        north = n
        cumulative = c
        var cells: [GridKey: [Int32]] = [:]
        for index in 0..<e.count {
            let key = GridKey(x: Int32(floor(e[index] / Self.cellSize)), y: Int32(floor(n[index] / Self.cellSize)))
            cells[key, default: []].append(Int32(index))
        }
        grid = cells
        var few: [SIMD2<Double>] = []
        var next = -Double.infinity
        for i in c.indices where c[i] >= next || i == c.count - 1 {
            few.append(SIMD2(e[i], n[i]))
            next = c[i] + 100
        }
        sparse = few
    }

    /// The distance (m) from a spot to the route over any range, up to about 50 m too long (less the farther away). `distanceToRoute` is
    /// exact but only looks a few cells around. Infinite for an empty route.
    public func farDistance(east e: Double, north n: Double) -> Double {
        var best = Double.infinity
        for p in sparse {
            let dx = p.x - e, dy = p.y - n
            best = min(best, dx * dx + dy * dy)
        }
        return best.squareRoot()
    }

    /// The distance (m) from a spot to the nearest part of the route, looking at most about `limit` metres around (up to 24 m
    /// is exact; further away the answer is `limit`). Catches hairpins, where another leg of the road passes close by.
    public func distanceToRoute(east e: Double, north n: Double, limit: Double = 24) -> Double {
        guard east.count >= 2 else { return limit }
        let cx = Int(floor(e / Self.cellSize)), cy = Int(floor(n / Self.cellSize))
        let reach = max(1, Int((limit / Self.cellSize).rounded(.up)))
        var best = limit
        func segment(_ i: Int, _ j: Int) {
            let ax = east[i], ay = north[i], bx = east[j], by = north[j]
            let dx = bx - ax, dy = by - ay
            let lengthSquared = dx * dx + dy * dy
            var t = lengthSquared > 0 ? ((e - ax) * dx + (n - ay) * dy) / lengthSquared : 0
            t = min(max(t, 0), 1)
            best = min(best, hypot(e - (ax + dx * t), n - (ay + dy * t)))
        }
        for gx in (cx - reach)...(cx + reach) {
            for gy in (cy - reach)...(cy + reach) {
                guard let list = grid[GridKey(x: Int32(gx), y: Int32(gy))] else { continue }
                for item in list {
                    let i = Int(item)
                    if i + 1 < east.count { segment(i, i + 1) }
                    if i > 0 { segment(i - 1, i) }
                }
            }
        }
        return best
    }

    /// The nearest part of the route within `limit` metres: how far away it is and the distance along the route there. `nil` when
    /// the route is not that close.
    public func nearest(east e: Double, north n: Double, limit: Double = 24) -> (distance: Double, along: Double)? {
        guard east.count >= 2 else { return nil }
        let cx = Int(floor(e / Self.cellSize)), cy = Int(floor(n / Self.cellSize))
        let reach = max(1, Int((limit / Self.cellSize).rounded(.up)))
        var best = limit
        var bestAlong: Double?
        func segment(_ i: Int, _ j: Int) {
            let ax = east[i], ay = north[i], bx = east[j], by = north[j]
            let dx = bx - ax, dy = by - ay
            let lengthSquared = dx * dx + dy * dy
            var t = lengthSquared > 0 ? ((e - ax) * dx + (n - ay) * dy) / lengthSquared : 0
            t = min(max(t, 0), 1)
            let d = hypot(e - (ax + dx * t), n - (ay + dy * t))
            if d < best { best = d; bestAlong = cumulative[i] + (cumulative[j] - cumulative[i]) * t }
        }
        for gx in (cx - reach)...(cx + reach) {
            for gy in (cy - reach)...(cy + reach) {
                guard let list = grid[GridKey(x: Int32(gx), y: Int32(gy))] else { continue }
                for item in list {
                    let i = Int(item)
                    if i + 1 < east.count { segment(i, i + 1) }
                    if i > 0 { segment(i - 1, i) }
                }
            }
        }
        guard let bestAlong else { return nil }
        return (best, bestAlong)
    }

    /// The largest `value(distance, along)` over the parts of the route around a spot (exact up to 24 m, like `distanceToRoute`); 0 when there are none.
    public func largest(east e: Double, north n: Double, value: (_ distance: Double, _ along: Double) -> Double) -> Double {
        guard east.count >= 2 else { return 0 }
        let cx = Int(floor(e / Self.cellSize)), cy = Int(floor(n / Self.cellSize))
        var best = 0.0
        for gx in (cx - 1)...(cx + 1) {
            for gy in (cy - 1)...(cy + 1) {
                for item in grid[GridKey(x: Int32(gx), y: Int32(gy))] ?? [] {
                    // Each point stands for the segments on both sides of it.
                    for i in max(Int(item) - 1, 0)...min(Int(item), east.count - 2) {
                        let dx = east[i + 1] - east[i], dy = north[i + 1] - north[i]
                        let lengthSquared = dx * dx + dy * dy
                        let t = lengthSquared > 0 ? min(max(((e - east[i]) * dx + (n - north[i]) * dy) / lengthSquared, 0), 1) : 0
                        let distance = hypot(e - (east[i] + dx * t), n - (north[i] + dy * t))
                        if distance < 24 { best = max(best, value(distance, cumulative[i] + (cumulative[i + 1] - cumulative[i]) * t)) }
                    }
                }
            }
        }
        return best
    }

    /// Where the route has been at this place before, in either direction, at most `within` metres beside it (a course that turns round and comes
    /// back on the same road, or a second lap): the latest such distance along it. `nil` where it comes by for the first time.
    public func earlierPass(at meters: Double, within: Double = 1.5) -> Double? {
        guard east.count >= 2 else { return nil }
        let p = point(at: meters), t = tangent(at: meters), cx = Int(floor(p.x / Self.cellSize)), cy = Int(floor(p.y / Self.cellSize))
        var best: Double?
        for gx in (cx - 1)...(cx + 1) {
            for gy in (cy - 1)...(cy + 1) {
                for item in grid[GridKey(x: Int32(gx), y: Int32(gy))] ?? [] {
                    let i = Int(item)
                    guard i + 1 < east.count, cumulative[i] < meters - 6 else { continue }
                    let a = SIMD2(east[i], north[i]), d = SIMD2(east[i + 1], north[i + 1]) - a, length = hypot(d.x, d.y)
                    guard length > 1e-6 else { continue }
                    let share = min(max(((p.x - a.x) * d.x + (p.y - a.y) * d.y) / (length * length), 0), 1), off = p - a - d * share
                    guard hypot(off.x, off.y) <= within else { continue }
                    // (Not the piece just ridden: only what runs the other way, or lies well back.)
                    let along = cumulative[i] + (cumulative[i + 1] - cumulative[i]) * share, same = (d.x * t.x + d.y * t.y) / length
                    guard same < -0.9 || (same > 0.9 && along < meters - 40) else { continue }
                    best = max(best ?? along, along)
                }
            }
        }
        return best
    }

    public var totalMeters: Double { cumulative.last ?? 0 }
    public var isEmpty: Bool { east.count < 2 }

    /// The position `meters` along the route (clamped to its ends).
    public func point(at meters: Double) -> SIMD2<Double> {
        guard let last = cumulative.last, east.count >= 2 else { return east.isEmpty ? .zero : SIMD2(east[0], north[0]) }
        if meters <= 0 { return SIMD2(east[0], north[0]) }
        if meters >= last { return SIMD2(east[east.count - 1], north[north.count - 1]) }
        var low = 0, high = cumulative.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if cumulative[mid] <= meters { low = mid } else { high = mid }
        }
        let span = cumulative[high] - cumulative[low]
        let f = span > 0 ? (meters - cumulative[low]) / span : 0
        return SIMD2(east[low] + (east[high] - east[low]) * f, north[low] + (north[high] - north[low]) * f)
    }

    /// The unit direction of travel (east, north) around a position, over `window` metres.
    public func tangent(at meters: Double, window: Double = 6) -> SIMD2<Double> {
        let a = point(at: meters - window / 2), b = point(at: meters + window / 2)
        let d = b - a
        let length = hypot(d.x, d.y)
        return length > 1e-9 ? d / length : SIMD2(0, 1)
    }

    /// The tiles at a zoom level that the route touches between two distances, nearest first.
    public func tiles(from start: Double, to end: Double, frame: LocalFrame, zoom: Int, sampleEvery: Double = 100) -> [TileID] {
        var seen = Set<TileID>()
        var out: [TileID] = []
        var d = max(0, start)
        let limit = min(end, totalMeters)
        while true {
            let p = point(at: d)
            let g = frame.geo(east: p.x, north: p.y)
            let id = TileMath.tile(latitude: g.latitude, longitude: g.longitude, zoom: zoom)
            if seen.insert(id).inserted { out.append(id) }
            if d >= limit { break }
            d = min(d + sampleEvery, limit)
        }
        return out
    }
}

public struct CameraPose: Sendable, Equatable {
    /// All in local metres (east, north).
    public var position: SIMD2<Double>
    public var target: SIMD2<Double>
    public var rider: SIMD2<Double>
    /// Radians, 0 = north, clockwise.
    public var heading: Double
}

public enum ChaseCamera {
    /// The rider is at most so far (radians) beside the middle of the picture: half of the narrow side of an upright phone shows about 0.25.
    public static let widestAngle = 0.17

    /// The point to look at, turned about the camera (east, north) until the rider is in the picture. In the tight hairpins of a trail the place
    /// ahead on the route lies beside or behind the rider.
    public static func keepingInView(rider: SIMD2<Double>, from position: SIMD2<Double>, target: SIMD2<Double>, widest: Double = widestAngle) -> SIMD2<Double> {
        let toRider = rider - position, toTarget = target - position
        let reach = hypot(toTarget.x, toTarget.y)
        guard hypot(toRider.x, toRider.y) > 0.5, reach > 0.5 else { return target }
        let angle = atan2(toRider.x * toTarget.y - toRider.y * toTarget.x, toRider.x * toTarget.x + toRider.y * toTarget.y)
        guard abs(angle) > widest else { return target }
        let heading = atan2(toRider.y, toRider.x) + (angle > 0 ? widest : -widest)
        // Looked at along the way there: not farther than the target, so that the view does not tip up or down.
        return position + SIMD2(cos(heading), sin(heading)) * reach
    }

    /// A camera behind the rider on the route (so it follows the bends) and a target ahead. `offset`: metres to the right of the route at a distance
    /// along it (the lane), for all three of them.
    public static func pose(route: LocalRoute, distance: Double, behind: Double = 4, lookAhead: Double = 20, offset: (Double) -> Double = { _ in 0 }) -> CameraPose {
        func aside(_ along: Double) -> SIMD2<Double> {
            let t = route.tangent(at: min(max(along, 0), route.totalMeters))
            return SIMD2(t.y, -t.x) * offset(along)
        }
        let rider = route.point(at: distance) + aside(distance)
        let tangent = route.tangent(at: distance)
        let back = distance - behind
        let position = (back >= 0 ? route.point(at: back) : route.point(at: 0) + tangent * back) + aside(back)
        let ahead = distance + lookAhead
        let target = (ahead <= route.totalMeters
            ? route.point(at: ahead)
            : route.point(at: route.totalMeters) + tangent * (ahead - route.totalMeters)) + aside(ahead)
        return CameraPose(position: position, target: target, rider: rider, heading: atan2(tangent.x, tangent.y))
    }
}

public enum FollowSmoothing {
    /// The share of the way to a new value to move in `dt` seconds with time constant `tau` (frame rate independent).
    public static func factor(dt: Double, tau: Double) -> Double { 1 - exp(-dt / max(tau, 1e-6)) }
}
