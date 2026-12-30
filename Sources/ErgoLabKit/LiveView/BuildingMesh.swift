// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A building outline from OpenStreetMap (local metres, x east, y north) with the facts that decide its size.
public struct OSMBuilding: Sendable, Equatable {
    public enum Roof: Sendable, Equatable { case flat, gabled }

    /// Closed ring (first point equals last point).
    public var ring: [SIMD2<Double>]
    /// Wall height up to the eaves, in metres.
    public var wallHeight: Double
    /// Height to the ridge if the map says so (`height`); then the walls are this much minus the roof rise.
    public var totalHeight: Double?
    public var roof: Roof
    /// Churches get a tower with a spire.
    public var hasTower: Bool
    /// People live here: it can have balconies and dormers (`HouseDetail`).
    public var isHome = false
    /// A farm house, a barn or a stable (`Chickens`).
    public var isFarm = false

    /// Palette entries for the walls and the roof when the map says what they look like (`nil`: chosen from the position).
    public var wallPalette: Int?
    public var roofPalette: Int?

    public init(ring: [SIMD2<Double>], wallHeight: Double, totalHeight: Double? = nil, roof: Roof, hasTower: Bool = false,
                wallPalette: Int? = nil, roofPalette: Int? = nil, isHome: Bool = false, isFarm: Bool = false) {
        self.isHome = isHome
        self.isFarm = isFarm
        self.wallPalette = wallPalette
        self.roofPalette = roofPalette
        self.ring = ring
        self.wallHeight = wallHeight
        self.totalHeight = totalHeight
        self.roof = roof
        self.hasTower = hasTower
    }
}

extension OverpassParser {
    /// A building from the tags and the ring of a way, or `nil` if it is not one (or too small to matter).
    public static func building(tags: [String: String], ring: [SIMD2<Double>]) -> OSMBuilding? {
        guard let kind = tags["building"], kind != "no", ring.count >= 4, ring.first == ring.last else { return nil }
        let area = abs(PolygonTriangulator.signedArea(Array(ring.dropLast())))
        guard area >= 8 else { return nil }
        let levels = number(tags["building:levels"])
        var wall = 5.5
        var flatByType = false
        switch kind {
        case "garage", "garages", "carport", "shed", "hut", "cabin", "roof", "kiosk", "service", "toilets": wall = 2.6
        case "barn", "farm_auxiliary", "stable", "cowshed", "greenhouse", "sty": wall = 4.5
        case "chapel": wall = 4.5
        case "church", "cathedral": wall = 9
        case "apartments", "dormitory", "hotel": wall = 10
        case "commercial", "retail", "industrial", "warehouse", "office", "supermarket", "hospital", "school", "university":
            wall = 7
            flatByType = true
        default: break
        }
        // Most buildings in the map have no height or levels: a house has two or three storeys (one row of windows made every house look like a bungalow).
        if levels == nil, number(tags["height"]) == nil, let guess = guessedLevels(kind: kind, area: area, seed: seed(ring)) { wall = guess * 2.9 + 0.5 }
        if let levels, levels > 0 { wall = min(levels, 30) * 2.9 + 0.5 }
        var roof = BuildingRoofChoice.gabled
        if let shape = tags["roof:shape"] {
            roof = shape == "flat" ? .flat : .gabled
        } else if flatByType || (levels ?? 0) >= 4 || area > 900 {
            roof = .flat
        }
        let total = number(tags["height"]).map { min(max($0, 2.5), 300) }
        return OSMBuilding(ring: ring, wallHeight: wall, totalHeight: total, roof: roof == .flat ? .flat : .gabled,
                            hasTower: (kind == "church" || kind == "cathedral") && area >= 60,
                            wallPalette: BuildingColours.wall(tags), roofPalette: BuildingColours.roof(tags),
                            isHome: homes.contains(kind) && area >= 60, isFarm: farms.contains(kind) && area >= 40)
    }

    /// (Most houses are only tagged `building=yes`.)
    private static let homes: Set<String> = ["yes", "house", "detached", "semidetached_house", "terrace", "residential", "villa", "farm", "apartments", "hotel",
                                             "dormitory"]

    private static let farms: Set<String> = ["farm", "barn", "farm_auxiliary", "stable", "cowshed", "sty"]

    private enum BuildingRoofChoice { case flat, gabled }

    /// Position-based number that picks between equally likely looks of a building (the same place always looks the same).
    static func seed(_ ring: [SIMD2<Double>]) -> Int {
        guard let first = ring.first else { return 0 }
        return Int((abs(first.x) * 13 + abs(first.y) * 7).truncatingRemainder(dividingBy: 997))
    }

