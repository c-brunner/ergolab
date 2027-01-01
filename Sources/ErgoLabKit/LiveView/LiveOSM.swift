// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

// OpenStreetMap land cover for the live view: the query for the Overpass service, the reading of its answer, and a coarse
// grid ("what is on the ground here: forest, meadow, water, ...") that the ground colours and the plant rules look up.

public enum LandClass: UInt8, Sendable, CaseIterable {
    case unknown = 0, farmland, meadow, urban, scrub, forest, scree, rock, glacier, water

    /// When two areas overlap the one with the higher priority wins (water over everything).
    public var priority: Int {
        switch self {
        case .unknown: return 0
        case .farmland: return 1
        case .meadow: return 2
        case .urban: return 3
        case .scrub: return 4
        case .forest: return 5
        case .scree: return 6
        case .rock: return 7
        case .glacier: return 8
        case .water: return 9
        }
    }

    /// Whether trees can grow there.
    public var allowsTrees: Bool {
        switch self {
        case .unknown, .forest: return true
        default: return false
        }
    }

    /// Whether grass tufts and flowers can grow there.
    public var allowsGrass: Bool {
        switch self {
        case .unknown, .farmland, .meadow, .scrub, .forest: return true
        default: return false
        }
    }
}

/// What grows in a field that is drawn in rows.
public enum CropKind: Sendable, Equatable {
    case vineyard, orchard
}

/// A closed area in local metres (x east, y north).
public struct OSMPolygon: Sendable, Equatable {
    public var landClass: LandClass
    public var ring: [SIMD2<Double>]
    /// The inner rings of a multipolygon (an island in a lake, a clearing in a forest): nothing of this class lies inside them.
    public var holes: [[SIMD2<Double>]]
    /// A vineyard or an orchard (both are farmland for the ground colour; the live view also draws their rows).
    public var crop: CropKind?
    public init(landClass: LandClass, ring: [SIMD2<Double>], holes: [[SIMD2<Double>]] = [], crop: CropKind? = nil) {
        self.landClass = landClass
        self.ring = ring
        self.holes = holes
        self.crop = crop
    }

    /// Whether the point lies inside the outline and outside the holes.
    public func contains(_ point: SIMD2<Double>) -> Bool {
        guard PolygonTriangulator.contains(ring, point) else { return false }
        return !holes.contains { PolygonTriangulator.contains($0, point) }
    }
}

public struct OSMWaterway: Sendable, Equatable {
    public var width: Double
    public var points: [SIMD2<Double>]
    /// Runs in a pipe or under a cover (`tunnel`, `covered`): not to be seen.
    public var isCovered: Bool
    public init(width: Double, points: [SIMD2<Double>], isCovered: Bool = false) {
        self.width = width
        self.points = points
        self.isCovered = isCovered
    }
}

/// A road or path with a mapped surface (only what the live view can show: paved or unpaved).
public struct OSMRoad: Sendable, Equatable {
    public var surface: RoadSurface
    public var points: [SIMD2<Double>]
    public init(surface: RoadSurface, points: [SIMD2<Double>]) {
        self.surface = surface
        self.points = points
    }
}

/// A tree that the map knows (`natural=tree`, or a point on a `natural=tree_row`).
public struct OSMTree: Sendable, Equatable {
    public var position: SIMD2<Double>
    /// `leaf_type` of the tag: `true` needle-leaved, `false` broad-leaved, `nil` not mapped.
    public var needleLeaved: Bool?
    public var height: Double?
    public init(position: SIMD2<Double>, needleLeaved: Bool? = nil, height: Double? = nil) {
        self.position = position
        self.needleLeaved = needleLeaved
        self.height = height
    }
}

/// The kinds of street that are drawn (the ride's own road is not one of them: it comes from the course).
public enum StreetKind: Sendable, Equatable {
    case motorway, primary, secondary, minor, service, track, path

    public static func kind(highway: String) -> StreetKind? {
        switch highway {
        case "motorway", "motorway_link", "trunk", "trunk_link": return .motorway
        case "primary", "primary_link": return .primary
        case "secondary", "secondary_link", "tertiary", "tertiary_link": return .secondary
        case "residential", "unclassified", "living_street", "road", "pedestrian": return .minor
        case "service": return .service
        case "track": return .track
        case "footway", "path", "cycleway", "bridleway": return .path
        default: return nil
        }
    }

    /// Width of the carriageway in metres.
    public var width: Double {
        switch self {
        case .motorway: return 10
        case .primary: return 8
        case .secondary: return 7
        case .minor: return 5.5
        case .service: return 3.5
        case .track: return 3
        case .path: return 1.6
        }
    }
}

/// A street, track or path from the map.
public struct OSMStreet: Sendable, Equatable {
    public var kind: StreetKind
    public var surface: RoadSurface?
    public var points: [SIMD2<Double>]
    /// A closed way tagged `junction=roundabout` (or `circular`).
    public var isRoundabout: Bool
    /// The pavements beside the street, from its `sidewalk` tags.
    public var sidewalks: SidewalkSides
    /// A main road has a centre line unless the map says that there are no lane markings or only one lane.
    public var hasCentreLine: Bool
    public init(kind: StreetKind, surface: RoadSurface? = nil, points: [SIMD2<Double>], isRoundabout: Bool = false, sidewalks: SidewalkSides = .none,
                hasCentreLine: Bool = true) {
        self.kind = kind
        self.surface = surface
        self.points = points
        self.isRoundabout = isRoundabout
        self.sidewalks = sidewalks
        self.hasCentreLine = hasCentreLine
    }

    static func hasCentreLine(tags: [String: String]) -> Bool {
        if tags["lane_markings"] == "no" { return false }
        if let lanes = tags["lanes"].flatMap({ Int($0) }) { return lanes > 1 }
        // (A motorway without a number of lanes has two in each direction.)
        return tags["oneway"] != "yes" || ["motorway", "trunk"].contains(tags["highway"])
    }
}

/// A railway line or a platform (a station's platform edge) from the map.
public struct OSMRailway: Sendable, Equatable {
    public var isPlatform: Bool
    public var points: [SIMD2<Double>]
    /// `bridge` or `tunnel` is mapped on the way: a bridge is drawn as a level deck with the track on it, a tunnel as two portals (nothing
    /// in between, the track is under the hill).
    public var isBridge: Bool
    public var isTunnel: Bool
    public init(isPlatform: Bool, points: [SIMD2<Double>], isBridge: Bool = false, isTunnel: Bool = false) {
        self.isPlatform = isPlatform
        self.points = points
        self.isBridge = isBridge
        self.isTunnel = isTunnel
    }
}

/// What a barrier is made of (`barrier=fence`, `hedge`, `wall`).
public enum BarrierKind: Sendable, Equatable {
    case fence, hedge, wall

    public static func kind(barrier: String) -> BarrierKind? {
        switch barrier {
        case "fence", "guard_rail", "railing": return .fence
        case "hedge": return .hedge
        case "wall", "retaining_wall", "city_wall": return .wall
        default: return nil
        }
    }
}

