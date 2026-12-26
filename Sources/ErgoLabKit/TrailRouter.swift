// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Routing on OpenStreetMap paths: the course builder asks Apple Maps for directions, which keeps to streets and rarely uses mountain trails.
/// This router reads the ways of the area (Overpass, no key), gives every kind of way a cost factor for the sport and finds the cheapest way
/// between two points. Engine-neutral and free of network code; the app fetches the data (`TrailQuery`).
public enum TrailProfile: String, Sendable {
    /// Walking and running: trails, footpaths and tracks are preferred, streets cost more the busier they are.
    case foot
    /// Cycling: cycleways, tracks and quiet streets are preferred; paths only at a high price (they may be rideable by mountain bike).
    case bike

    public init(sport: Sport) { self = sport == .running ? .foot : .bike }
}

/// One way from the map: its tags and the points of its line.
public struct TrailWay: Sendable, Equatable {
    public var tags: [String: String]
    public var points: [GeoPoint]
    public init(tags: [String: String], points: [GeoPoint]) {
        self.tags = tags
        self.points = points
    }
}

public enum TrailQuery {
    /// The query box is rounded outwards to a grid of this many degrees (about 2 km), so that the next taps in the same area find the answer in the cache.
    public static let grid = 0.02
    /// The longest leg (degrees of latitude or longitude across the box) that is routed on the map data; longer ones go to Apple Maps.
    public static let largestSpan = 0.3

    public struct Box: Sendable, Equatable {
        public var south: Double, west: Double, north: Double, east: Double
        public init(south: Double, west: Double, north: Double, east: Double) {
            self.south = south
            self.west = west
            self.north = north
            self.east = east
        }
    }

    /// The area to read for a leg: both points and a margin (a third of the leg, at least about 1 km) around them, rounded to the grid. `nil` when the leg is too long.
    public static func box(from: GeoPoint, to: GeoPoint) -> Box? {
        let latSpan = abs(from.latitude - to.latitude), lonSpan = abs(from.longitude - to.longitude)
        guard latSpan <= largestSpan, lonSpan <= largestSpan else { return nil }
        let margin = max(0.01, 0.35 * max(latSpan, lonSpan))
        func down(_ v: Double) -> Double { (v / grid).rounded(.down) * grid }
        func up(_ v: Double) -> Double { (v / grid).rounded(.up) * grid }
        return Box(south: down(min(from.latitude, to.latitude) - margin), west: down(min(from.longitude, to.longitude) - margin),
                   north: up(max(from.latitude, to.latitude) + margin), east: up(max(from.longitude, to.longitude) + margin))
    }

    public static func key(_ box: Box) -> String {
        String(format: "trail-%.2f_%.2f_%.2f_%.2f-v1", box.south, box.west, box.north, box.east)
    }

    /// Every way a person or a bike can use, except motorways.
    public static func query(_ box: Box) -> String {
        let area = String(format: "%.5f,%.5f,%.5f,%.5f", box.south, box.west, box.north, box.east)
        return """
        [out:json][timeout:60];
        (
          way["highway"~"^(path|footway|track|bridleway|pedestrian|cycleway|steps|service|living_street|residential|unclassified|road|tertiary|tertiary_link|secondary|secondary_link|primary|primary_link|trunk|trunk_link)$"](\(area));
        );
        out geom;
        """
    }

    /// The ways in an Overpass answer (`out geom`).
    public static func parse(_ data: Data) -> [TrailWay] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let elements = root["elements"] as? [[String: Any]] else { return [] }
        var ways: [TrailWay] = []
        for element in elements where (element["type"] as? String) == "way" {
            guard let tags = element["tags"] as? [String: String], tags["highway"] != nil, let geometry = element["geometry"] as? [[String: Any]] else { continue }
            let points = geometry.compactMap { item -> GeoPoint? in
                guard let latitude = item["lat"] as? Double, let longitude = item["lon"] as? Double else { return nil }
                return GeoPoint(latitude: latitude, longitude: longitude)
            }
            if points.count >= 2 { ways.append(TrailWay(tags: tags, points: points)) }
        }
        return ways
    }
}