    /// How many storeys a building without a height tag probably has: houses one to three (mostly two), farms two, tiny ones one.
    static func guessedLevels(kind: String, area: Double, seed: Int) -> Double? {
        switch kind {
        case "bungalow": return 1
        case "farm": return 2
        case "house", "detached", "semidetached_house", "terrace", "residential", "yes", "villa":
            if area < 60 { return 1 }
            let roll = (seed / 7) % 10
            if roll < 2 { return 1 }
            return roll < 7 || area < 80 ? 2 : 3
        default: return nil
        }
    }

    /// The number at the start of a tag value ("12", "12.5 m").
    static func number(_ text: String?) -> Double? {
        guard let text else { return nil }
        let digits = String(text.prefix { "0123456789.".contains($0) })
        return Double(digits)
    }
}

/// Houses, barns, churches and blocks as simple meshes: walls up to the roof edge and a flat or gabled roof.
public enum BuildingMesh {
    public struct Eave: Sendable, Equatable { public var a: SIMD3<Float>, b: SIMD3<Float> }

    /// The glass of a window: its middle and the direction out of the wall (level). It is `Window.size` wide and high.
    public struct Window: Sendable, Equatable {
        public static let size = SIMD2<Float>(1, 1.3)
        public var centre: SIMD3<Float>, outward: SIMD3<Float>
        public var storey: Int, wall: Int
        /// It has light behind it after sunset.
        public var isLit: Bool
    }

    /// A house people live in, as it is drawn: for things beside its walls and lights in its windows and along its roof.
    public struct Home: Sendable, Equatable {
        /// The outline as it is drawn, counter-clockwise, open (scene metres, x east, y north).
        public var ring: [SIMD2<Double>]
        /// In some houses there is no light at all in the evening.
        public var isSomebodyIn: Bool
        public var windows: [Window], eaves: [Eave]
        public var middle: SIMD2<Double> { ring.reduce(SIMD2<Double>(), +) / Double(max(ring.count, 1)) }
        /// The same for a house however often it is built.
        func random(_ base: UInt64) -> DeterministicRandom { DeterministicRandom(seed: DeterministicRandom.seed(Int((middle.x * 10).rounded()), Int((middle.y * 10).rounded()), base)) }
    }

    /// The homes of a piece of the map that stand in the scene (an object: whether they were built again is seen by `===`).
    public final class Homes: Sendable {
        public let all: [Home]
        public init(_ all: [Home]) { self.all = all }
    }

    public struct Result: Sendable {
        public var mesh = MeshData()
        /// With `texturedWalls`: the walls, one mesh per wall colour of the palette, with texture coordinates for the tiled wall textures
        /// (`WallTexture`), and the sloping roofs, one mesh per roof colour; everything else (flat roofs, windows, doors, trim) is in `mesh`.
        public var walls: [Int: MeshData] = [:]
        /// The tops of the chimneys (`ChimneySmoke`).
        public var chimneys: [SIMD3<Float>] = []
        /// The lower edges of the sloping roofs, without the gable ends (`Icicles`).
        public var eaves: [Eave] = []
        public var homes: [Home] = []
        /// Buildings left out because the terrain heights there are not loaded yet.
        public var skipped = 0
    }

    /// Buildings that come within `clearance` metres of `route` are left out (the route from the map service can be a few metres
    /// off the real road, and a house must never stand on the road).
    public static func build(_ buildings: [OSMBuilding], heightAt: (_ east: Double, _ north: Double) -> Double?, avoiding route: LocalRoute? = nil,
                             clearance: Double = 4, limit: Int = 1500, chimneys: Bool = true, texturedWalls: Bool = false) -> Result {
        var result = Result()
        // What stands where, to keep balconies off the neighbour's wall.
        let boxes = buildings.prefix(limit).map { building in
            building.ring.reduce((low: SIMD2(Double.infinity, .infinity), high: SIMD2(-Double.infinity, -.infinity))) { (simd_min($0.low, $1), simd_max($0.high, $1)) }
        }
        for (own, building) in buildings.prefix(limit).enumerated() {
            func isOpen(_ p: SIMD2<Double>) -> Bool {
                !boxes.indices.contains { i in
                    i != own && p.x >= boxes[i].low.x && p.x <= boxes[i].high.x && p.y >= boxes[i].low.y && p.y <= boxes[i].high.y
                        && PolygonTriangulator.contains(buildings[i].ring, p)
                }
            }
            if let route, touchesRoute(building, route: route, clearance: clearance) { continue }
            guard let part = parts(building, heightAt: heightAt, chimneys: chimneys, textured: texturedWalls, isOpen: isOpen) else { result.skipped += 1; continue }
            result.mesh.append(part.mesh)
            if let top = part.chimney { result.chimneys.append(top) }
            result.eaves += part.eaves
            if let home = part.home { result.homes.append(home) }
            if !part.walls.isEmpty { result.walls[part.wallIndex, default: MeshData()].append(part.walls) }
            if !part.roof.isEmpty { result.walls[part.roofIndex, default: MeshData()].append(part.roof) }
        }
        return result
    }