/// A fence, hedge or wall from the map: a line of points.
public struct OSMBarrier: Sendable, Equatable {
    public var kind: BarrierKind
    public var points: [SIMD2<Double>]
    /// `height` of the tag in metres, when it is mapped.
    public var height: Double?
    public init(kind: BarrierKind, points: [SIMD2<Double>], height: Double? = nil) {
        self.kind = kind
        self.points = points
        self.height = height
    }
}

/// The traffic signs the live view draws.
public enum SignKind: Sendable, Equatable {
    /// A speed limit in km/h (a white disc with a red ring).
    case speedLimit(Int)
    /// A stop sign (`highway=stop`).
    case stop
    /// A give-way sign (`highway=give_way`).
    case giveWay
    /// A priority road sign (`traffic_sign=priority_road` or `DE:306`): a yellow diamond with a white border.
    case priorityRoad
    /// A town name sign (`traffic_sign=city_limit`, `DE:310` or `DE:311`): a yellow board.
    case cityLimit
}

/// A traffic sign from the map (a node).
public struct OSMSign: Sendable, Equatable {
    public var position: SIMD2<Double>
    public var kind: SignKind
    /// The name on a town sign.
    public var name: String?
    /// A town sign as in Germany (yellow); others are white with a blue edge, as in Austria.
    public var isYellow: Bool
    public init(position: SIMD2<Double>, kind: SignKind, name: String? = nil, isYellow: Bool = false) {
        self.position = position
        self.kind = kind
        self.name = name
        self.isYellow = isYellow
    }
}

/// What hangs on poles: a high-voltage line (`power=line`), a minor line (`power=minor_line`) or a cable car, chair or drag lift (`aerialway`).
public enum WireKind: Sendable, Equatable {
    case powerHigh, powerLow, lift
}

/// A line of poles with cables between them (the points of the way are the poles).
public struct OSMWire: Sendable, Equatable {
    public var kind: WireKind
    public var points: [SIMD2<Double>]
    /// What hangs on the cable of a lift: closed cabins (cable car, gondola), open chairs (chair lift) or nothing (drag lifts).
    public var carrier: LiftCarrier
    public init(kind: WireKind, points: [SIMD2<Double>], carrier: LiftCarrier = .none) {
        self.kind = kind
        self.points = points
        self.carrier = carrier
    }
}

public enum LiftCarrier: Sendable, Equatable {
    case none, cabin, chair

    /// From the `aerialway` tag.
    static func kind(aerialway: String) -> LiftCarrier {
        switch aerialway {
        case "cable_car", "gondola", "mixed_lift": return .cabin
        case "chair_lift": return .chair
        default: return .none
        }
    }
}

/// A cliff edge (`natural=cliff`): the drop is on the right-hand side of the direction of the way.
public struct OSMCliff: Sendable, Equatable {
    public var points: [SIMD2<Double>]
    public init(points: [SIMD2<Double>]) { self.points = points }
}

/// A single big rock or stone (`natural=rock` or `stone` on a node).
public struct OSMBoulder: Sendable, Equatable {
    public var position: SIMD2<Double>
    public init(position: SIMD2<Double>) { self.position = position }
}

/// Street furniture from the map (nodes).
public enum FurnitureKind: Sendable, Equatable {
    case lamp, bench, busStop, trafficSignal, picnicTable, shelter, fountain, bollard, gate, guidepost, infoBoard, wasteBasket, bikeRack
}

public struct OSMFurniture: Sendable, Equatable {
    public var position: SIMD2<Double>
    public var kind: FurnitureKind
    /// What a guidepost says, where the map knows it.
    public var plates: [GuidePlate]
    public init(position: SIMD2<Double>, kind: FurnitureKind, plates: [GuidePlate] = []) {
        self.position = position
        self.kind = kind
        self.plates = plates
    }
}

/// Single objects that stand out in the landscape.
public enum LandmarkKind: Sendable, Equatable {
    /// A wayside cross or summit cross, a small wayside shrine, a radio or lookout tower or mast, a chimney, a water tower, a wind turbine,
    /// a lighthouse, a windmill.
    case cross, shrine, tower, chimney, waterTower, windTurbine, lighthouse, windmill
}

public struct OSMLandmark: Sendable, Equatable {
    public var position: SIMD2<Double>
    public var kind: LandmarkKind
    /// `height` of the tag in metres, when it is mapped.
    public var height: Double?
    public init(position: SIMD2<Double>, kind: LandmarkKind, height: Double? = nil) {
        self.position = position
        self.kind = kind
        self.height = height
    }
}

public struct OSMData: Sendable, Equatable {
    public var polygons: [OSMPolygon] = []
    public var waterways: [OSMWaterway] = []
    public var roads: [OSMRoad] = []
    /// Every street, track and path as a way the route can follow (`RouteSurfaces`), also those without a mapped surface.
    public var rideWays: [RideWay] = []
    public var buildings: [OSMBuilding] = []
    public var trees: [OSMTree] = []
    public var streets: [OSMStreet] = []
    public var railways: [OSMRailway] = []
    public var bridges: [OSMBridge] = []
    public var tunnels: [OSMTunnel] = []
    public var barriers: [OSMBarrier] = []
    public var signs: [OSMSign] = []
    public var wires: [OSMWire] = []
    public var cliffs: [OSMCliff] = []
    public var boulders: [OSMBoulder] = []
    public var furniture: [OSMFurniture] = []
    public var landmarks: [OSMLandmark] = []
    public var piers: [OSMPier] = []
    public var destinations: [OSMDestination] = []
    /// Lanes with arrows (`turn:lanes`).
    public var turnLanes: [OSMTurnLanes] = []
    /// Only read from the answer to `stairQuery` (the land window brings some of them too, those with a surface).
    public var stairs: [OSMStairs] = []
    public init() {}
}

public enum OverpassQuery {
    /// The query for one window: land cover areas and waterways that touch the box (the light part, a few MB for 4 km). With `withBuildings`
    /// the details along `corridor` are added to the same answer (see `detailQuery`); the live view asks for them separately, in short pieces,
    /// because a town makes the combined answer so large that it takes minutes to read.
    public static func query(south: Double, west: Double, north: Double, east: Double, corridor: [GeoPoint] = [],
                             buildingRadius: Double = 250, withBuildings: Bool = true) -> String {
        let box = String(format: "%.5f,%.5f,%.5f,%.5f", south, west, north, east)
        let details = withBuildings ? detailLines(box: box, corridor: corridor, buildingRadius: buildingRadius) : ""
        return """
        [out:json][timeout:90];
        (
          way["natural"~"^(water|wood|scrub|heath|scree|bare_rock|grassland|glacier)$"](\(box));
          way["landuse"~"^(forest|meadow|grass|farmland|orchard|vineyard|residential|reservoir|village_green)$"](\(box));
          way["waterway"~"^(river|stream|canal)$"](\(box));
          way["highway"]["surface"](\(box));
        \(details)  relation["natural"~"^(water|wood|glacier)$"](\(box));
          relation["landuse"~"^(forest|meadow|reservoir)$"](\(box));
        );
        out geom;
        """
    }