/// What a way costs per metre for a sport (1 = the best kind of way); `nil` where the sport must not go.
public enum TrailCost {
    public static func factor(_ tags: [String: String], profile: TrailProfile) -> Double? {
        guard let highway = tags["highway"] else { return nil }
        let own = profile == .foot ? tags["foot"] : tags["bicycle"]
        let allowed = own == "yes" || own == "designated" || own == "permissive"
        if own == "no" { return nil }
        if tags["access"] == "no" || tags["access"] == "private", !allowed { return nil }
        var factor: Double
        switch profile {
        case .foot:
            switch highway {
            case "path", "footway", "bridleway", "pedestrian", "track": factor = 1.0
            case "cycleway": factor = 1.15
            case "steps": factor = 1.5
            case "service", "living_street": factor = 1.4
            case "unclassified": factor = 1.5
            case "residential": factor = 1.6
            case "road": factor = 2.0
            case "tertiary", "tertiary_link": factor = 1.8
            case "secondary", "secondary_link": factor = 2.4
            case "primary", "primary_link": factor = 3.5
            case "trunk", "trunk_link": guard allowed else { return nil }; factor = 5
            default: return nil
            }
            switch tags["sac_scale"] {
            case "mountain_hiking": factor *= 1.15
            case "demanding_mountain_hiking": factor *= 1.6
            case "alpine_hiking": factor *= 3
            case "demanding_alpine_hiking", "difficult_alpine_hiking": return nil
            default: break
            }
            switch tags["trail_visibility"] {
            case "bad": factor *= 2
            case "horrible": factor *= 4
            case "no": return nil
            default: break
            }
        case .bike:
            switch highway {
            case "cycleway": factor = 0.9
            case "track":
                switch tags["tracktype"] {
                case "grade3": factor = 1.4
                case "grade4": factor = 1.9
                case "grade5": factor = 2.4
                case "grade1", "grade2": factor = 1.0
                default: factor = 1.1
                }
            case "path": factor = allowed ? 1.1 : 1.9
            case "footway", "pedestrian", "bridleway": guard allowed else { return nil }; factor = 1.3
            case "service": factor = 1.3
            case "living_street": factor = 1.1
            case "residential", "unclassified": factor = 1.0
            case "road": factor = 1.2
            case "tertiary", "tertiary_link": factor = 1.1
            case "secondary", "secondary_link": factor = 1.4
            case "primary", "primary_link": factor = 2.4
            case "trunk", "trunk_link": guard allowed else { return nil }; factor = 3
            default: return nil
            }
            if let scale = tags["mtb:scale"].flatMap({ Int($0) }) {
                if scale >= 3 { return nil }
                factor *= 1 + 0.3 * Double(scale)
            }
        }
        return factor
    }
}

/// The network of one area and sport: nodes where ways share a point, edges with their cost, and the search for the cheapest route.
public struct TrailGraph: Sendable {
    struct Edge: Sendable {
        var to: Int
        var cost: Double
    }
    struct Segment: Sendable {
        var a: Int
        var b: Int
        var length: Double
        var factor: Double
    }

    /// The cheapest possible cost per metre (for the estimate that guides the search).
    static let bestFactor = 0.9

    var nodes: [GeoPoint] = []
    var edges: [[Edge]] = []
    var segments: [Segment] = []

    public var nodeCount: Int { nodes.count }
    public var segmentCount: Int { segments.count }

    public init(ways: [TrailWay], profile: TrailProfile) {
        struct Key: Hashable { var lat: Int, lon: Int }
        var index: [Key: Int] = [:]
        func node(_ point: GeoPoint, _ graph: inout TrailGraph) -> Int {
            let key = Key(lat: Int((point.latitude * 1e7).rounded()), lon: Int((point.longitude * 1e7).rounded()))
            if let known = index[key] { return known }
            let id = graph.nodes.count
            graph.nodes.append(GeoPoint(latitude: point.latitude, longitude: point.longitude))
            graph.edges.append([])
            index[key] = id
            return id
        }
        for way in ways {
            guard let factor = TrailCost.factor(way.tags, profile: profile) else { continue }
            for (p, q) in zip(way.points, way.points.dropFirst()) {
                let a = node(p, &self), b = node(q, &self)
                guard a != b else { continue }
                let length = CourseMath.distance(p, q)
                edges[a].append(Edge(to: b, cost: length * factor))
                edges[b].append(Edge(to: a, cost: length * factor))
                segments.append(Segment(a: a, b: b, length: length, factor: factor))
            }
        }
    }

    /// The nearest point on any usable way.
    struct Snap {
        var segment: Int
        /// 0 at the segment's first node, 1 at its second.
        var t: Double
        var distance: Double
        var point: GeoPoint
    }