    /// Whether a corner or the middle of an edge of the outline is within `clearance` of the route.
    static func touchesRoute(_ building: OSMBuilding, route: LocalRoute, clearance: Double) -> Bool {
        let ring = building.ring
        for i in 0..<max(ring.count - 1, 0) {
            let a = ring[i], b = ring[i + 1]
            for p in [a, (a + b) / 2] where route.distanceToRoute(east: p.x, north: p.y, limit: clearance) < clearance { return true }
        }
        return false
    }

    /// `nil` when the ground heights are missing; an empty mesh for a building that is too small or degenerate.
    static func mesh(_ building: OSMBuilding, heightAt: (Double, Double) -> Double?, chimneys: Bool = true) -> MeshData? {
        parts(building, heightAt: heightAt, chimneys: chimneys, textured: false)?.mesh
    }

    struct Parts {
        var mesh = MeshData()
        /// The walls with texture coordinates (only when `textured`).
        var walls = MeshData()
        var wallIndex = 0
        /// The slopes of the roof, likewise.
        var roof = MeshData()
        var roofIndex = 0
        var chimney: SIMD3<Float>?
        var eaves: [Eave] = []
        var home: Home?
    }

    /// The building in its parts; `textured` puts the walls into their own mesh with coordinates for the tiled wall texture.
    static func parts(_ building: OSMBuilding, heightAt: (Double, Double) -> Double?, chimneys: Bool = true, textured: Bool,
                      isOpen: @escaping (SIMD2<Double>) -> Bool = { _ in true }) -> Parts? {
        var ring = PolygonTriangulator.simplify(building.ring, maxPoints: 40)
        guard ring.count >= 3 else { return Parts() }
        if PolygonTriangulator.signedArea(ring) < 0 { ring.reverse() }          // counter-clockwise: outside is to the right
        guard PolygonTriangulator.signedArea(ring) > 6 else { return Parts() }

        var ground: [Double] = []
        for p in ring {
            guard let h = heightAt(p.x, p.y) else { return nil }
            ground.append(h)
        }
        let level = ground.min() ?? 0
        let count = Double(ring.count)
        let cx = ring.reduce(0) { $0 + $1.x } / count, cy = ring.reduce(0) { $0 + $1.y } / count

        // The ridge runs along the long axis of the outline.
        var sxx = 0.0, syy = 0.0, sxy = 0.0
        for p in ring {
            let dx = p.x - cx, dy = p.y - cy
            sxx += dx * dx; syy += dy * dy; sxy += dx * dy
        }
        let angle = 0.5 * atan2(2 * sxy, sxx - syy)
        let ux = cos(angle), uy = sin(angle)
        func across(_ p: SIMD2<Double>) -> Double { (p.x - cx) * -uy + (p.y - cy) * ux }
        let halfWidth = ring.map { abs(across($0)) }.max() ?? 0

        let gabled = building.roof == .gabled && halfWidth >= 1
        let rise = gabled ? min(halfWidth * 0.55, 5) : 0
        var wall = building.wallHeight
        if let total = building.totalHeight { wall = max(total - rise, 2.5) }
        func roofHeight(_ p: SIMD2<Double>) -> Double {
            level + wall + (gabled ? rise * (1 - min(abs(across(p)) / halfWidth, 1)) : 0)
        }
        func scene(_ p: SIMD2<Double>, _ h: Double) -> SIMD3<Float> { SIMD3(Float(p.x), Float(h), Float(-p.y)) }

        let seed = Int((abs(ring[0].x) * 13 + abs(ring[0].y) * 7).truncatingRemainder(dividingBy: 997))
        let wallIndex = building.wallPalette ?? [ObjectPalette.Index.wallWhite, ObjectPalette.Index.wallWhite, ObjectPalette.Index.wallWood,
                                                 ObjectPalette.Index.wallStone][seed % 4]
        let roofIndex = building.roofPalette ?? [ObjectPalette.Index.roofRed, ObjectPalette.Index.roofGrey, ObjectPalette.Index.roofBrown][(seed / 4) % 3]
        let wallUV = ObjectPalette.uv(wallIndex), roofUV = ObjectPalette.uv(roofIndex)

        // Light in some of the windows after sunset, and in some houses in none.
        let windowUV = ObjectPalette.uv(ObjectPalette.Index.window), litUV = ObjectPalette.uv(ObjectPalette.Index.windowLit)
        // Details that vary with the place: frame colour, shutters (on houses, in one of three colours), a stone plinth, floor bands.
        let trimUV = ObjectPalette.uv(ObjectPalette.Index.trimLight)
        let plinthUV = ObjectPalette.uv(ObjectPalette.Index.plinth)
        let frameUV = ObjectPalette.uv(seed % 3 == 0 ? ObjectPalette.Index.shutterBrown : ObjectPalette.Index.frameWhite)
        let shutterUV = ObjectPalette.uv([ObjectPalette.Index.shutterGreen, ObjectPalette.Index.shutterBrown, ObjectPalette.Index.shutterRed][(seed / 3) % 3])
        let hasShutters = wall < 9 && (seed / 5) % 2 == 0 && !building.hasTower
        var windowCount = 0, windows: [Window] = []
        var mesh = MeshData()
        var walls = MeshData()
        let doorUV = ObjectPalette.uv(ObjectPalette.Index.trunk)
        // The door goes into the longest wall (the street side, most likely).
        var longestEdge = 0, longestLength = 0.0
        for i in 0..<ring.count {
            let d = ring[(i + 1) % ring.count] - ring[i]
            if hypot(d.x, d.y) > longestLength { longestLength = hypot(d.x, d.y); longestEdge = i }
        }

        // Where each edge starts along the outline (the wall texture runs on from one wall to the next) and a shift that differs from house to house.
        var edgeStarts: [Double] = []
        var travelled = Double(seed % 13) * 0.31
        for i in 0..<ring.count {
            edgeStarts.append(travelled)
            travelled += hypot(ring[(i + 1) % ring.count].x - ring[i].x, ring[(i + 1) % ring.count].y - ring[i].y)
        }

        // Walls: one trapezoid per outline edge (two where the edge crosses the ridge line), so a gable end gets its triangle.
        for i in 0..<ring.count {
            let a = ring[i], b = ring[(i + 1) % ring.count]
            let d = b - a
            let length = hypot(d.x, d.y)
            guard length > 0.05 else { continue }
            let outward = SIMD2<Double>(d.y, -d.x) / length
            let mid = (a + b) / 2 - outward
            let inside = scene(mid, level + wall / 2)
            let groundA = ground[i], groundB = ground[(i + 1) % ring.count]

            var stops: [(point: SIMD2<Double>, ground: Double)] = [(a, groundA)]
            let sa = across(a), sb = across(b)
            if gabled, sa * sb < 0 {
                let t = sa / (sa - sb)
                stops.append((a + d * t, groundA + (groundB - groundA) * t))
            }
            stops.append((b, groundB))
            for k in 0..<(stops.count - 1) {
                let s = stops[k], e = stops[k + 1]
                let topS = roofHeight(s.point), topE = roofHeight(e.point)
                let bottomS = min(s.ground - 0.3, topS - 0.5), bottomE = min(e.ground - 0.3, topE - 0.5)
                if textured {
                    func texture(_ point: SIMD2<Double>, _ height: Double) -> SIMD2<Float> {
                        SIMD2(Float(edgeStarts[i] + hypot(point.x - a.x, point.y - a.y)) / WallTexture.tileMetres, Float(height - level) / WallTexture.tileMetres)
                    }
                    walls.addTexturedQuad(scene(s.point, bottomS), scene(e.point, bottomE), scene(e.point, topE), scene(s.point, topS),
                                          uvA: texture(s.point, bottomS), uvB: texture(e.point, bottomE), uvC: texture(e.point, topE), uvD: texture(s.point, topS),
                                          awayFrom: inside)
                } else {
                    mesh.addFlatQuad(scene(s.point, bottomS), scene(e.point, bottomE), scene(e.point, topE), scene(s.point, topS),
                                     uv: wallUV, awayFrom: inside)
                }
            }

            // Stone plinth at the foot, light bands between the storeys, a cornice under a flat roof.
            if length >= 1.5, wall >= 2.8 {
                let face = outward * 0.03
                mesh.addFlatQuad(scene(a + face, groundA), scene(b + face, groundB), scene(b + face, groundB + 0.8), scene(a + face, groundA + 0.8),
                                 uv: plinthUV, awayFrom: inside)
                let storeys = Int((wall - 0.5) / 2.9 + 0.05)
                if storeys >= 2 {
                    for storey in 1..<min(storeys, 10) {
                        let aHeight = groundA + 2.9 * Double(storey) - 0.1, bHeight = groundB + 2.9 * Double(storey) - 0.1
                        guard aHeight + 0.25 <= roofHeight(a) - 0.3, bHeight + 0.25 <= roofHeight(b) - 0.3 else { break }
                        mesh.addFlatQuad(scene(a + face, aHeight), scene(b + face, bHeight), scene(b + face, bHeight + 0.25), scene(a + face, aHeight + 0.25),
                                         uv: trimUV, awayFrom: inside)
                    }
                }
                if !gabled {
                    let cornice = outward * 0.1
                    mesh.addFlatQuad(scene(a + cornice, level + wall - 0.4), scene(b + cornice, level + wall - 0.4),
                                     scene(b + cornice, level + wall), scene(a + cornice, level + wall), uv: trimUV, awayFrom: inside)
                }
            }

            // Door: 1 m wide and 2 m high at the foot of the longest wall, a little off the middle so that no window row covers it.
            if i == longestEdge, length >= 4, wall >= 2.4 {
                let centre = a + d / length * (length * 0.37)
                let localGround = groundA + (groundB - groundA) * 0.37
                let direction = d / length
                let left = centre - direction * 0.5 + outward * 0.07, right = centre + direction * 0.5 + outward * 0.07
                mesh.addFlatQuad(scene(left, localGround), scene(right, localGround), scene(right, localGround + 2.0), scene(left, localGround + 2.0),
                                 uv: doorUV, awayFrom: inside)
            }

            // Windows: one row per storey, evenly spaced along the edge, only where the wall is high enough.
            guard length >= 3.5, windowCount < 40 else { continue }
            let direction = d / length
            let perEdge = max(Int(length / 3.2), 1)
            let floors = min(max(Int((wall - 0.5) / 2.9 + 0.05), 1), 10)
            for index in 0..<perEdge where windowCount < 40 {
                let along = (Double(index) + 0.5) * length / Double(perEdge)
                let nearDoor = i == longestEdge && length >= 4 && wall >= 2.4 && abs(along - length * 0.37) < 1.6
                let centre = a + direction * along
                let localGround = groundA + (groundB - groundA) * (along / length)
                let eave = roofHeight(centre)
                for storey in 0..<floors {
                    let bottom = localGround + 0.9 + 2.9 * Double(storey), top = bottom + 1.3
                    guard top <= eave - 0.35 else { break }
                    if nearDoor && storey == 0 { continue }
                    let left = centre - direction * 0.5 + outward * 0.06, right = centre + direction * 0.5 + outward * 0.06
                    // Frame behind the glass, sill under it, shutters beside it (on houses).
                    let frameLeft = centre - direction * 0.62 + outward * 0.04, frameRight = centre + direction * 0.62 + outward * 0.04
                    mesh.addFlatQuad(scene(frameLeft, bottom - 0.1), scene(frameRight, bottom - 0.1), scene(frameRight, top + 0.1), scene(frameLeft, top + 0.1),
                                     uv: frameUV, awayFrom: inside)
                    let sillLeft = centre - direction * 0.7 + outward * 0.12, sillRight = centre + direction * 0.7 + outward * 0.12
                    mesh.addFlatQuad(scene(sillLeft, bottom - 0.16), scene(sillRight, bottom - 0.16), scene(sillRight, bottom - 0.02), scene(sillLeft, bottom - 0.02),
                                     uv: trimUV, awayFrom: inside)
                    if hasShutters {
                        for side in [-1.0, 1.0] {
                            let inner = centre + direction * (0.64 * side) + outward * 0.05, outer = centre + direction * (1.06 * side) + outward * 0.05
                            mesh.addFlatQuad(scene(inner, bottom - 0.05), scene(outer, bottom - 0.05), scene(outer, top + 0.05), scene(inner, top + 0.05),
                                             uv: shutterUV, awayFrom: inside)
                        }
                    }
                    mesh.addFlatQuad(scene(left, bottom), scene(right, bottom), scene(right, top), scene(left, top),
                                     uv: HouseDetail.isLit(house: seed, window: windowCount) ? litUV : windowUV, awayFrom: inside)
                    if building.isHome {
                        windows.append(Window(centre: scene(centre + outward * 0.06, (bottom + top) / 2), outward: SIMD3(Float(outward.x), 0, Float(-outward.y)), storey: storey, wall: i,
                                              isLit: HouseDetail.isLit(house: seed, window: windowCount)))
                    }
                    windowCount += 1
                }
            }
        }

        if building.isHome {
            let detail = HouseDetail(ring: ring, ground: ground, centre: SIMD2(cx, cy), axis: SIMD2(ux, uy), halfWidth: halfWidth, level: level, wall: wall,
                                     rise: rise, seed: seed, wallIndex: wallIndex, roofIndex: roofIndex, isOpen: isOpen)
            mesh.append(detail.balconies())
            mesh.append(detail.dormers())
        }

        if building.hasTower, let spire = tower(ring: ring, centre: SIMD2(cx, cy), axis: SIMD2(ux, uy), level: level, top: level + wall + rise,
                                                 seed: seed, wallUV: wallUV, spireUV: ObjectPalette.uv(ObjectPalette.Index.roofGrey)) {
            mesh.append(spire)
        }

        // Chimney: a small stone box rising out of the ridge, a little off the middle (not on every house, not on L-shapes that leave
        // the outline there).
        var smoke: SIMD3<Float>?
        if chimneys, gabled, seed % 3 != 0 {
            let reach = ring.map { abs((($0.x - cx) * ux) + (($0.y - cy) * uy)) }.max() ?? 0
            let spot = SIMD2<Double>(cx, cy) + SIMD2(ux, uy) * (reach * 0.35 * (seed % 2 == 0 ? 1 : -1))
            if PolygonTriangulator.contains(ring, spot) {
                smoke = SIMD3(Float(spot.x), Float(level + wall + rise + 1.1), Float(-spot.y))
                mesh.append(chimney(at: spot, base: level + wall + rise - 0.4, top: level + wall + rise + 1.1, uv: ObjectPalette.uv(ObjectPalette.Index.wallStone)))
            }
        }

        // The texture of the roof: along the ridge, and up the slope from the walls.
        var roof = MeshData()
        let steep = gabled ? hypot(1, rise / halfWidth) : 1
        func roofTexture(_ p: SIMD2<Double>) -> SIMD2<Float> {
            SIMD2(Float((p.x - cx) * ux + (p.y - cy) * uy) / WallTexture.tileMetres + Float(seed % 7) * 0.13, Float((halfWidth - abs(across(p))) * steep) / WallTexture.tileMetres)
        }

        // Roof: the outline triangulated; for a gable every triangle is cut along the ridge so that each piece lies on one slope.
        let below = scene(SIMD2(cx, cy), level - 50)
        let triangles = PolygonTriangulator.triangulate(ring)
        var triangleIndex = 0
        while triangleIndex + 2 < triangles.count {
            let corners = [ring[triangles[triangleIndex]], ring[triangles[triangleIndex + 1]], ring[triangles[triangleIndex + 2]]]
            triangleIndex += 3
            var pieces: [[SIMD2<Double>]] = [corners]
            if gabled {
                let sides = corners.map(across)
                if (sides.min() ?? 0) < 0, (sides.max() ?? 0) > 0 {
                    pieces = [clip(corners, across: across, keepPositive: true), clip(corners, across: across, keepPositive: false)]
                }
            }
            for piece in pieces where piece.count >= 3 {
                for k in 1..<(piece.count - 1) {
                    if textured, gabled {
                        roof.addTexturedTriangle(scene(piece[0], roofHeight(piece[0])), scene(piece[k], roofHeight(piece[k])), scene(piece[k + 1], roofHeight(piece[k + 1])),
                                                 uvA: roofTexture(piece[0]), uvB: roofTexture(piece[k]), uvC: roofTexture(piece[k + 1]), awayFrom: below)
                        continue
                    }
                    mesh.addFlatTriangle(scene(piece[0], roofHeight(piece[0])), scene(piece[k], roofHeight(piece[k])),
                                         scene(piece[k + 1], roofHeight(piece[k + 1])), uv: roofUV, awayFrom: below)
                }
            }
        }

        // Overhang: a gabled roof reaches past the walls (eaves along the long sides, the verge at the gable ends) with its slope continued,
        // a wooden underside (seen from the road, which lies below the eaves) and a thin fascia board at the rim.
        var eaves: [Eave] = []
        if gabled, ring.count <= overhangMaxCorners {
            let reach = min(0.5, 0.25 + halfWidth * 0.03)
            var normals: [SIMD2<Double>] = []
            for i in 0..<ring.count {
                let d = ring[(i + 1) % ring.count] - ring[i]
                let length = hypot(d.x, d.y)
                normals.append(length > 1e-6 ? SIMD2(d.y, -d.x) / length : SIMD2(0, 0))      // outside is to the right
            }
            var outer: [SIMD2<Double>] = []
            for i in 0..<ring.count {
                let n1 = normals[(i + ring.count - 1) % ring.count], n2 = normals[i]
                let denominator = 1 + (n1.x * n2.x + n1.y * n2.y)
                outer.append(ring[i] + (denominator > 0.3 ? (n1 + n2) / denominator * reach : n2 * reach))
            }
            func eave(_ p: SIMD2<Double>) -> Double { level + wall + rise * (1 - abs(across(p)) / halfWidth) }
            let soffitUV = ObjectPalette.uv(ObjectPalette.Index.wallWood)
            let above = scene(SIMD2(cx, cy), level + wall + 60)
            let middle = scene(SIMD2(cx, cy), level + wall)
            func strip(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ a2: SIMD2<Double>, _ b2: SIMD2<Double>) {
                let pa = scene(a, eave(a)), pb = scene(b, eave(b)), pb2 = scene(b2, eave(b2)), pa2 = scene(a2, eave(a2))
                if textured {
                    roof.addTexturedQuad(pa, pb, pb2, pa2, uvA: roofTexture(a), uvB: roofTexture(b), uvC: roofTexture(b2), uvD: roofTexture(a2), awayFrom: below)
                } else {
                    mesh.addFlatQuad(pa, pb, pb2, pa2, uv: roofUV, awayFrom: below)
                }
                mesh.addFlatQuad(pa, pb, pb2, pa2, uv: soffitUV, awayFrom: above)
                let da = pa2 - SIMD3<Float>(0, 0.14, 0), db = pb2 - SIMD3<Float>(0, 0.14, 0)
                mesh.addFlatQuad(pa2, pb2, db, da, uv: trimUV, awayFrom: middle)
            }
            for i in 0..<ring.count {
                let j = (i + 1) % ring.count
                guard hypot(ring[j].x - ring[i].x, ring[j].y - ring[i].y) > 0.5 else { continue }
                let ca = across(ring[i]), cb = across(ring[j])
                if ca * cb < 0 {
                    // A gable end: the roof has its peak where the edge crosses the ridge line.
                    let t = ca / (ca - cb)
                    let m = ring[i] + (ring[j] - ring[i]) * t
                    let m2 = m + normals[i] * reach
                    strip(ring[i], m, outer[i], m2)
                    strip(m, ring[j], m2, outer[j])
                } else {
                    strip(ring[i], ring[j], outer[i], outer[j])
                    let a = scene(outer[i], eave(outer[i]) - 0.14), b = scene(outer[j], eave(outer[j]) - 0.14)
                    if abs(a.y - b.y) < 0.25 * simd_distance(a, b) { eaves.append(Eave(a: a, b: b)) }
                }
            }
        }
        return Parts(mesh: mesh, walls: walls, wallIndex: wallIndex, roof: roof, roofIndex: roofIndex, chimney: smoke, eaves: eaves,
                     home: building.isHome ? Home(ring: ring, isSomebodyIn: HouseDetail.isSomebodyIn(house: seed), windows: windows, eaves: eaves) : nil)
    }