    /// The query for the details along a short piece of the route: buildings within `buildingRadius` metres, single trees, tree rows, streets,
    /// railways and platforms within 50 m more, and the built-up and open areas (retail, industrial, parking, parks ...) that touch that strip.
    public static func detailQuery(corridor: [GeoPoint], buildingRadius: Double = 250) -> String {
        guard !corridor.isEmpty else { return "[out:json];out;" }
        return """
        [out:json][timeout:60];
        (
        \(detailLines(box: "", corridor: corridor, buildingRadius: buildingRadius)));
        out geom;
        """
    }

    /// The query for the other roads in the distance: every road of the usual classes (not footways, paths and service roads, which the detail
    /// pieces bring for the first 300 m) within `radius` metres of a stretch of the route.
    public static func roadQuery(corridor: [GeoPoint], radius: Double = 1500) -> String {
        guard !corridor.isEmpty else { return "[out:json];out;" }
        let points = corridor.map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }.joined(separator: ",")
        return """
        [out:json][timeout:60];
        (
          way["highway"~"^(motorway|motorway_link|trunk|trunk_link|primary|primary_link|secondary|secondary_link|tertiary|tertiary_link|residential|unclassified|living_street|road|track)$"](around:\(Int(radius)),\(points));
        );
        out geom;
        """
    }

    /// The stairs near a stretch of the route (a question of their own, so that the details on the disk stay valid).
    public static func stairQuery(corridor: [GeoPoint], radius: Double = OSMStairWindows.reach) -> String {
        guard !corridor.isEmpty else { return "[out:json];out;" }
        let points = corridor.map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }.joined(separator: ",")
        return """
        [out:json][timeout:60];
        way["highway"="steps"](around:\(Int(radius)),\(points));
        out geom;
        """
    }

    /// The lines of the detail part. With a corridor they use `around`, else (a test or a whole box) the box.
    static func detailLines(box: String, corridor: [GeoPoint], buildingRadius: Double) -> String {
        var buildingArea = box
        var area = box
        // Signs, fences and hedges only matter near the road (and a town has very many of them).
        var signArea = box
        // Lifts are seen from far away.
        var liftArea = box
        if !corridor.isEmpty {
            let points = corridor.map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }.joined(separator: ",")
            buildingArea = "around:\(Int(buildingRadius)),\(points)"
            area = "around:\(Int(buildingRadius) + 50),\(points)"
            signArea = "around:60,\(points)"
            liftArea = "around:900,\(points)"
        }
        return """
          way["building"](\(buildingArea));
          node["natural"="tree"](\(area));
          way["natural"="tree_row"](\(area));
          way["highway"~"^(motorway|motorway_link|trunk|trunk_link|primary|primary_link|secondary|secondary_link|tertiary|tertiary_link|residential|unclassified|living_street|road|pedestrian|service|track|footway|path|cycleway|bridleway)$"](\(area));
          way["railway"~"^(rail|light_rail|tram|narrow_gauge|subway|platform)$"](\(area));
          way["landuse"~"^(commercial|retail|industrial|railway|construction|garages|brownfield|education|institutional|civic_admin|religious|cemetery|recreation_ground|allotments)$"](\(area));
          way["amenity"~"^(parking|school|kindergarten|hospital|university|college|marketplace)$"](\(area));
          way["leisure"~"^(park|garden|playground|pitch|sports_centre|stadium|golf_course)$"](\(area));
          node["traffic_sign"](\(signArea));
          node["highway"~"^(stop|give_way)$"](\(signArea));
          way["barrier"~"^(fence|guard_rail|railing|hedge|wall|retaining_wall|city_wall)$"](\(signArea));
          node["natural"~"^(rock|stone)$"](\(signArea));
          node["highway"~"^(street_lamp|bus_stop|traffic_signals)$"](\(signArea));
          node["amenity"~"^(bench|shelter|fountain|drinking_water|waste_basket|bicycle_parking)$"](\(signArea));
          node["leisure"="picnic_table"](\(signArea));
          node["barrier"~"^(bollard|gate|lift_gate|swing_gate)$"](\(signArea));
          node["tourism"="information"]["information"~"^(guidepost|board|map)$"](\(signArea));
          node["historic"~"^(wayside_cross|wayside_shrine)$"](\(signArea));
          node["man_made"~"^(cross|summit_cross)$"](\(signArea));
          node["man_made"~"^(tower|mast|communications_tower|chimney|water_tower|lighthouse|windmill)$"](\(liftArea));
          node["power"="generator"]["generator:source"="wind"](\(liftArea));
          way["landuse"~"^(orchard|vineyard)$"](\(area));
          way["natural"="cliff"](\(area));
          way["man_made"="pier"](\(area));
          way["power"~"^(line|minor_line)$"](\(area));
          way["aerialway"~"^(cable_car|gondola|chair_lift|mixed_lift|drag_lift|t-bar|j-bar|platter|magic_carpet)$"](\(liftArea));

        """
    }
}