    func snap(_ target: GeoPoint, within limit: Double) -> Snap? {
        let metersPerLat = 110_540.0
        let metersPerLon = 111_320.0 * cos(target.latitude * .pi / 180)
        var best: Snap?
        for (index, segment) in segments.enumerated() {
            let a = nodes[segment.a], b = nodes[segment.b]
            let ax = (a.longitude - target.longitude) * metersPerLon, ay = (a.latitude - target.latitude) * metersPerLat
            let bx = (b.longitude - target.longitude) * metersPerLon, by = (b.latitude - target.latitude) * metersPerLat
            let dx = bx - ax, dy = by - ay
            let lengthSquared = dx * dx + dy * dy
            guard lengthSquared > 0 else { continue }
            let t = min(max(-(ax * dx + ay * dy) / lengthSquared, 0), 1)
            let distance = hypot(ax + dx * t, ay + dy * t)
            if distance < limit, distance < (best?.distance ?? .infinity) {
                best = Snap(segment: index, t: t, distance: distance,
                            point: GeoPoint(latitude: a.latitude + (b.latitude - a.latitude) * t, longitude: a.longitude + (b.longitude - a.longitude) * t))
            }
        }
        return best
    }

    /// The cheapest route between two points as a line (both ends are moved onto the nearest way). `nil` when a point is further than
    /// `maxSnap` metres from every way or the two are not connected.
    public func route(from: GeoPoint, to: GeoPoint, maxSnap: Double = 250) -> [GeoPoint]? {
        guard let start = snap(from, within: maxSnap), let goal = snap(to, within: maxSnap) else { return nil }
        let first = segments[start.segment], last = segments[goal.segment]
        // Both points on one segment: going straight along it is one candidate (another way round can be cheaper where the segment is a bad road).
        let directCost: Double? = start.segment == goal.segment ? abs(start.t - goal.t) * first.length * first.factor : nil
        let startNode = nodes.count, goalNode = nodes.count + 1
        // Cost of reaching the two ends of the first segment from the start point, and from the two ends of the last one to the goal.
        let startCosts = [(first.a, start.t * first.length * first.factor), (first.b, (1 - start.t) * first.length * first.factor)]
        let goalCosts = [last.a: goal.t * last.length * last.factor, last.b: (1 - goal.t) * last.length * last.factor]
        var cost = [Double](repeating: .infinity, count: nodes.count + 2)
        var previous = [Int](repeating: -1, count: nodes.count + 2)
        var heap = MinHeap()
        cost[startNode] = 0
        heap.push(0, startNode)
        func estimate(_ node: Int) -> Double { node >= nodes.count ? 0 : CourseMath.distance(nodes[node], to) * Self.bestFactor }
        while let (_, node) = heap.pop() {
            if node == goalNode { break }
            let here = cost[node]
            func relax(_ next: Int, _ extra: Double) {
                let candidate = here + extra
                if candidate < cost[next] {
                    cost[next] = candidate
                    previous[next] = node
                    heap.push(candidate + estimate(next), next)
                }
            }
            if node == startNode {
                for (next, extra) in startCosts { relax(next, extra) }
                continue
            }
            for edge in edges[node] { relax(edge.to, edge.cost) }
            if let extra = goalCosts[node] { relax(goalNode, extra) }
        }
        if let directCost, directCost <= cost[goalNode] { return [start.point, goal.point] }
        guard previous[goalNode] >= 0 else { return nil }
        var chain: [Int] = []
        var at = previous[goalNode]
        while at != startNode, at >= 0 {
            chain.append(at)
            at = previous[at]
        }
        guard at == startNode else { return nil }
        let raw = [start.point] + chain.reversed().map { nodes[$0] } + [goal.point]
        // No doubled points where the snapped point is a node.
        var line: [GeoPoint] = []
        for point in raw where line.last.map({ CourseMath.distance($0, point) > 0.05 }) ?? true { line.append(point) }
        return line.count >= 2 ? line : nil
    }
}

/// A binary heap of (priority, value) pairs, smallest first.
struct MinHeap: Sendable {
    private var items: [(priority: Double, value: Int)] = []

    mutating func push(_ priority: Double, _ value: Int) {
        items.append((priority, value))
        var child = items.count - 1
        while child > 0 {
            let parent = (child - 1) / 2
            if items[parent].priority <= items[child].priority { break }
            items.swapAt(parent, child)
            child = parent
        }
    }

    mutating func pop() -> (Double, Int)? {
        guard let top = items.first else { return nil }
        let last = items.removeLast()
        if !items.isEmpty {
            items[0] = last
            var parent = 0
            while true {
                let left = 2 * parent + 1, right = left + 1
                var smallest = parent
                if left < items.count, items[left].priority < items[smallest].priority { smallest = left }
                if right < items.count, items[right].priority < items[smallest].priority { smallest = right }
                if smallest == parent { break }
                items.swapAt(parent, smallest)
                parent = smallest
            }
        }
        return (top.priority, top.value)
    }
}