    /// Roofs of buildings with more corners than this (after reducing the outline) get no overhang.
    static let overhangMaxCorners = 16

    /// A square box of 0.5 m, open at the bottom (it sinks into the roof).
    static func chimney(at spot: SIMD2<Double>, base: Double, top: Double, uv: SIMD2<Float>) -> MeshData {
        var mesh = MeshData()
        let h = 0.25
        func corner(_ sx: Double, _ sy: Double, _ height: Double) -> SIMD3<Float> {
            SIMD3(Float(spot.x + sx * h), Float(height), Float(-(spot.y + sy * h)))
        }
        let inside = corner(0, 0, (base + top) / 2)
        let ring: [(Double, Double)] = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
        for i in 0..<4 {
            let a = ring[i], b = ring[(i + 1) % 4]
            mesh.addFlatQuad(corner(a.0, a.1, base), corner(b.0, b.1, base), corner(b.0, b.1, top), corner(a.0, a.1, top), uv: uv, awayFrom: inside)
        }
        mesh.addFlatQuad(corner(-1, -1, top), corner(1, -1, top), corner(1, 1, top), corner(-1, 1, top), uv: uv, awayFrom: corner(0, 0, base - 5))
        return mesh
    }

    /// A square tower with a pyramid spire at one end of the long axis of a church.
    private static func tower(ring: [SIMD2<Double>], centre: SIMD2<Double>, axis: SIMD2<Double>, level: Double, top: Double, seed: Int,
                              wallUV: SIMD2<Float>, spireUV: SIMD2<Float>) -> MeshData? {
        let across = SIMD2<Double>(-axis.y, axis.x)
        var low = Double.infinity, high = -Double.infinity
        for p in ring {
            let along = (p - centre).x * axis.x + (p - centre).y * axis.y
            low = min(low, along); high = max(high, along)
        }
        guard high - low >= 8 else { return nil }
        let half = 2.0
        let position = seed % 2 == 0 ? high - half - 0.3 : low + half + 0.3
        let middle = centre + axis * position
        let bodyTop = top + 6
        func point(_ sx: Double, _ sy: Double) -> SIMD2<Double> { middle + axis * (sx * half) + across * (sy * half) }
        func scene(_ p: SIMD2<Double>, _ h: Double) -> SIMD3<Float> { SIMD3(Float(p.x), Float(h), Float(-p.y)) }
        let corners = [point(-1, -1), point(1, -1), point(1, 1), point(-1, 1)]
        let inside = scene(middle, (level + bodyTop) / 2)
        var mesh = MeshData()
        for i in 0..<4 {
            let a = corners[i], b = corners[(i + 1) % 4]
            mesh.addFlatQuad(scene(a, level - 0.3), scene(b, level - 0.3), scene(b, bodyTop), scene(a, bodyTop), uv: wallUV, awayFrom: inside)
        }
        let apex = scene(middle, bodyTop + 7)
        for i in 0..<4 {
            mesh.addFlatTriangle(scene(corners[i], bodyTop), scene(corners[(i + 1) % 4], bodyTop), apex, uv: spireUV,
                                 awayFrom: scene(middle, bodyTop - 1))
        }
        return mesh
    }