public enum OverpassParser {
    /// Reads the JSON answer of Overpass (`out geom`). `nil` if it is not an Overpass answer.
    public static func parse(_ data: Data, frame: LocalFrame) -> OSMData? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]] else { return nil }
        var result = OSMData()
        for element in elements {
            let tags = element["tags"] as? [String: String] ?? [:]
            switch element["type"] as? String {
            case "way":
                let points = readPoints(element["geometry"], frame: frame)
                if let waterway = tags["waterway"] {
                    // (Dams and weirs carry the tag too.)
                    guard points.count >= 2, ["river", "stream", "canal"].contains(waterway) else { continue }
                    // A stream that is dry at times is narrower.
                    let width: Double = waterway == "river" ? 8 : (waterway == "canal" ? 6 : (tags["intermittent"] == "yes" ? 1.2 : 2))
                    result.waterways.append(OSMWaterway(width: width, points: points,
                                                        isCovered: (tags["tunnel"] ?? "no") != "no" || (tags["covered"] ?? "no") != "no"))
                } else if tags["building"] != nil {
                    if let parsed = building(tags: tags, ring: points) { result.buildings.append(parsed) }
                } else if let barrier = tags["barrier"], let kind = BarrierKind.kind(barrier: barrier) {
                    if points.count >= 2 { result.barriers.append(OSMBarrier(kind: kind, points: points, height: number(tags["height"]))) }
                } else if tags["man_made"] == "pier" {
                    if points.count >= 2 { result.piers.append(OSMPier(points: points, width: number(tags["width"]))) }
                } else if let power = tags["power"], power == "line" || power == "minor_line" {
                    if points.count >= 2 { result.wires.append(OSMWire(kind: power == "line" ? .powerHigh : .powerLow, points: points)) }
                } else if tags["aerialway"] != nil, ["cable_car", "gondola", "chair_lift", "mixed_lift", "drag_lift", "t-bar", "j-bar", "platter", "magic_carpet"].contains(tags["aerialway"] ?? "") {
                    if points.count >= 2 { result.wires.append(OSMWire(kind: .lift, points: points, carrier: LiftCarrier.kind(aerialway: tags["aerialway"] ?? ""))) }
                } else if tags["natural"] == "cliff" {
                    if points.count >= 2 { result.cliffs.append(OSMCliff(points: points)) }
                } else if let highway = tags["highway"] {
                    result.destinations += OSMDestination.make(tags: tags, points: points)
                    result.turnLanes += OSMTurnLanes.make(tags: tags, points: points)
                    if let stairs = OSMStairs.make(tags: tags, points: points) { result.stairs.append(stairs) }
                    let surface = tags["surface"].flatMap { roadSurface(for: $0) }
                    if let way = RideWay.make(tags: tags, points: points) { result.rideWays.append(way) }
                    if let surface, points.count >= 2 { result.roads.append(OSMRoad(surface: surface, points: points)) }
                    if let kind = StreetKind.kind(highway: highway), points.count >= 2, let bridge = tags["bridge"], bridge != "no",
                       (tags["tunnel"] ?? "no") == "no" {
                        result.bridges.append(OSMBridge(kind: kind, points: points))
                    }
                    if let kind = StreetKind.kind(highway: highway), points.count >= 2, let tunnel = tags["tunnel"], tunnel == "yes" {
                        result.tunnels.append(OSMTunnel(kind: kind, points: points))
                    }
                    if let kind = StreetKind.kind(highway: highway), points.count >= 2, !isRaised(tags) {
                        result.streets.append(OSMStreet(kind: kind, surface: surface, points: points,
                                                    isRoundabout: tags["junction"] == "roundabout" || tags["junction"] == "circular",
                                                    sidewalks: [.primary, .secondary, .minor].contains(kind) ? SidewalkSides.parse(tags) : .none,
                                                    hasCentreLine: OSMStreet.hasCentreLine(tags: tags)))
                    }
                } else if let railway = tags["railway"] {
                    let isPlatform = railway == "platform"
                    let isBridge = !isPlatform && (tags["bridge"] ?? "no") != "no"
                    let isTunnel = !isPlatform && (tags["tunnel"] ?? "no") != "no"
                    if isPlatform || ["rail", "light_rail", "tram", "narrow_gauge", "subway"].contains(railway), points.count >= 2,
                       isBridge || isTunnel || !isRaised(tags) {
                        result.railways.append(OSMRailway(isPlatform: isPlatform, points: points, isBridge: isBridge, isTunnel: isTunnel))
                    }
                } else if tags["natural"] == "tree_row" {
                    result.trees += trees(alongRow: points, tags: tags)
                } else if let landClass = classify(tags), points.count >= 4, points.first == points.last {
                    let crop: CropKind? = tags["landuse"] == "vineyard" ? .vineyard : (tags["landuse"] == "orchard" ? .orchard : nil)
                    result.polygons.append(OSMPolygon(landClass: landClass, ring: points, crop: crop))
                }
            case "node":
                guard let latitude = element["lat"] as? Double, let longitude = element["lon"] as? Double else { continue }
                if tags["natural"] != "tree" {
                    if tags["natural"] == "rock" || tags["natural"] == "stone" {
                        result.boulders.append(OSMBoulder(position: frame.local(latitude: latitude, longitude: longitude)))
                    } else if let kind = landmarkKind(tags: tags) {
                        result.landmarks.append(OSMLandmark(position: frame.local(latitude: latitude, longitude: longitude), kind: kind,
                                                            height: number(tags["height"])))
                    } else if let kind = furnitureKind(tags: tags) {
                        result.furniture.append(OSMFurniture(position: frame.local(latitude: latitude, longitude: longitude), kind: kind,
                                                             plates: kind == .guidepost ? GuidePlate.plates(tags: tags) : []))
                    } else if let kind = signKind(tags: tags) {
                        result.signs.append(OSMSign(position: frame.local(latitude: latitude, longitude: longitude), kind: kind, name: kind == .cityLimit ? tags["name"] : nil,
                                                    isYellow: (tags["traffic_sign"] ?? "").uppercased().contains("DE:")))
                    }
                    continue
                }
                result.trees.append(OSMTree(position: frame.local(latitude: latitude, longitude: longitude), needleLeaved: needleLeaved(tags),
                                            height: number(tags["height"])))
            case "relation":
                guard let landClass = classify(tags), let members = element["members"] as? [[String: Any]] else { continue }
                var fragments: [[SIMD2<Double>]] = []
                var innerFragments: [[SIMD2<Double>]] = []
                for member in members where (member["type"] as? String) == "way" {
                    let role = member["role"] as? String
                    guard role == "outer" || role == "inner" else { continue }
                    let points = readPoints(member["geometry"], frame: frame)
                    if points.count >= 2 { if role == "outer" { fragments.append(points) } else { innerFragments.append(points) } }
                }
                let holes = joinRings(innerFragments)
                let outers = joinRings(fragments)
                for ring in outers {
                    // A hole belongs to the outline that contains it (the first one, if outlines overlap).
                    let inside = holes.filter { hole in hole.first.map { PolygonTriangulator.contains(ring, $0) } ?? false }
                    result.polygons.append(OSMPolygon(landClass: landClass, ring: ring, holes: inside))
                }
            default:
                continue
            }
        }
        return result
    }

    /// Drops the areas of `classes` that swallow the ride's road: more than `limit` metres of the route lie inside one. A road does not run
    /// through a lake (a bridge over a river is 20 or 50 m), so such an outline is wrong (an unclosed way closed by a straight line, a wrong
    /// ring) and would flood the road, a village or a field. Returns how many were dropped.
    @discardableResult
    public static func dropEngulfing(_ polygons: inout [OSMPolygon], route: LocalRoute, classes: Set<LandClass> = [.water], limit: Double = 120) -> Int {
        guard !route.isEmpty else { return 0 }
        var dropped = 0
        polygons.removeAll { polygon in
            guard classes.contains(polygon.landClass), polygon.ring.count >= 4 else { return false }
            var low = polygon.ring[0], high = polygon.ring[0]
            for point in polygon.ring { low = simd_min(low, point); high = simd_max(high, point) }
            var inside = 0.0
            for i in 0..<route.east.count {
                let point = SIMD2(route.east[i], route.north[i])
                guard point.x >= low.x, point.x <= high.x, point.y >= low.y, point.y <= high.y, polygon.contains(point) else { continue }
                inside += i + 1 < route.east.count ? route.cumulative[i + 1] - route.cumulative[i] : 0
                if inside > limit { dropped += 1; return true }
            }
            return false
        }
        return dropped
    }

    /// The landmark a node stands for.
    static func landmarkKind(tags: [String: String]) -> LandmarkKind? {
        if tags["historic"] == "wayside_cross" || tags["man_made"] == "cross" || tags["man_made"] == "summit_cross" { return .cross }
        if tags["historic"] == "wayside_shrine" { return .shrine }
        if tags["power"] == "generator", tags["generator:source"] == "wind" { return .windTurbine }
        switch tags["man_made"] ?? "" {
        case "tower", "mast", "communications_tower": return .tower
        case "chimney": return .chimney
        case "water_tower": return .waterTower
        case "lighthouse": return .lighthouse
        case "windmill": return .windmill
        default: return nil
        }
    }

    /// The street furniture a node stands for.
    static func furnitureKind(tags: [String: String]) -> FurnitureKind? {
        if tags["highway"] == "street_lamp" { return .lamp }
        if tags["highway"] == "bus_stop" { return .busStop }
        if tags["highway"] == "traffic_signals" { return .trafficSignal }
        if tags["amenity"] == "bench" { return .bench }
        if tags["leisure"] == "picnic_table" { return .picnicTable }
        if tags["tourism"] == "information" {
            if tags["information"] == "guidepost" { return .guidepost }
            if tags["information"] == "board" || tags["information"] == "map" { return .infoBoard }
        }
        if tags["amenity"] == "waste_basket" { return .wasteBasket }
        if tags["amenity"] == "bicycle_parking" { return .bikeRack }
        if tags["barrier"] == "bollard" { return .bollard }
        if let barrier = tags["barrier"], ["gate", "lift_gate", "swing_gate"].contains(barrier) { return .gate }
        if tags["amenity"] == "shelter" { return .shelter }
        if tags["amenity"] == "fountain" || tags["amenity"] == "drinking_water" { return .fountain }
        return nil
    }

    /// The sign a node stands for: a stop or give-way sign, or a speed limit (`traffic_sign` with a `maxspeed`, or a value such as
    /// `DE:274[30]`).
    static func signKind(tags: [String: String]) -> SignKind? {
        if tags["highway"] == "stop" { return .stop }
        if tags["highway"] == "give_way" { return .giveWay }
        guard let sign = tags["traffic_sign"] else { return nil }
        // Whole codes: split at ";" "," and "[", without spaces and the paragraph sign (the Austrian codes are written "AT:53.17a" and "AT:§ 53:17a").
        let tokens = sign.lowercased().replacingOccurrences(of: "§", with: "").split(whereSeparator: { $0 == ";" || $0 == "," || $0 == "[" })
            .map { $0.replacingOccurrences(of: " ", with: "") }
        if tokens.contains(where: { $0 == "priority_road" || $0 == "de:306" }) { return .priorityRoad }
        if tokens.contains(where: { $0 == "city_limit" || $0 == "de:310" || $0 == "de:311" || $0 == "at:53.17a" || $0 == "at:53:17a" }) { return .cityLimit }
        var limit = Int((tags["maxspeed"] ?? "").trimmingCharacters(in: .whitespaces))
        if limit == nil, let open = sign.firstIndex(of: "["), let close = sign.firstIndex(of: "]"), open < close {
            limit = Int(sign[sign.index(after: open)..<close])
        }
        guard let value = limit, (5...130).contains(value), sign.lowercased().contains("maxspeed") || sign.contains("274")
                || tokens.contains(where: { $0 == "at:52.10a" || $0 == "at:52:10a" }) else { return nil }
        return .speedLimit(value)
    }

    /// Bridges and tunnels are not drawn as ribbons on the ground (they would hang on the ground or lie on top of the hill); the route's own
    /// bridges and tunnels are built by `BridgeMesh` and `TunnelMesh`.
    static func isRaised(_ tags: [String: String]) -> Bool {
        if let bridge = tags["bridge"], bridge != "no" { return true }
        if let tunnel = tags["tunnel"], tunnel != "no" { return true }
        if let layer = Int(tags["layer"] ?? ""), layer != 0 { return true }
        return false
    }

    static func needleLeaved(_ tags: [String: String]) -> Bool? {
        switch tags["leaf_type"] {
        case "needleleaved"?: return true
        case "broadleaved"?: return false
        default: return nil
        }
    }

    /// A row of trees: one tree about every 7 m along the line.
    static func trees(alongRow points: [SIMD2<Double>], tags: [String: String], spacing: Double = 7) -> [OSMTree] {
        guard points.count >= 2 else { return [] }
        var out: [OSMTree] = []
        let needle = needleLeaved(tags)
        let height = number(tags["height"])
        var carried = 0.0
        out.append(OSMTree(position: points[0], needleLeaved: needle, height: height))
        for i in 0..<(points.count - 1) {
            let a = points[i], b = points[i + 1]
            let length = hypot(b.x - a.x, b.y - a.y)
            guard length > 1e-6 else { continue }
            var at = spacing - carried
            while at <= length {
                let f = at / length
                out.append(OSMTree(position: a + (b - a) * f, needleLeaved: needle, height: height))
                at += spacing
            }
            carried = length - (at - spacing)
        }
        return out
    }

    static func readPoints(_ geometry: Any?, frame: LocalFrame) -> [SIMD2<Double>] {
        guard let list = geometry as? [[String: Any]] else { return [] }
        var points: [SIMD2<Double>] = []
        points.reserveCapacity(list.count)
        for item in list {
            guard let latitude = item["lat"] as? Double, let longitude = item["lon"] as? Double else { continue }
            points.append(frame.local(latitude: latitude, longitude: longitude))
        }
        return points
    }

    /// Which kind of ground the tags describe, or `nil` for things the live view does not use.
    public static func classify(_ tags: [String: String]) -> LandClass? {
        if tags["natural"] == "water" || tags["landuse"] == "reservoir" { return .water }
        switch tags["natural"] ?? "" {
        case "wood": return .forest
        case "scrub", "heath": return .scrub
        case "scree": return .scree
        case "bare_rock": return .rock
        case "grassland": return .meadow
        case "glacier": return .glacier
        default: break
        }
        switch tags["landuse"] ?? "" {
        case "forest": return .forest
        case "meadow", "grass", "village_green": return .meadow
        case "farmland", "orchard", "vineyard": return .farmland
        case "residential", "commercial", "retail", "industrial", "railway", "construction", "garages", "brownfield", "education",
             "institutional", "civic_admin", "religious": return .urban
        case "cemetery", "recreation_ground": return .meadow
        case "allotments": return .farmland
        default: break
        }
        switch tags["amenity"] ?? "" {
        case "parking", "school", "kindergarten", "hospital", "university", "college", "marketplace": return .urban
        default: break
        }
        switch tags["leisure"] ?? "" {
        case "park", "garden", "playground", "pitch", "sports_centre", "stadium", "golf_course": return .meadow
        default: return nil
        }
    }

    /// The live view shows two road kinds. Paved and hard surfaces count as asphalt, loose and natural ones as gravel.
    public static func roadSurface(for tag: String) -> RoadSurface? {
        switch tag {
        case "asphalt", "paved", "concrete", "concrete:plates", "concrete:lanes", "paving_stones", "sett", "cobblestone", "metal", "chipseal":
            return .asphalt
        case "unpaved", "gravel", "fine_gravel", "compacted", "dirt", "ground", "earth", "mud", "sand", "grass", "pebblestone", "rock":
            return .gravel
        default:
            return nil
        }
    }

    /// Joins open pieces that share end points into closed rings (the outline of a lake or forest is often cut into several
    /// ways). Pieces that do not close are dropped.
    public static func joinRings(_ fragments: [[SIMD2<Double>]]) -> [[SIMD2<Double>]] {
        var rings: [[SIMD2<Double>]] = []
        var open: [[SIMD2<Double>]] = []
        for fragment in fragments {
            if fragment.count >= 4, fragment.first == fragment.last { rings.append(fragment) } else { open.append(fragment) }
        }
        while var current = open.popLast() {
            var progressed = true
            while progressed, current.first != current.last {
                progressed = false
                guard let end = current.last else { break }
                if let index = open.firstIndex(where: { $0.first == end || $0.last == end }) {
                    var next = open.remove(at: index)
                    if next.first != end { next.reverse() }
                    current += next.dropFirst()
                    progressed = true
                }
            }
            if current.count >= 4, current.first == current.last { rings.append(current) }
        }
        return rings
    }
}

/// A grid over the whole course that says what is on the ground. Cells nobody has painted are `unknown`; the ground
/// colours and plant rules then use their altitude and slope rules alone.
public struct LandCoverMap: Sendable {
    public let minEast: Double
    public let minNorth: Double
    public let cell: Double
    public let columns: Int
    public let rows: Int
    public private(set) var cells: [UInt8]
    /// Cells of water that the outline of a lake runs through: which of their 8 x 8 parts are inside (bit `row * 8 + column`). Without this a lake
    /// spilled over its shore by up to half a cell.
    private var shores: [Int: UInt64] = [:]
    /// Trees that the map knows (from every window painted so far, each once).
    public private(set) var trees: [OSMTree] = []
    private var treeKeys: Set<Int64> = []
    /// Bridges that the map knows (from every window painted so far, each once).
    public private(set) var bridges: [OSMBridge] = []
    private var bridgeKeys: Set<Int64> = []
    /// Tunnels that the map knows (from every window painted so far, each once).
    public private(set) var tunnels: [OSMTunnel] = []
    private var tunnelKeys: Set<Int64> = []
    /// Streets with pavements that the map knows (each once): the ride's road gets a pavement where it follows one of them.
    public private(set) var sidewalkStreets: [OSMStreet] = []
    private var sidewalkKeys: Set<Int64> = []
    /// Lanes with arrows (each once).
    public private(set) var turnLanes: [OSMTurnLanes] = []
    /// Boxes that the map has been asked about: an unpainted cell in one of them is known to hold nothing the live view draws as
    /// land cover (ordinary open ground, a garden), so no trees are guessed there.
    public private(set) var surveyed: [SurveyBox] = []