    /// The part of a convex polygon on one side of the line where `across` is zero.
    private static func clip(_ polygon: [SIMD2<Double>], across: (SIMD2<Double>) -> Double, keepPositive: Bool) -> [SIMD2<Double>] {
        let sign = keepPositive ? 1.0 : -1.0
        var result: [SIMD2<Double>] = []
        for i in 0..<polygon.count {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            let da = across(a) * sign, db = across(b) * sign
            if da >= 0 { result.append(a) }
            if (da > 0 && db < 0) || (da < 0 && db > 0) { result.append(a + (b - a) * (da / (da - db))) }
        }
        return result
    }
}

/// What the map says about the look of a building (`building:colour`, `building:material`, `roof:colour`, `roof:material`), turned into the
/// nearest wall or roof colour of the object palette.
public enum BuildingColours {
    typealias Index = ObjectPalette.Index
    static let walls = [Index.wallWhite, Index.wallWood, Index.wallStone, Index.wallYellow, Index.wallBrick, Index.wallConcrete,
                        Index.wallBeige, Index.wallPink, Index.wallGlass]
    static let roofs = [Index.roofRed, Index.roofGrey, Index.roofBrown, Index.roofDark, Index.roofGreen, Index.roofOrange]

    static let names: [String: SIMD3<Float>] = {
        let raw: [String: SIMD3<Float>] = [
        "white": SIMD3(240, 240, 236), "grey": SIMD3(150, 150, 150), "gray": SIMD3(150, 150, 150), "silver": SIMD3(180, 180, 184),
        "red": SIMD3(190, 60, 50), "brown": SIMD3(120, 85, 60), "yellow": SIMD3(236, 214, 120), "beige": SIMD3(222, 200, 170),
        "cream": SIMD3(240, 230, 200), "tan": SIMD3(200, 170, 130), "green": SIMD3(90, 130, 90), "blue": SIMD3(80, 110, 160),
        "black": SIMD3(40, 40, 44), "orange": SIMD3(214, 130, 60), "pink": SIMD3(224, 170, 170), "salmon": SIMD3(224, 170, 150)
    ]
        return raw.mapValues { $0 / 255 }
    }()