    public struct SurveyBox: Sendable, Equatable {
        public var minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double
        public init(minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double) {
            self.minEast = minEast; self.minNorth = minNorth; self.maxEast = maxEast; self.maxNorth = maxNorth
        }
    }

    public mutating func markSurveyed(minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double) {
        surveyed.append(SurveyBox(minEast: minEast, minNorth: minNorth, maxEast: maxEast, maxNorth: maxNorth))
    }

    public func isSurveyed(east: Double, north: Double) -> Bool {
        surveyed.contains { east >= $0.minEast && east <= $0.maxEast && north >= $0.minNorth && north <= $0.maxNorth }
    }

    /// Whether a tree may be guessed here (from altitude and slope): in a forest, or on ground that the map has not been asked about.
    /// Where the map was asked and has no forest, trees come only from the map's own trees.
    public func allowsGuessedTrees(east: Double, north: Double) -> Bool {
        switch landClass(east: east, north: north) {
        case .forest: return true
        case .unknown: return !isSurveyed(east: east, north: north)
        default: return false
        }
    }

    /// A map over a box in local metres. The cell size grows if the box would need more than about 8 million cells.
    public init(minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double, cell: Double = 20) {
        let width = max(maxEast - minEast, 1), height = max(maxNorth - minNorth, 1)
        var size = max(cell, 1)
        while (width / size) * (height / size) > 8_000_000 { size *= 1.5 }
        self.minEast = minEast
        self.minNorth = minNorth
        self.cell = size
        columns = Int((width / size).rounded(.up)) + 1
        rows = Int((height / size).rounded(.up)) + 1
        cells = [UInt8](repeating: 0, count: columns * rows)
    }

    public func landClass(east: Double, north: Double) -> LandClass {
        let i = Int(floor((east - minEast) / cell)), j = Int(floor((north - minNorth) / cell))
        guard i >= 0, j >= 0, i < columns, j < rows else { return .unknown }
        let index = j * columns + i, result = LandClass(rawValue: cells[index]) ?? .unknown
        guard result == .water, let parts = shores[index] else { return result }
        let x = min(Int(((east - minEast) / cell - Double(i)) * 8), 7), y = min(Int(((north - minNorth) / cell - Double(j)) * 8), 7)
        return parts >> UInt64(y * 8 + x) & 1 == 1 ? .water : .unknown
    }

    public mutating func paint(_ data: OSMData) {
        for polygon in data.polygons { paint(polygon) }
        for tree in data.trees {
            let key = Int64(tree.position.x * 20) &* 1_000_003 &+ Int64(tree.position.y * 20)
            if treeKeys.insert(key).inserted { trees.append(tree) }
        }
        for bridge in data.bridges {
            guard let first = bridge.points.first else { continue }
            let key = Int64(first.x * 10) &* 1_000_003 &+ Int64(first.y * 10) &+ Int64(bridge.points.count)
            if bridgeKeys.insert(key).inserted { bridges.append(bridge) }
        }
        for street in data.streets where street.sidewalks.any {
            guard let first = street.points.first else { continue }
            let key = Int64(first.x * 10) &* 1_000_003 &+ Int64(first.y * 10) &+ Int64(street.points.count)
            if sidewalkKeys.insert(key).inserted { sidewalkStreets.append(street) }
        }
        for lanes in data.turnLanes where !turnLanes.contains(lanes) { turnLanes.append(lanes) }
        for tunnel in data.tunnels {
            guard let first = tunnel.points.first else { continue }
            let key = Int64(first.x * 10) &* 1_000_003 &+ Int64(first.y * 10) &+ Int64(tunnel.points.count)
            if tunnelKeys.insert(key).inserted { tunnels.append(tunnel) }
        }
        // Houses stand on cleared ground: no trees or grass tufts through their walls.
        for building in data.buildings where building.ring.count >= 4 {
            let count = Double(building.ring.count - 1)
            let east = building.ring.dropLast().reduce(0) { $0 + $1.x } / count
            let north = building.ring.dropLast().reduce(0) { $0 + $1.y } / count
            let area = abs(PolygonTriangulator.signedArea(Array(building.ring.dropLast())))
            paintDisc(east: east, north: north, radius: area.squareRoot() / 2 + 6, landClass: .urban, overwriteUpTo: LandClass.forest.priority)
            // Ground under the house is never lake colour: a 20 m cell whose middle falls in the water polygon but that holds a house at the
            // shore made the house look as if it stood in the lake (the water surface itself is cut around houses, `WaterMesh`).
            paintDisc(east: east, north: north, radius: area.squareRoot() / 2, landClass: .urban, overwriteUpTo: LandClass.water.priority)
        }
    }