    /// A colour from a name ("light_grey" finds "grey") or a hex code ("#c0603a", "#fa0").
    public static func colour(_ text: String?) -> SIMD3<Float>? {
        guard var t = text?.lowercased().trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
        if t.hasPrefix("#") {
            t.removeFirst()
            if t.count == 3 { t = t.map { "\($0)\($0)" }.joined() }
            guard t.count == 6, let value = UInt32(t, radix: 16) else { return nil }
            return SIMD3(Float((value >> 16) & 255), Float((value >> 8) & 255), Float(value & 255)) / 255
        }
        for key in names.keys.sorted(by: { $0.count > $1.count }) where t.contains(key) { return names[key] }
        return nil
    }

    static func nearest(_ colour: SIMD3<Float>, in candidates: [Int]) -> Int {
        let table = ObjectPalette.colors(season: .summer)
        return candidates.min { simd_distance_squared(table[$0], colour) < simd_distance_squared(table[$1], colour) } ?? candidates[0]
    }

    public static func wall(_ tags: [String: String]) -> Int? {
        if let colour = colour(tags["building:colour"] ?? tags["colour"]) { return nearest(colour, in: walls) }
        switch tags["building:material"] ?? "" {
        case "brick": return Index.wallBrick
        case "concrete", "cement_block", "metal", "steel": return Index.wallConcrete
        case "wood", "timber_framing": return Index.wallWood
        case "stone", "sandstone", "granite": return Index.wallStone
        case "plaster", "stucco", "render": return Index.wallWhite
        case "glass": return Index.wallGlass
        default: return nil
        }
    }

    public static func roof(_ tags: [String: String]) -> Int? {
        if let colour = colour(tags["roof:colour"]) { return nearest(colour, in: roofs) }
        switch tags["roof:material"] ?? "" {
        case "roof_tiles", "tiles", "clay", "tile": return Index.roofRed
        case "slate", "tar_paper", "bitumen": return Index.roofDark
        case "metal", "tin", "zinc", "concrete", "steel", "metal_sheet", "eternit", "asbestos": return Index.roofGrey
        case "copper": return Index.roofGreen
        case "thatch", "wood", "shingle": return Index.roofBrown
        default: return nil
        }
    }
}