    /// Paints the cells near a point; cells that already hold a class of higher priority than `overwriteUpTo` stay.
    public mutating func paintDisc(east: Double, north: Double, radius: Double, landClass: LandClass, overwriteUpTo: Int) {
        let firstColumn = max(Int(floor((east - radius - minEast) / cell)), 0)
        let lastColumn = min(Int(floor((east + radius - minEast) / cell)), columns - 1)
        let firstRow = max(Int(floor((north - radius - minNorth) / cell)), 0)
        let lastRow = min(Int(floor((north + radius - minNorth) / cell)), rows - 1)
        guard firstColumn <= lastColumn, firstRow <= lastRow else { return }
        for row in firstRow...lastRow {
            for column in firstColumn...lastColumn {
                let centreEast = minEast + (Double(column) + 0.5) * cell, centreNorth = minNorth + (Double(row) + 0.5) * cell
                guard hypot(centreEast - east, centreNorth - north) <= radius + cell * 0.5 else { continue }
                let index = row * columns + column
                if (LandClass(rawValue: cells[index])?.priority ?? 0) <= overwriteUpTo { cells[index] = landClass.rawValue }
            }
        }
    }

    /// Takes `landClass` off the cells within `radius` metres of a line (those cells become unknown: the ground there is guessed from
    /// altitude and slope again). Roads must not lie on ice or water-coloured ground.
    public mutating func clear(_ landClass: LandClass, near points: [SIMD2<Double>], radius: Double) {
        guard let first = points.first else { return }
        clear(landClass, around: first, radius: radius)
        for index in 1..<max(points.count, 1) {
            let a = points[index - 1], b = points[index]
            let length = hypot(b.x - a.x, b.y - a.y)
            let steps = Int((length / (cell * 0.5)).rounded(.up))
            guard steps > 0 else { continue }
            for step in 1...steps {
                let t = Double(step) / Double(steps)
                clear(landClass, around: a + (b - a) * t, radius: radius)
            }
        }
    }

    /// The same along the ride route.
    public mutating func clear(_ landClass: LandClass, alongRoute route: LocalRoute, radius: Double) {
        var d = 0.0
        while d <= route.totalMeters {
            clear(landClass, around: route.point(at: d), radius: radius)
            d += cell * 0.5
        }
    }

    private mutating func clear(_ landClass: LandClass, around centre: SIMD2<Double>, radius: Double) {
        let firstColumn = max(Int(floor((centre.x - radius - minEast) / cell)), 0)
        let lastColumn = min(Int(floor((centre.x + radius - minEast) / cell)), columns - 1)
        let firstRow = max(Int(floor((centre.y - radius - minNorth) / cell)), 0)
        let lastRow = min(Int(floor((centre.y + radius - minNorth) / cell)), rows - 1)
        guard firstColumn <= lastColumn, firstRow <= lastRow else { return }
        for row in firstRow...lastRow {
            for column in firstColumn...lastColumn {
                let index = row * columns + column
                if cells[index] == landClass.rawValue { cells[index] = LandClass.unknown.rawValue }
            }
        }
    }

    /// Fills the cells whose centre lies inside the polygon; an existing class with a higher priority stays.
    public mutating func paint(_ polygon: OSMPolygon) {
        let ring = polygon.ring
        guard ring.count >= 4 else { return }
        var minY = Double.infinity, maxY = -Double.infinity
        for p in ring { minY = min(minY, p.y); maxY = max(maxY, p.y) }
        // Cells of a shore keep which of their parts are inside (not those that another water area has filled already).
        let edge: Set<Int> = polygon.landClass == .water ? borderCells(polygon).filter { cells[$0] != LandClass.water.rawValue || shores[$0] != nil } : []
        defer { if !edge.isEmpty { refine(edge, polygon) } }
        let firstRow = max(Int(((minY - minNorth) / cell - 0.5).rounded(.up)), 0)
        let lastRow = min(Int(((maxY - minNorth) / cell - 0.5).rounded(.down)), rows - 1)
        guard firstRow <= lastRow else { return }
        var crossings = [[Double]](repeating: [], count: lastRow - firstRow + 1)
        for index in 0..<(ring.count - 1) {
            let a = ring[index], b = ring[index + 1]
            guard a.y != b.y else { continue }
            let low = min(a.y, b.y), high = max(a.y, b.y)
            let startRow = max(Int(((low - minNorth) / cell - 0.5).rounded(.up)), firstRow)
            let endRow = min(Int(((high - minNorth) / cell - 0.5).rounded(.up)) - 1, lastRow)
            guard startRow <= endRow else { continue }
            for row in startRow...endRow {
                let y = minNorth + (Double(row) + 0.5) * cell
                crossings[row - firstRow].append(a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x))
            }
        }
        let value = polygon.landClass.rawValue
        let priority = polygon.landClass.priority
        // The holes are cut out of the filled spans by their own crossings (even-odd over all rings together).
        for hole in polygon.holes where hole.count >= 4 {
            for index in 0..<(hole.count - 1) {
                let a = hole[index], b = hole[index + 1]
                guard a.y != b.y else { continue }
                let low = min(a.y, b.y), high = max(a.y, b.y)
                let startRow = max(Int(((low - minNorth) / cell - 0.5).rounded(.up)), firstRow)
                let endRow = min(Int(((high - minNorth) / cell - 0.5).rounded(.up)) - 1, lastRow)
                guard startRow <= endRow else { continue }
                for row in startRow...endRow {
                    let y = minNorth + (Double(row) + 0.5) * cell
                    crossings[row - firstRow].append(a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x))
                }
            }
        }
        for row in firstRow...lastRow {
            let xs = crossings[row - firstRow].sorted()
            var k = 0
            while k + 1 < xs.count {
                let firstColumn = max(Int(((xs[k] - minEast) / cell - 0.5).rounded(.up)), 0)
                let lastColumn = min(Int(((xs[k + 1] - minEast) / cell - 0.5).rounded(.up)) - 1, columns - 1)
                if firstColumn <= lastColumn {
                    for column in firstColumn...lastColumn {
                        let index = row * columns + column
                        if (LandClass(rawValue: cells[index])?.priority ?? 0) <= priority { cells[index] = value }
                    }
                }
                k += 2
            }
        }
    }

    /// The cells that the outlines of an area run through.
    private func borderCells(_ polygon: OSMPolygon) -> Set<Int> {
        var result: Set<Int> = []
        for ring in [polygon.ring] + polygon.holes {
            for (a, b) in zip(ring, ring.dropFirst()) {
                let steps = max(Int((simd_distance(a, b) / (cell / 8)).rounded(.up)), 1)
                for k in 0...steps {
                    let p = a + (b - a) * (Double(k) / Double(steps)), i = Int(floor((p.x - minEast) / cell)), j = Int(floor((p.y - minNorth) / cell))
                    if i >= 0, j >= 0, i < columns, j < rows { result.insert(j * columns + i) }
                }
            }
        }
        return result
    }

    private mutating func refine(_ edge: Set<Int>, _ polygon: OSMPolygon) {
        let part = cell / 8
        // Where the outlines cross the lines through the middle of each row of parts (even-odd over all rings together).
        let wanted = Set(edge.map { $0 / columns })
        var crossings: [Int: [Double]] = [:]
        for ring in [polygon.ring] + polygon.holes {
            for (a, b) in zip(ring, ring.dropFirst()) where a.y != b.y {
                let low = min(a.y, b.y), high = max(a.y, b.y)
                let first = max(Int(((low - minNorth) / part - 0.5).rounded(.up)), 0), last = min(Int(((high - minNorth) / part - 0.5).rounded(.up)) - 1, rows * 8 - 1)
                guard first <= last else { continue }
                for line in first...last where wanted.contains(line / 8) {
                    crossings[line, default: []].append(a.x + (minNorth + (Double(line) + 0.5) * part - a.y) / (b.y - a.y) * (b.x - a.x))
                }
            }
        }
        for index in edge where cells[index] == LandClass.water.rawValue {
            var parts = shores[index] ?? 0
            for y in 0..<8 {
                guard let xs = crossings[index / columns * 8 + y] else { continue }
                for x in 0..<8 {
                    let east = minEast + (Double(index % columns) + (Double(x) + 0.5) / 8) * cell
                    if xs.count(where: { $0 < east }) % 2 == 1 { parts |= 1 << UInt64(y * 8 + x) }
                }
            }
            shores[index] = parts
        }
    }
}

/// The course is fetched from OpenStreetMap in windows of a few kilometres along the route, ahead of the rider.
public enum OSMWindows {
    public static let length = 4000.0

    public static func count(route: LocalRoute) -> Int {
        max(Int((route.totalMeters / length).rounded(.up)), 1)
    }

    public static func index(atDistance meters: Double, route: LocalRoute) -> Int {
        min(max(Int(meters / length), 0), count(route: route) - 1)
    }

    /// The windows that a stretch of the route touches.
    public static func indices(route: LocalRoute, from start: Double, to end: Double) -> [Int] {
        guard !route.isEmpty else { return [] }
        let first = index(atDistance: start, route: route), last = index(atDistance: end, route: route)
        return first <= last ? Array(first...last) : []
    }

    /// The box of a window in local metres: the route part plus `padding` on every side.
    public static func bounds(route: LocalRoute, index: Int, padding: Double = 1500) -> (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double) {
        let start = Double(index) * length
        let end = min(start + length, route.totalMeters)
        var minEast = Double.infinity, minNorth = Double.infinity, maxEast = -Double.infinity, maxNorth = -Double.infinity
        var d = start
        while true {
            let p = route.point(at: d)
            minEast = min(minEast, p.x); maxEast = max(maxEast, p.x)
            minNorth = min(minNorth, p.y); maxNorth = max(maxNorth, p.y)
            if d >= end { break }
            d = min(d + 100, end)
        }
        return (minEast - padding, minNorth - padding, maxEast + padding, maxNorth + padding)
    }

    /// Points along the part of the route in a window (about every `spacing` metres, both ends included), as latitude and longitude.
    public static func corridor(route: LocalRoute, index: Int, frame: LocalFrame, spacing: Double = 150) -> [GeoPoint] {
        let start = Double(index) * length
        let end = min(start + length, route.totalMeters)
        var points: [GeoPoint] = []
        var d = start
        while true {
            let p = route.point(at: d)
            let geo = frame.geo(east: p.x, north: p.y)
            points.append(GeoPoint(latitude: geo.latitude, longitude: geo.longitude))
            if d >= end { break }
            d = min(d + spacing, end)
        }
        return points
    }

    /// The same box as latitude and longitude, for the query.
    public static func box(route: LocalRoute, index: Int, frame: LocalFrame, padding: Double = 1500)
        -> (south: Double, west: Double, north: Double, east: Double) {
        let b = bounds(route: route, index: index, padding: padding)
        let southWest = frame.geo(east: b.minEast, north: b.minNorth)
        let northEast = frame.geo(east: b.maxEast, north: b.maxNorth)
        return (southWest.latitude, southWest.longitude, northEast.latitude, northEast.longitude)
    }

    /// The box of the whole course (the size of the land cover grid).
    public static func courseBounds(route: LocalRoute, padding: Double = 1500) -> (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double) {
        var result = (minEast: Double.infinity, minNorth: Double.infinity, maxEast: -Double.infinity, maxNorth: -Double.infinity)
        for index in 0..<count(route: route) {
            let b = bounds(route: route, index: index, padding: padding)
            result = (min(result.minEast, b.minEast), min(result.minNorth, b.minNorth), max(result.maxEast, b.maxEast), max(result.maxNorth, b.maxNorth))
        }
        return result
    }
}

/// The details (buildings, trees, streets, railways) are fetched in short pieces of the route, so that the ones around the rider arrive in
/// seconds and each answer is small enough to read quickly.
public enum OSMDetails {
    public static let length = 1000.0

    public static func count(route: LocalRoute) -> Int { max(Int((route.totalMeters / length).rounded(.up)), 1) }

    public static func index(atDistance meters: Double, route: LocalRoute) -> Int {
        min(max(Int(meters / length), 0), count(route: route) - 1)
    }

    public static func indices(route: LocalRoute, from start: Double, to end: Double) -> [Int] {
        guard !route.isEmpty else { return [] }
        let first = index(atDistance: start, route: route), last = index(atDistance: end, route: route)
        return first <= last ? Array(first...last) : []
    }

    /// The piece whose map tells what is at a place: its own, or while that is not loaded the nearer one of its neighbours (their streets and
    /// houses are drawn on beyond the end of the piece), or the other one. `nil` when none of them is loaded.
    public static func source(atDistance meters: Double, route: LocalRoute, isLoaded: (Int) -> Bool) -> Int? {
        let own = index(atDistance: meters, route: route), before = meters - Double(own) * length < length / 2
        return [own, before ? own - 1 : own + 1, before ? own + 1 : own - 1].first { $0 >= 0 && isLoaded($0) }
    }

    /// The box around a piece of the route (and `padding` metres around it) in local metres.
    public static func bounds(route: LocalRoute, index: Int, padding: Double = 300) -> (minEast: Double, minNorth: Double, maxEast: Double, maxNorth: Double) {
        let start = Double(index) * length
        let end = min(start + length, route.totalMeters)
        var minEast = Double.infinity, minNorth = Double.infinity, maxEast = -Double.infinity, maxNorth = -Double.infinity
        var d = start
        while true {
            let p = route.point(at: d)
            minEast = min(minEast, p.x); maxEast = max(maxEast, p.x)
            minNorth = min(minNorth, p.y); maxNorth = max(maxNorth, p.y)
            if d >= end { break }
            d = min(d + 50, end)
        }
        return (minEast - padding, minNorth - padding, maxEast + padding, maxNorth + padding)
    }

    /// Points along the piece (every `spacing` metres, both ends included) as latitude and longitude.
    public static func corridor(route: LocalRoute, index: Int, frame: LocalFrame, spacing: Double = 100) -> [GeoPoint] {
        let start = Double(index) * length
        let end = min(start + length, route.totalMeters)
        var points: [GeoPoint] = []
        var d = start
        while true {
            let p = route.point(at: d)
            let geo = frame.geo(east: p.x, north: p.y)
            points.append(GeoPoint(latitude: geo.latitude, longitude: geo.longitude))
            if d >= end { break }
            d = min(d + spacing, end)
        }
        return points
    }
}
