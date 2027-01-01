// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

// The scenery along a stretch of route: the road ribbon, guard rails and the plants and rocks beside it, built from
// rules. Deterministic: the same course always gives the same trees.

public enum SceneryRules {
    /// Chance (0 ... 1) of a tree at a place: thins out towards the tree line, none on steep slopes, patchy forest.
    public static func treeProbability(altitude: Double, slopeDegrees: Double, forestNoise: Double, treeline: Double) -> Double {
        if slopeDegrees > 40 { return 0 }
        let altitudeFactor = 1 - smoothstep(treeline - 250, treeline + 30, altitude)
        let forest = 0.25 + 0.75 * smoothstep(0.35, 0.6, forestNoise)
        let slopeFactor = 1 - smoothstep(30, 40, slopeDegrees)
        return max(0, altitudeFactor * forest * slopeFactor) * 0.9
    }

    /// Whether trodden snow lies on the ride's way: on paths and gravel roads above the snow line, like on the gravel roads of the map
    /// (`StreetLook.snowy`). Asphalt roads are cleared.
    public static func isSnowy(_ surface: RoadSurface, altitude: Double, snowLine: Double, inTunnel: Bool) -> Bool {
        surface != .asphalt && !inTunnel && altitude > snowLine
    }

    /// How much of the ground carries grass tufts and flowers (0 ... 1): none on rock, scree or snow.
    public static func meadowCover(altitude: Double, slopeDegrees: Double, treeline: Double, snowLine: Double) -> Double {
        var cover = 1 - smoothstep(28, 40, slopeDegrees)
        cover *= 1 - smoothstep(treeline + 700, treeline + 1100, altitude)
        cover *= 1 - smoothstep(snowLine - 100, snowLine + 100, altitude)
        return max(0, cover)
    }

    /// How far (m) the terrain mesh is lowered at a distance from the ride route, so that its triangles (which cut the corners of the elevation
    /// data on a steep slope) do not cover the road: 0.8 m up to 9 m from the route, then smoothly back to nothing at 24 m. The road itself follows
    /// the unlowered ground, so it lies in a shallow cut.
    public static func roadTrench(distance: Double) -> Double {
        0.8 * (1 - smoothstep(9, 24, distance))
    }

    /// Share (0 ... 1) of broadleaf trees (beech, birch, maple) among the trees at an altitude, as in the Alps: broadleaf woods in the valleys
    /// (up to about 40 % of the tree line height, 760 m in the Alps), a mixed zone above them, and only conifers (spruce, fir, pine) from about
    /// 75 % of the tree line height (1,400 m). `mixNoise` (0 ... 1) makes patches of the other kind in the mixed zone.
    public static func broadleafShare(altitude: Double, treeline: Double, mixNoise: Double) -> Double {
        let valley = 1 - smoothstep(treeline * 0.4, treeline * 0.75, altitude)
        guard valley > 0 else { return 0 }
        let mixing = 4 * valley * (1 - valley)
        return min(max(0.92 * valley + (mixNoise - 0.5) * 0.8 * mixing, 0), 0.92)
    }

    /// Share of larches (light green needles, golden in autumn) among the conifers: none below 72 % of the tree line height, a third at the tree line.
    public static func larchShare(altitude: Double, treeline: Double) -> Double {
        0.33 * smoothstep(treeline * 0.72, treeline, altitude)
    }

    /// Crown radius of a tree as a fraction of its height: broad in the valleys, narrow (columnar spruces) near the tree line.
    public static func crownRadiusFactor(altitude: Double, treeline: Double) -> Double {
        0.27 - 0.06 * smoothstep(treeline * 0.55, treeline * 0.95, altitude)
    }

    public static func treeHeight(altitude: Double, treeline: Double, random: Double) -> Double {
        (7 + random * 9) * (1 - 0.5 * smoothstep(treeline - 300, treeline, altitude))
    }
}

public struct SceneryParams: Sendable {
    public var season: LiveSeason
    public var latitude: Double
    /// Height (m) that is subtracted from all heights so that scene coordinates stay small.
    public var baseHeight: Double
    public var surface: RoadSurface
    public var seed: UInt64
    /// 0 ... 1: how many plants are placed (a quality setting).
    public var density: Double
    /// What the way looks like along the route; `surface` everywhere if nothing else is known.
    public var surfaces: RouteSurfaces
    /// It rains: puddles lie on natural paths.
    public var isWet: Bool
    /// Standing animals near the rider are drawn on their own (`SceneryChunkData.herds`).
    public var movesHerds: Bool

    public init(season: LiveSeason, latitude: Double, baseHeight: Double, surface: RoadSurface, seed: UInt64 = 7, density: Double = 1,
                surfaces: RouteSurfaces? = nil, isWet: Bool = false, movesHerds: Bool = false) {
        self.isWet = isWet
        self.movesHerds = movesHerds
        self.surfaces = surfaces ?? RouteSurfaces(fallback: surface)
        self.season = season
        self.latitude = latitude
        self.baseHeight = baseHeight
        self.surface = surface
        self.seed = seed
        self.density = density
    }
}

public struct SceneryChunkData: Sendable {
    /// A stretch of the ride's way with one surface (it picks the texture; `snowy` paths and gravel roads have trodden snow).
    public struct RoadPiece: Sendable {
        public var surface: RoadSurface
        public var snowy = false
        public var mesh: MeshData
    }
    public var roads: [RoadPiece] = []
    /// Where the route comes by a second time the road of the first time is there already and is not drawn again: the lowest distance along the
    /// route at which that road is needed (`nil`: none is). When it is taken down this chunk has to be built again.
    public var usesRoadAt: Double?
    /// The whole way of the chunk as one mesh, and the surface at its start.
    public var road: MeshData { roads.reduce(into: MeshData()) { $0.append($1.mesh) } }
    public var surface: RoadSurface { roads.first?.surface ?? .asphalt }
    public var rails = MeshData()
    public var objects = MeshData()
    /// The same things as `objects` with simpler plants, for a chunk further away (`SceneryDetail`).
    public var distant = MeshData()
    /// The trees in `objects` and in `distant`, for the wind (`PlantDetail`).
    public var trees: [PlantDetail.Tree] = [], distantTrees: [PlantDetail.Tree] = []
    /// The animals that are in `distant` but not in `objects`, because they move (`HerdLife`).
    public var herds: [FieldLife.Animal] = []
    /// Where they are in the indices of `distant`.
    public var movingIndices: [Range<Int>] = []
    /// The feet of the broadleaf trees, for the leaves that fall in autumn (`FallingLeaves`).
    public var leafTrees: [FallingLeaves.Tree] = []
    /// The near conifers that carry snow (`SnowSlides`).
    public var snowTrees: [SnowSlides.Tree] = []
    /// Puddles on the way (`PuddleMesh`).
    public var puddles = MeshData()
    public init() {}
}

public enum SceneryChunk {
    public static let stationSpacing = 3.0
    /// How far the road ribbon floats above the terrain mesh (the mesh is coarser than the road).
    public static let roadLift: Float = 0.45

    /// Builds the scenery for the route between two distances. Returns `nil` while terrain heights along the road are
    /// not loaded yet. No plant, rock or animal stands on the `obstacles` (the other streets, the railways, the houses).
    /// `roadFrom`: from this distance along the route on the chunks are there (see `SceneryChunkData.usesRoadAt`).
    public static func build(route: LocalRoute, from start: Double, to end: Double, params: SceneryParams, flipV: Bool = true, landCover: LandCoverMap? = nil,
                             obstacles: GrassMesh.Obstacles? = nil, roadFrom: Double = .infinity, heightAt: (_ east: Double, _ north: Double) -> Double?) -> SceneryChunkData? {
        guard !route.isEmpty, end > start else { return nil }
        let base = Float(params.baseHeight)
        let surfaces = params.surfaces
        let treeline = SeasonRules.treeline(latitude: params.latitude)
        let snowLine = SeasonRules.snowLine(season: params.season, latitude: params.latitude)
        var data = SceneryChunkData()

        // MARK: Road and rails
        var stations: [RoadStation] = []
        var dropLeft: [Bool] = [], dropRight: [Bool] = []
        var pathAt: [Bool] = []
        // Where the route runs over a mapped bridge the road is levelled between the ground heights at the two ends of the bridge (the
        // elevation data follows the valley or the river under it), and gets a slab, parapets (the rails) and piers; through a mapped tunnel
        // it is levelled between the portals (`RoadLevels`).
        let levels = RoadLevels.make(route: route, landCover: landCover, from: start, to: end, heightAt: heightAt)
        var inTunnel: [Bool] = []
        // Pavements: the streets of the map with `sidewalk` tags that come near this stretch of the route.
        let walkways = (landCover?.sidewalkStreets ?? []).filter { street in
            street.points.contains { route.distanceToRoute(east: $0.x, north: $0.y, limit: 12) < 12 }
        }
        var walkLeft: [Bool] = [], walkRight: [Bool] = []
        var onBridge: [Bool] = [], ground: [Double] = []
        let first = Int((start / stationSpacing).rounded(.down))
        var k = first
        var lastDistance = -1.0
        while true {
            let d = min(Double(k) * stationSpacing, route.totalMeters)
            if d <= lastDistance { break }
            lastDistance = d
            let p = route.point(at: d)
            let t = route.tangent(at: d)                                 // east, north
            let sceneTangent = SIMD2<Float>(Float(t.x), Float(-t.y))      // x, z
            let rightEN = SIMD2<Double>(t.y, -t.x)                        // to the right, east and north
            guard let groundHeight = heightAt(p.x, p.y) else { return nil }
            let resolved = levels.resolve(at: d, ground: groundHeight)
            let half = Float(surfaces.width(at: d) / 2), roadLift = Float(surfaces.lift(at: d)), isPath = surfaces.isPath(at: d)
            let centre = resolved.height
            let bridged = resolved.mode == .bridge
            let tunnelled = resolved.mode == .tunnel
            let flat = bridged || tunnelled
            let leftHeight = flat ? centre : (heightAt(p.x - rightEN.x * Double(half), p.y - rightEN.y * Double(half)) ?? centre)
            let rightHeight = flat ? centre : (heightAt(p.x + rightEN.x * Double(half), p.y + rightEN.y * Double(half)) ?? centre)
            let outLeft = bridged ? centre - 10 : (tunnelled ? centre : (heightAt(p.x - rightEN.x * Double(half + 4), p.y - rightEN.y * Double(half + 4)) ?? centre))
            let outRight = bridged ? centre - 10 : (tunnelled ? centre : (heightAt(p.x + rightEN.x * Double(half + 4), p.y + rightEN.y * Double(half + 4)) ?? centre))
            func edge(_ h: Double) -> Float { Float(min(max(h, centre - 0.6), centre + 0.6)) - base + roadLift }
            stations.append(RoadStation(center: SIMD3(Float(p.x), Float(centre) - base + roadLift, Float(-p.y)),
                                        leftY: edge(leftHeight), rightY: edge(rightHeight), tangent: sceneTangent, halfWidth: half))
            pathAt.append(isPath)
            // A path has no guard rail beside a drop, only a handrail on a bridge.
            dropLeft.append(centre - outLeft > 3.5 && (!isPath || bridged))
            dropRight.append(centre - outRight > 3.5 && (!isPath || bridged))
            onBridge.append(bridged)
            inTunnel.append(tunnelled)
            let walk = (flat || isPath || walkways.isEmpty) ? SidewalkSides.none : SidewalkMesh.sides(at: p, direction: t, streets: walkways)
            walkLeft.append(walk.left && centre - outLeft <= 3.5)
            walkRight.append(walk.right && centre - outRight <= 3.5)
            ground.append(groundHeight)
            if Double(k) * stationSpacing >= end || d >= route.totalMeters { break }
            k += 1
        }
        guard stations.count >= 2 else { return nil }
        // One mesh per stretch of one surface (looked up in the middle of each 3 m piece).
        func distance(_ index: Int) -> Double { min(Double(first + index) * stationSpacing, route.totalMeters) }
        func look(_ index: Int) -> (surface: RoadSurface, snowy: Bool) {
            let surface = surfaces.surface(at: (distance(index) + distance(index + 1)) / 2)
            return (surface, SceneryRules.isSnowy(surface, altitude: Double(stations[index].center.y) + params.baseHeight, snowLine: snowLine,
                                                  inTunnel: inTunnel[index]))
        }
        // Pieces that lie on the road of an earlier pass.
        var isThere = [Bool](repeating: false, count: stations.count)
        for index in stations.indices where roadFrom < distance(index) {
            guard let pass = route.earlierPass(at: distance(index)), pass >= roadFrom else { continue }
            isThere[index] = true
        }
        func isDrawn(_ index: Int) -> Bool { !(isThere[index] && isThere[index + 1]) }
        for index in 0..<(stations.count - 1) where !isDrawn(index) {
            for place in [index, index + 1] { if let pass = route.earlierPass(at: distance(place)) { data.usesRoadAt = min(data.usesRoadAt ?? pass, pass) } }
        }
        var pieceStart = 0
        for index in 0..<(stations.count - 1) {
            guard isDrawn(index) else { pieceStart = index + 1; continue }
            let here = look(index)
            if index + 2 < stations.count, isDrawn(index + 1), look(index + 1) == here { continue }
            let mesh = RoadMesh.build(stations: Array(stations[pieceStart...(index + 1)]), startDistance: Float(Double(first + pieceStart) * stationSpacing),
                                      spacing: Float(stationSpacing), textureLength: RoadSurface.textureLength,
                                      shoulder: here.surface.isNatural ? Float(RouteSurfaces.pathLift) + 0.04 : 0, flipV: flipV)
            data.roads.append(.init(surface: here.surface, snowy: here.snowy, mesh: mesh))
            pieceStart = index + 1
        }

        // Arrows on the rider's lane before junctions.
        if let lanes = landCover?.turnLanes, !lanes.isEmpty {
            let near = lanes.filter { way in way.points.last.map { route.distanceToRoute(east: $0.x, north: $0.y, limit: 10) < 10 } ?? false }
            for arrow in LaneArrows.arrows(near, route: route) where arrow.along >= start && arrow.along < end {
                let index = min(max(Int(arrow.along / stationSpacing) - first, 0), stations.count - 1)
                // (Only on a road with lanes; an arrow over the end of the chunk is moved back onto it.)
                guard !pathAt[index], surfaces.surface(at: arrow.along) == .asphalt else { continue }
                var moved = arrow
                moved.along = min(arrow.along, end - LaneArrows.length)
                LaneArrows.add(moved, laneMiddle: Double(stations[index].halfWidth) / 2, into: &data.objects) { along, right in
                    let at = along / stationSpacing - Double(first), i = Int(at.rounded(.down))
                    guard i >= 0, i + 1 < stations.count else { return nil }
                    func point(_ s: RoadStation) -> SIMD3<Float> {
                        let r = SIMD3<Float>(-s.tangent.y, 0, s.tangent.x) / max(simd_length(s.tangent), 1e-6)
                        var p = s.center + r * Float(right)
                        p.y += ((right < 0 ? s.leftY : s.rightY) - s.center.y) * min(abs(Float(right)) / s.halfWidth, 1)
                        return p
                    }
                    return simd_mix(point(stations[i]), point(stations[i + 1]), SIMD3(repeating: Float(at - Double(i))))
                }
            }
        }

        // Slab under the levelled road and piers where the ground is far below.
        for index in 0..<(stations.count - 1) where onBridge[index] && onBridge[index + 1] && isDrawn(index) {
            let a = stations[index], b = stations[index + 1]
            let mid = SIMD3<Float>(0, -0.05 - BridgeMesh.slab / 2, 0)
            if pathAt[index] {
                // A footbridge: planks on two beams.
                data.objects.addBeam(from: a.center - SIMD3(0, 0.2, 0), to: b.center - SIMD3(0, 0.2, 0), width: 2 * a.halfWidth, height: 0.3,
                                     paletteIndex: ObjectPalette.Index.balconyWood)
                continue
            }
            data.objects.addBeam(from: a.center + mid, to: b.center + mid, width: 2 * a.halfWidth + 0.5, height: BridgeMesh.slab,
                                 paletteIndex: ObjectPalette.Index.wallConcrete)
        }
        // Pavements beside the road where the street it follows has them.
        for index in 0..<(stations.count - 1) {
            guard isDrawn(index) else { continue }
            if walkLeft[index] && walkLeft[index + 1] {
                SidewalkMesh.addStrip(from: stations[index], to: stations[index + 1], side: -1, roadHalfWidth: stations[index].halfWidth, into: &data.objects)
            }
            if walkRight[index] && walkRight[index + 1] {
                SidewalkMesh.addStrip(from: stations[index], to: stations[index + 1], side: 1, roadHalfWidth: stations[index].halfWidth, into: &data.objects)
            }
        }
        // The tube of a tunnel, its lamps, and a frame at each portal (not where a chunk merely starts or ends inside the tunnel).
        for index in 0..<(stations.count - 1) where inTunnel[index] && inTunnel[index + 1] && isDrawn(index) {
            TunnelMesh.addTube(from: stations[index], to: stations[index + 1], roadHalfWidth: stations[index].halfWidth, lamp: (first + index) % TunnelMesh.lampEvery == 0,
                               into: &data.objects)
        }
        for index in 0..<stations.count where inTunnel[index] {
            let entering = index > 0 && !inTunnel[index - 1]
            let leaving = index + 1 < stations.count && !inTunnel[index + 1]
            if entering || leaving { TunnelMesh.addPortal(at: stations[index], roadHalfWidth: stations[index].halfWidth, into: &data.objects) }
        }
        let pierEvery = max(Int((BridgeMesh.pierSpacing / stationSpacing).rounded()), 1)
        for index in 0..<stations.count where onBridge[index] && index % pierEvery == 0 {
            // Not at the ends of the bridge (the neighbours must be on the bridge too).
            guard index > 1, index + 2 < stations.count, onBridge[index - 2], onBridge[index + 2] else { continue }
            let s = stations[index]
            let bottom = s.center.y - 0.05 - BridgeMesh.slab
            let groundY = Float(ground[index]) - base
            guard bottom - groundY > 2, !pathAt[index] else { continue }
            let forward = SIMD3<Float>(s.tangent.x, 0, s.tangent.y) / max(simd_length(s.tangent), 1e-6)
            let right = SIMD3<Float>(-forward.z, 0, forward.x)
            data.objects.addOrientedBox(base: SIMD3(s.center.x, groundY - 0.3, s.center.z), right: right, forward: forward, halfRight: s.halfWidth * 0.8,
                                        halfForward: 0.55, height: bottom - groundY + 0.3, paletteIndex: ObjectPalette.Index.wallConcrete)
        }

        for side in [-1, 1] {
            let flags = side < 0 ? dropLeft : dropRight
            func railPoint(_ index: Int, lift: Float) -> SIMD3<Float> {
                let s = stations[index]
                let r = SIMD3<Float>(-s.tangent.y, 0, s.tangent.x) / max(simd_length(s.tangent), 1e-6)
                var point = s.center + r * Float(side) * (s.halfWidth + (pathAt[index] ? 0.05 : 0.5))
                point.y = (side < 0 ? s.leftY : s.rightY) + lift
                return point
            }
            for index in 0..<(stations.count - 1) where flags[index] && flags[index + 1] && isDrawn(index) {
                if pathAt[index] {
                    // The handrail of a footbridge.
                    let bottom = railPoint(index, lift: -0.1)
                    data.rails.addBeam(from: bottom, to: bottom + SIMD3<Float>(0, 1.2, 0), width: 0.09, height: 0.09, paletteIndex: ObjectPalette.Index.balconyWood)
                    for height: Float in [0.6, 1.1] {
                        data.rails.addBeam(from: railPoint(index, lift: height), to: railPoint(index + 1, lift: height), width: 0.07, height: 0.09,
                                           paletteIndex: ObjectPalette.Index.balconyWood)
                    }
                    continue
                }
                data.rails.addBeam(from: railPoint(index, lift: 0.7), to: railPoint(index + 1, lift: 0.7), width: 0.12, height: 0.3,
                                   paletteIndex: ObjectPalette.Index.rail)
                if index % 2 == 0 {
                    let bottom = railPoint(index, lift: 0)
                    data.rails.addBeam(from: bottom, to: bottom + SIMD3<Float>(0, 0.85, 0), width: 0.12, height: 0.12,
                                       paletteIndex: ObjectPalette.Index.post)
                }
            }
        }

        // `distant` is filled alongside `objects`: things that are the same in both are copied over (`share`), plants are written to both in
        // their own form and then passed over (`pass`).
        var sharedVertices = 0, sharedIndices = 0
        func pass() { (sharedVertices, sharedIndices) = (data.objects.positions.count, data.objects.indices.count) }
        func share() {
            data.distant.append(tailOf: data.objects, fromVertex: sharedVertices, fromIndex: sharedIndices)
            pass()
        }
        share()

        // MARK: Plants and rocks beside the road
        // Those of the obstacles that plants of this chunk can reach.
        let nearby = obstacles.flatMap { all -> GrassMesh.Obstacles? in
            guard let first = stations.first else { return nil }
            var low = SIMD2(Double(first.center.x), Double(-first.center.z)), high = low
            for s in stations { let p = SIMD2(Double(s.center.x), Double(-s.center.z)); low = simd_min(low, p); high = simd_max(high, p) }
            return all.near(low - 310, high + 310)
        }
        func isBlocked(_ p: SIMD2<Double>, _ margin: Double) -> Bool { nearby?.blocks(p, margin: margin) ?? false }

        func lateralPoint(_ s: Double, _ lateral: Double) -> SIMD2<Double> {
            let p = route.point(at: s), t = route.tangent(at: s)
            return SIMD2(p.x + t.y * lateral, p.y - t.x * lateral)
        }
        func slope(_ e: Double, _ n: Double) -> Double? {
            guard let a = heightAt(e + 4, n), let b = heightAt(e - 4, n), let c = heightAt(e, n + 4), let d = heightAt(e, n - 4) else { return nil }
            return atan(hypot((a - b) / 8, (c - d) / 8)) * 180 / .pi
        }
        /// A foot point on the drawn terrain: the terrain mesh lies `roadTrench` lower near the route, and on a slope an object of some width
        /// (`reach`, m) touches the ground only on its uphill side, so it is sunk by the rise across that width (at most 1.5 m per metre).
        func scenePoint(_ position: SIMD2<Double>, _ height: Double, sink: Float = 0.1, slopeDegrees: Double? = nil, reach: Float = 0) -> SIMD3<Float> {
            let trench = Float(surfaces.trench(route: route, east: position.x, north: position.y))
            let rise = slopeDegrees.map { Float(min(tan($0 * .pi / 180), 1.5)) * reach } ?? 0
            return SIMD3(Float(position.x), Float(height) - base - sink - trench - rise, Float(-position.y))
        }
        /// Half the width of the way at a distance along the route, and at the part of it nearest to a place (the widest within reach).
        func halfWidth(_ d: Double) -> Double { surfaces.width(at: d) / 2 }
        let density = min(max(params.density, 0.05), 1)
        let winter = params.season == .winter

        /// Notes what `add` puts into both meshes as one tree.
        func tree(_ foot: SIMD3<Float>, _ add: () -> Void) {
            let first = data.objects.positions.count, firstDistant = data.distant.positions.count
            add()
            data.trees.append(.init(vertices: first..<data.objects.positions.count, foot: foot.y))
            data.distantTrees.append(.init(vertices: firstDistant..<data.distant.positions.count, foot: foot.y))
        }
        func addConifer(_ foot: SIMD3<Float>, _ height: Float, _ radius: Float, full: Bool, lower: Int, upper: Int, rotation: Float) {
            if full, upper == ObjectPalette.Index.snow { data.snowTrees.append(.init(foot: foot, height: height, radius: radius)) }
            tree(foot) {
                PlantMesh.conifer(into: &data.objects, base: foot, height: height, radius: radius, full: full, lower: lower, upper: upper, rotation: rotation)
                if full {
                    PlantMesh.reducedConifer(into: &data.distant, base: foot, height: height, radius: radius, lower: lower, upper: upper, rotation: rotation)
                } else {
                    PlantMesh.conifer(into: &data.distant, base: foot, height: height, radius: radius, full: false, lower: lower, upper: upper, rotation: rotation)
                }
            }
        }
        /// The near trees that have leaves under them.
        var shedding: [(foot: SIMD3<Float>, height: Float, seed: UInt64)] = []
        func addBroadleaf(_ foot: SIMD3<Float>, _ height: Float, birch: Bool, seed: UInt64, full: Bool, inForest: Bool) {
            let blossom = Blossom.colours(season: params.season, birch: birch, altitude: Double(foot.y + base), treeline: treeline, inForest: inForest, seed: seed)
            let crown = blossom ?? (ObjectPalette.Index.leaf, ObjectPalette.Index.leafLight)
            if let blossom { data.leafTrees.append(.init(foot: foot, kind: blossom.0 == ObjectPalette.Index.blossomWhite ? .white : .pink)) }
            if params.season == .autumn {
                data.leafTrees.append(.init(foot: foot, kind: .leaves))
                if full { shedding.append((foot, height, seed)) }
            }
            tree(foot) {
                PlantMesh.broadleaf(into: &data.objects, base: foot, height: height, season: params.season, birch: birch, seed: seed, full: full, crown: crown)
                if full {
                    PlantMesh.reducedBroadleaf(into: &data.distant, base: foot, height: height, season: params.season, birch: birch, seed: seed, crown: crown)
                } else {
                    PlantMesh.broadleaf(into: &data.distant, base: foot, height: height, season: params.season, birch: birch, seed: seed, full: false, crown: crown)
                }
            }
        }

        // Trees: a jittered grid along and across the route (near: dense, full model; far: sparser, simple model).
        func trees(step: Double, lateralStart: Double, lateralEnd: Double, cell: Double, near: Bool, chance: Double) {
            var sIndex = Int((start / step).rounded(.up))
            while Double(sIndex) * step < end {
                let s = Double(sIndex) * step
                for side in [-1.0, 1.0] {
                    var lateralIndex = 0
                    while lateralStart + Double(lateralIndex) * cell < lateralEnd {
                        var random = DeterministicRandom(seed: DeterministicRandom.seed(sIndex, lateralIndex * 2 + (side > 0 ? 1 : 0), params.seed &+ (near ? 1 : 2)))
                        let lateral: Double = side * (lateralStart + (Double(lateralIndex) + random.unit()) * cell)
                        let along = s + random.unit() * step
                        let roll = random.unit()
                        let sizeRandom = random.unit(), colourRandom = random.unit(), rotation = random.unit()
                        lateralIndex += 1
                        guard abs(lateral) > halfWidth(along) + (surfaces.isPath(at: along) ? 1.8 : 3.5), roll < density else { continue }
                        let position = lateralPoint(along, lateral)
                        guard let h = heightAt(position.x, position.y), let steepness = slope(position.x, position.y) else { continue }
                        let land = landCover?.landClass(east: position.x, north: position.y) ?? LandClass.unknown
                        // Where the map was asked and shows no forest (town, meadow, park, field) only the map's own trees stand.
                        guard landCover?.allowsGuessedTrees(east: position.x, north: position.y) ?? land.allowsTrees else { continue }
                        let forestNoise = land == .forest ? 1.0 : ValueNoise.fbm(position.x / 90, position.y / 90, octaves: 2, seed: params.seed)
                        let probability = SceneryRules.treeProbability(altitude: h, slopeDegrees: steepness, forestNoise: forestNoise, treeline: treeline)
                        guard random.unit() < probability else { continue }
                        let kindRandom = random.unit()
                        let height = Float(SceneryRules.treeHeight(altitude: h, treeline: treeline, random: sizeRandom))
                        let radius = height * Float(SceneryRules.crownRadiusFactor(altitude: h, treeline: treeline))
                        // Never on or over the road, also where another leg of a hairpin passes close by. Branches may come close to a path.
                        guard route.distanceToRoute(east: position.x, north: position.y)
                                > halfWidth(along) + Double(radius) + (surfaces.isPath(at: along) ? 0.6 : 1.5), !isBlocked(position, 1) else { continue }
                        let foot = scenePoint(position, h, sink: 0.2, slopeDegrees: steepness, reach: radius * 0.15)
                        // Undergrowth: a bush beside some near trees (not far away, where it would not be seen).
                        if near, h < treeline + 100, random.unit() < 0.3, !isBlocked(position, Double(radius) * 0.9 + 1.2) {
                            let angle = Float(rotation) * 2 * .pi, offset = radius * Float(0.5 + 0.4 * colourRandom)
                            let size = Float(0.55 + 0.6 * sizeRandom)
                            let centre = foot + SIMD3<Float>(cos(angle) * offset, size * 0.4, sin(angle) * offset)
                            let second = colourRandom < 0.5 ? ObjectPalette.Index.leaf : ObjectPalette.Index.tuft
                            data.objects.addRock(center: centre, scale: SIMD3(size, size * 0.7, size),
                                                 seed: UInt64(truncatingIfNeeded: sIndex &* 53 &+ lateralIndex), paletteA: ObjectPalette.Index.bush, paletteB: second)
                            data.distant.addOctahedron(center: centre, scale: SIMD3(size, size * 0.7, size), paletteA: ObjectPalette.Index.bush, paletteB: second)
                        }
                        let mixNoise = ValueNoise.fbm(position.x / 70, position.y / 70, octaves: 2, seed: params.seed &+ 99)
                        // Leaves in the valleys, needles higher up (see `SceneryRules.broadleafShare`).
                        if kindRandom < SceneryRules.broadleafShare(altitude: h, treeline: treeline, mixNoise: mixNoise) {
                            addBroadleaf(foot, height * 0.72, birch: colourRandom < 0.3, seed: UInt64(truncatingIfNeeded: sIndex &* 7919 &+ lateralIndex), full: near, inForest: true)
                            continue
                        }
                        let larch = winter ? false : (params.season == .autumn ? (h > treeline - 350 && colourRandom < 0.5)
                                                                              : colourRandom < SceneryRules.larchShare(altitude: h, treeline: treeline))
                        let snowCap = winter || h > snowLine - 100
                        let lower = larch ? ObjectPalette.Index.larch : (colourRandom < 0.33 ? ObjectPalette.Index.coniferDark : ObjectPalette.Index.coniferMid)
                        let upper = larch ? ObjectPalette.Index.larch : (snowCap ? ObjectPalette.Index.snow : ObjectPalette.Index.coniferLight)
                        addConifer(foot, height, radius, full: near, lower: lower, upper: upper, rotation: Float(rotation) * 2 * .pi)
                    }
                }
                sIndex += 1
            }
        }
        trees(step: 8, lateralStart: 0, lateralEnd: 64, cell: 8, near: true, chance: 1)
        trees(step: 14, lateralStart: 64, lateralEnd: 264, cell: 14, near: false, chance: 1)

        // Trees that the map knows (single trees, rows along streets and fields): each one belongs to the chunk of the nearest part of the route.
        if let mapped = landCover?.trees, !mapped.isEmpty, let minX = stations.map({ $0.center.x }).min(), let maxX = stations.map({ $0.center.x }).max(),
           let minZ = stations.map({ $0.center.z }).min(), let maxZ = stations.map({ $0.center.z }).max() {
            let reach = 300.0
            let lastChunk = end >= route.totalMeters
            for tree in mapped {
                let x = tree.position.x, y = tree.position.y
                guard x > Double(minX) - reach, x < Double(maxX) + reach, -y > Double(minZ) - reach, -y < Double(maxZ) + reach else { continue }
                guard let near = route.nearest(east: x, north: y, limit: reach), near.along >= start, near.along < end || (lastChunk && near.along <= end) else { continue }
                var random = DeterministicRandom(seed: DeterministicRandom.seed(Int(x * 10), Int(y * 10), params.seed &+ 11))
                let sizeRandom = random.unit(), kindRandom = random.unit(), rotation = random.unit(), colourRandom = random.unit()
                let height = Float(tree.height.map { min(max($0, 3), 40) } ?? (7 + sizeRandom * 8))
                guard let h = heightAt(x, y) else { continue }
                let radius = height * Float(SceneryRules.crownRadiusFactor(altitude: h, treeline: treeline))
                guard near.distance > halfWidth(near.along) + Double(radius) * (surfaces.isPath(at: near.along) ? 0.6 : 1) + 1.5, !isBlocked(tree.position, 0) else { continue }
                let foot = scenePoint(tree.position, h, sink: 0.2, slopeDegrees: slope(x, y), reach: radius * 0.15)
                let broadleaf = tree.needleLeaved.map { !$0 } ?? (kindRandom < SceneryRules.broadleafShare(altitude: h, treeline: treeline, mixNoise: 0.5))
                let full = near.distance < 70
                if broadleaf {
                    addBroadleaf(foot, height * 0.8, birch: colourRandom < 0.2, seed: UInt64(truncatingIfNeeded: Int(x * 10) &* 31 &+ Int(y * 10)), full: full,
                                 inForest: landCover?.landClass(east: x, north: y) == .forest)
                } else {
                    let snowCap = winter || h > snowLine - 100
                    addConifer(foot, height, radius, full: full,
                                      lower: colourRandom < 0.33 ? ObjectPalette.Index.coniferDark : ObjectPalette.Index.coniferMid,
                                      upper: snowCap ? ObjectPalette.Index.snow : ObjectPalette.Index.coniferLight, rotation: Float(rotation) * 2 * .pi)
                }
            }
        }

        pass()

        // Roadside marker posts every 24 m (white with a red top), except where a guard rail runs and in tunnels.
        let firstStationDistance = Double(first) * stationSpacing
        var postIndex = Int((start / 24).rounded(.up))
        while Double(postIndex) * 24 < end {
            let d = Double(postIndex) * 24
            let stationIndex = Int(((d - firstStationDistance) / stationSpacing).rounded())
            postIndex += 1
            guard stationIndex >= 0, stationIndex < stations.count, !pathAt[stationIndex], !isThere[stationIndex], !inTunnel[stationIndex] else { continue }
            for side in [-1.0, 1.0] {
                if side < 0 ? dropLeft[stationIndex] : dropRight[stationIndex] { continue }
                let position = lateralPoint(d, side * (halfWidth(d) + 0.7))
                guard let h = heightAt(position.x, position.y) else { continue }
                let foot = scenePoint(position, h, sink: 0.05)
                data.objects.addBeam(from: foot, to: foot + SIMD3<Float>(0, 0.75, 0), width: 0.09, height: 0.09, paletteIndex: ObjectPalette.Index.postWhite)
                data.objects.addBeam(from: foot + SIMD3<Float>(0, 0.75, 0), to: foot + SIMD3<Float>(0, 1.0, 0), width: 0.09, height: 0.09, paletteIndex: ObjectPalette.Index.postRed)
                data.objects.addBeam(from: foot + SIMD3<Float>(0, 0.8, 0), to: foot + SIMD3<Float>(0, 0.95, 0), width: 0.1, height: 0.1, paletteIndex: ObjectPalette.Index.reflector)
            }
        }

        // Kilometre signs: a big board on the right of the road at every full kilometre of the course, turned towards the oncoming rider.
        var kilometre = max(Int((start / 1000).rounded(.up)), 1)
        while Double(kilometre) * 1000 < end {
            let d = Double(kilometre) * 1000
            let number = kilometre
            kilometre += 1
            let stationIndex = Int(((d - firstStationDistance) / stationSpacing).rounded())
            guard stationIndex >= 0, stationIndex < stations.count, !dropRight[stationIndex] else { continue }
            let position = lateralPoint(d, halfWidth(d) + (pathAt[stationIndex] ? 2.6 : 4.0))
            guard let h = heightAt(position.x, position.y), landCover?.landClass(east: position.x, north: position.y) != .water else { continue }
            let t = route.tangent(at: d)
            // East/north: towards the road is (-t.y, t.x), back towards the rider is -t.
            let toward = SIMD2<Double>(-t.y, t.x) * 0.4 + SIMD2<Double>(-t.x, -t.y) * 0.9
            let unit = toward / max(hypot(toward.x, toward.y), 1e-6)
            KilometreSign.build(into: &data.objects, base: scenePoint(position, h, sink: 0.05, slopeDegrees: slope(position.x, position.y), reach: 0.2),
                                 facing: SIMD2(Float(unit.x), Float(-unit.y)), number: number)
        }

        // The finish: where the route ends, a chequered line across the road and a big banner on two posts over it.
        let finishDistance = route.totalMeters
        if finishDistance > start, finishDistance <= end, let last = stations.last, inTunnel.last != true {
            let half = last.halfWidth
            let offset = Double(FinishGate.postOffset(halfRoad: half))
            let leftPost = lateralPoint(finishDistance, -offset), rightPost = lateralPoint(finishDistance, offset)
            if let leftGround = heightAt(leftPost.x, leftPost.y), let rightGround = heightAt(rightPost.x, rightPost.y) {
                var slopeAlong: Float = 0
                if stations.count >= 2 {
                    let before = stations[stations.count - 2]
                    let run = hypot(last.center.x - before.center.x, last.center.z - before.center.z)
                    if run > 0.5 { slopeAlong = (last.center.y - before.center.y) / run }
                }
                FinishGate.build(into: &data.objects, centre: last.center, along: last.tangent, halfRoad: half, leftY: last.leftY, rightY: last.rightY,
                                 slopeAlong: slopeAlong, leftFoot: scenePoint(leftPost, leftGround, sink: 0.1).y,
                                 rightFoot: scenePoint(rightPost, rightGround, sink: 0.1).y)
            }
        }

        share()

        // Stones, roots, logs, ferns, marks: only in the near form, they are not seen from 200 m.
        for index in 0..<(stations.count - 1) where pathAt[index] && !onBridge[index] && !inTunnel[index] && isDrawn(index) {
            // (A chunk may start with the piece that the one before ended with.)
            guard distance(index) >= start - 0.01, distance(index) < end - 0.01 else { continue }
            let here = look(index)
            if !here.snowy {
                PuddleMesh.add(surface: here.surface, from: stations[index], to: stations[index + 1], index: first + index, seed: params.seed, wet: params.isWet,
                               into: &data.puddles)
            }
            TrailMesh.add(surface: here.surface, from: stations[index], to: stations[index + 1], index: first + index, seed: params.seed, density: density,
                          snowy: here.snowy, into: &data.objects) { across, share in
                let position = lateralPoint(distance(index) + (distance(index + 1) - distance(index)) * Double(share), Double(across))
                guard route.distanceToRoute(east: position.x, north: position.y) > Double(stations[index].halfWidth) else { return nil }
                return heightAt(position.x, position.y).map { scenePoint(position, $0, sink: 0) }
            }
        }
        pass()

        // Street lamps are not guessed: the ones the map has are drawn from the detail data (`FurnitureMesh`).

        // Grass tufts and flowers close to the road.
        var sIndex = Int((start / 4).rounded(.up))
        while Double(sIndex) * 4 < end {
            let s = Double(sIndex) * 4
            for side in [-1.0, 1.0] {
                for cellIndex in 0..<13 {
                    var random = DeterministicRandom(seed: DeterministicRandom.seed(sIndex, cellIndex * 2 + (side > 0 ? 1 : 0), params.seed &+ 3))
                    let lateral: Double = side * (halfWidth(s) + (surfaces.isPath(at: s) ? 0.3 : 0.8) + (Double(cellIndex) + random.unit()) * 3)
                    let along = s + random.unit() * 4
                    let roll = random.unit(), kind = random.unit(), sizeRandom = random.unit(), rotation = random.unit()
                    guard roll < density else { continue }
                    let position = lateralPoint(along, lateral)
                    guard let h = heightAt(position.x, position.y), let steepness = slope(position.x, position.y) else { continue }
                    guard (landCover?.landClass(east: position.x, north: position.y) ?? LandClass.unknown).allowsGrass else { continue }
                    let cover = SceneryRules.meadowCover(altitude: h, slopeDegrees: steepness, treeline: treeline, snowLine: snowLine)
                    // Meadows of flowers: patches (some 10 m across) in one or two colours, much denser than the single flowers elsewhere.
                    let flowerSeason = params.season == .spring || params.season == .summer
                    let meadow = flowerSeason ? ValueNoise.fbm(position.x / 14, position.y / 14, octaves: 2, seed: params.seed &+ 55) : 0
                    let inMeadow = meadow > 0.56
                    guard random.unit() < cover * (inMeadow ? 0.95 : 0.6) else { continue }
                    guard route.distanceToRoute(east: position.x, north: position.y) > halfWidth(along) + (surfaces.isPath(at: along) ? 0.15 : 0.4), !isBlocked(position, 0) else { continue }
                    let foot = scenePoint(position, h, sink: 0.05)
                    if kind > 0.93, h < treeline + 150, !inMeadow {
                        let size = Float(0.45 + sizeRandom * 0.7)
                        guard route.distanceToRoute(east: position.x, north: position.y) > halfWidth(along) + Double(size) + 0.8, !isBlocked(position, Double(size)) else { continue }
                        let colours = h > treeline - 200 ? (ObjectPalette.Index.coniferDark, ObjectPalette.Index.coniferMid)
                                                         : (ObjectPalette.Index.bush, ObjectPalette.Index.leaf)
                        let centre = foot + SIMD3<Float>(0, size * 0.45, 0), scale = SIMD3(size, size * 0.7, size)
                        data.objects.addRock(center: centre, scale: scale, seed: UInt64(truncatingIfNeeded: sIndex &* 31 &+ cellIndex),
                                             paletteA: colours.0, paletteB: colours.1)
                        data.distant.addOctahedron(center: centre, scale: scale, paletteA: colours.0, paletteB: colours.1)
                        continue
                    }
                    if inMeadow, kind < 0.8 {
                        // One colour per patch (a second one in a few flowers), a green tuft under a bunch of five blooms.
                        let patch = ValueNoise.fbm(position.x / 40, position.y / 40, octaves: 1, seed: params.seed &+ 77)
                        let colours = [ObjectPalette.Index.flowerYellow, ObjectPalette.Index.flowerWhite, ObjectPalette.Index.flowerBlue,
                                       ObjectPalette.Index.flowerPink, ObjectPalette.Index.flowerRed]
                        let patchColour = colours[min(Int(patch * Double(colours.count)), colours.count - 1)]
                        data.objects.addCone(base: foot, radius: 0.2, height: 0.3, sides: 4, rotation: Float(rotation) * 3, paletteIndex: ObjectPalette.Index.tuft, bottom: false)
                        data.distant.addCone(base: foot, radius: 0.2, height: 0.5, sides: 3, rotation: Float(rotation) * 3, paletteIndex: patchColour, bottom: false)
                        for bloom in 0..<5 {
                            let angle = Float(rotation) * 6 + Float(bloom) * 1.3
                            let reach = 0.08 + 0.2 * Float((bloom * 37 + cellIndex * 11) % 10) / 10
                            let colour = (bloom + sIndex) % 7 == 0 ? ObjectPalette.Index.flowerWhite : patchColour
                            data.objects.addCone(base: foot + SIMD3<Float>(cos(angle) * reach, 0, sin(angle) * reach), radius: 0.07,
                                                 height: 0.32 + 0.2 * Float((bloom * 13 + cellIndex) % 5) / 5 + Float(sizeRandom) * 0.1, sides: 3,
                                                 rotation: angle, paletteIndex: colour, bottom: false)
                        }
                    } else if flowerSeason, kind < 0.25 {
                        let colour = [ObjectPalette.Index.flowerYellow, ObjectPalette.Index.flowerPink, ObjectPalette.Index.flowerWhite][Int(sizeRandom * 2.99)]
                        data.objects.addCone(base: foot, radius: 0.12, height: 0.4 + Float(sizeRandom) * 0.2, sides: 4,
                                             rotation: Float(rotation) * 3, paletteIndex: colour, bottom: false)
                        data.distant.addCone(base: foot, radius: 0.12, height: 0.4 + Float(sizeRandom) * 0.2, sides: 3,
                                             rotation: Float(rotation) * 3, paletteIndex: colour, bottom: false)
                    } else {
                        // A clump of three blades of different height (tall grass beside the road).
                        let tuftHeight = 0.4 + Float(sizeRandom) * 0.5
                        let colour = kind > 0.6 ? ObjectPalette.Index.tuftLight : ObjectPalette.Index.tuft
                        data.distant.addCone(base: foot, radius: 0.28, height: tuftHeight, sides: 3, rotation: Float(rotation) * 3, paletteIndex: colour, bottom: false)
                        data.objects.addCone(base: foot, radius: 0.18 + Float(sizeRandom) * 0.14, height: tuftHeight, sides: 4,
                                             rotation: Float(rotation) * 3, paletteIndex: colour, bottom: false)
                        data.objects.addCone(base: foot + SIMD3<Float>(0.14, 0, 0.1), radius: 0.14, height: tuftHeight * 0.7, sides: 3,
                                             rotation: Float(rotation) * 5, paletteIndex: ObjectPalette.Index.tuftLight, bottom: false)
                        data.objects.addCone(base: foot + SIMD3<Float>(-0.12, 0, 0.12), radius: 0.12, height: tuftHeight * 1.2, sides: 3,
                                             rotation: Float(rotation) * 2, paletteIndex: ObjectPalette.Index.tuft, bottom: false)
                    }
                }
            }
            sIndex += 1
        }

        pass()

        // Leaves on the ground under the trees in autumn, also on the way (not in `distant`: too small to be seen from there).
        for tree in shedding {
            for leaf in FieldLife.fallen(height: tree.height, seed: tree.seed &+ 71) {
                let position = SIMD2(Double(tree.foot.x), Double(-tree.foot.z)) + leaf.offset
                if let near = route.nearest(east: position.x, north: position.y, limit: 12), near.distance < halfWidth(near.along) + 0.15 {
                    // On the way only some stay, flat on its surface (which is straight from edge to edge).
                    let place = (near.along - Double(first) * stationSpacing) / stationSpacing, index = Int(place.rounded(.down))
                    guard leaf.lift < 0.45, near.distance < halfWidth(near.along) - 0.1, index >= 0, index + 1 < stations.count, !inTunnel[index] else { continue }
                    let share = Float(place) - Float(index), a = stations[index], b = stations[index + 1], tangent = route.tangent(at: near.along), middle = route.point(at: near.along)
                    let side = Float(simd_dot(position - middle, SIMD2(tangent.y, -tangent.x))), across = min(max(0.5 + side / (2 * a.halfWidth), 0), 1)
                    let left = a.leftY + (b.leftY - a.leftY) * share, right = a.rightY + (b.rightY - a.rightY) * share
                    FieldLife.addLeaf(at: SIMD3(Float(position.x), left + (right - left) * across + 0.02, Float(-position.y)), turn: leaf.turn, size: leaf.size, tilt: 0.05, isLight: leaf.isLight, into: &data.objects)
                } else if let h = heightAt(position.x, position.y), landCover?.landClass(east: position.x, north: position.y) != .water {
                    FieldLife.addLeaf(at: scenePoint(position, h, sink: -0.04 - leaf.lift * 0.14), turn: leaf.turn, size: leaf.size, tilt: 0.3, isLight: leaf.isLight, into: &data.objects)
                }
            }
        }
        pass()

        // Herds and bales on meadows and fields.
        func addAnimal(isCow: Bool, foot: SIMD3<Float>, place: FieldLife.Place) {
            func add(_ mesh: inout MeshData) {
                if isCow { FieldLife.addCow(at: foot, turn: place.turn, pick: place.pick, isLying: place.isLying, into: &mesh) } else {
                    FieldLife.addSheep(at: foot, turn: place.turn, pick: place.pick, isLying: place.isLying, into: &mesh)
                }
            }
            if params.movesHerds, !place.isLying {
                data.herds.append(.init(isCow: isCow, foot: foot, turn: place.turn, pick: place.pick))
                let from = data.distant.indices.count
                add(&data.distant)
                data.movingIndices.append(from..<data.distant.indices.count)
            } else { add(&data.objects) }
        }
        for piece in Int((start / FieldLife.spacing).rounded(.up))..<max(Int((end / FieldLife.spacing).rounded(.up)), Int((start / FieldLife.spacing).rounded(.up))) {
            for (number, side) in [-1.0, 1.0].enumerated() {
                var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, number, params.seed &+ 500))
                let s = min(Double(piece) * FieldLife.spacing + random.range(10, 90), route.totalMeters), middle = lateralPoint(s, side * (halfWidth(s) + random.range(24, 62)))
                guard let land = landCover?.landClass(east: middle.x, north: middle.y), let kind = FieldLife.kind(piece: piece, side: number, land: land, season: params.season, seed: params.seed) else { continue }
                for place in FieldLife.places(kind, middle: middle, piece: piece, side: number, seed: params.seed) {
                    let p = place.position
                    guard landCover?.landClass(east: p.x, north: p.y) == land, let h = heightAt(p.x, p.y), h < min(treeline + 350, snowLine - 100), let steepness = slope(p.x, p.y),
                          steepness < (kind == .bales ? 9 : FieldLife.steepest), route.distanceToRoute(east: p.x, north: p.y) > halfWidth(s) + FieldLife.clearance, !isBlocked(p, 1.2) else { continue }
                    let foot = scenePoint(p, h, sink: 0.03, slopeDegrees: steepness, reach: 0.35)
                    switch kind {
                    case .cows, .sheep: addAnimal(isCow: kind == .cows, foot: foot, place: place)
                    case .bales: FieldLife.addBale(at: foot, turn: place.turn, isWrapped: land == .meadow && piece % 2 == 0, into: &data.objects)
                    }
                }
            }
        }
        share()

        // Boulders near the road, and big rocks on steep slopes further out.
        var rockIndex = Int((start / 12).rounded(.up))
        while Double(rockIndex) * 12 < end {
            let s = Double(rockIndex) * 12
            for side in [-1.0, 1.0] {
                for cellIndex in 0..<10 {
                    var random = DeterministicRandom(seed: DeterministicRandom.seed(rockIndex, cellIndex * 2 + (side > 0 ? 1 : 0), params.seed &+ 4))
                    let near = cellIndex < 5
                    let nearOffset: Double = halfWidth(s) + 1.5 + (Double(cellIndex) + random.unit()) * 6
                    let farOffset: Double = 36 + (Double(cellIndex - 5) + random.unit()) * 40
                    let lateral: Double = side * (near ? nearOffset : farOffset)
                    let along = s + random.unit() * 12
                    let roll = random.unit(), sizeRandom = random.unit(), flat = random.unit()
                    guard roll < density else { continue }
                    let position = lateralPoint(along, lateral)
                    guard let h = heightAt(position.x, position.y), let steepness = slope(position.x, position.y) else { continue }
                    guard landCover?.landClass(east: position.x, north: position.y) != .water else { continue }
                    if near {
                        guard random.unit() < 0.2 else { continue }
                        let size = Float(0.4 + sizeRandom * 1.2)
                        guard route.distanceToRoute(east: position.x, north: position.y) > halfWidth(along) + Double(size) + 0.5, !isBlocked(position, Double(size)) else { continue }
                        data.objects.addRock(center: scenePoint(position, h, sink: 0, slopeDegrees: steepness, reach: size * 0.5) + SIMD3<Float>(0, size * 0.3, 0),
                                             scale: SIMD3(size, size * Float(0.5 + flat * 0.4), size * 0.9), seed: random.next(),
                                             paletteA: ObjectPalette.Index.rock, paletteB: ObjectPalette.Index.rockDark)
                    } else if steepness > 34, random.unit() < 0.45 {
                        let size = Float(2 + sizeRandom * 5)
                        guard route.distanceToRoute(east: position.x, north: position.y) > halfWidth(along) + Double(size) + 1, !isBlocked(position, Double(size)) else { continue }
                        data.objects.addRock(center: scenePoint(position, h, sink: 0, slopeDegrees: steepness, reach: size * 0.5) + SIMD3<Float>(0, size * 0.2, 0),
                                             scale: SIMD3(size, size * Float(0.6 + flat * 0.5), size), seed: random.next(),
                                             paletteA: ObjectPalette.Index.rockDark, paletteB: ObjectPalette.Index.rock)
                    }
                }
            }
            rockIndex += 1
        }
        share()
        return data
    }
}

public enum PlantMesh {
    /// The blobs of a near crown: direction, distance from the trunk and size as fractions of the crown radius, height as a fraction of the tree.
    static let crownBlobs: [(angle: Float, out: Float, up: Float, size: Float)] = [(0.4, 0.62, 0.80, 0.62), (2.5, 0.60, 0.74, 0.58), (4.4, 0.64, 0.86, 0.56),
                                                                                   (1.4, 0.30, 1.0, 0.55), (3.3, 0.85, 0.62, 0.46), (5.4, 0.80, 0.66, 0.44),
                                                                                   (1.9, 0.78, 0.92, 0.40)]

    /// A stylised conifer: near (`full`) a trunk, six tiers of drooping branches with ragged, star-shaped rims, faces that alternate between
    /// two greens (clumps of needles) and a spire; far away one cone.
    public static func conifer(into mesh: inout MeshData, base: SIMD3<Float>, height: Float, radius: Float, full: Bool, lower: Int, upper: Int,
                               rotation: Float) {
        typealias Index = ObjectPalette.Index
        if full {
            // The second green of a tier: one step lighter (the lightest steps back to the middle one).
            func partner(_ index: Int) -> Int {
                switch index {
                case Index.coniferDark: return Index.coniferMid
                case Index.coniferMid: return Index.coniferLight
                case Index.coniferLight: return Index.coniferMid
                default: return index
                }
            }
            mesh.addCone(base: base, radius: radius * 0.09, height: height * 0.25, sides: 5, rotation: rotation, paletteIndex: Index.trunk, bottom: false)
            // start and height as fractions of the tree, radius as a fraction of the crown radius, number of branch tips
            let tiers: [(start: Float, radius: Float, height: Float, tips: Int)] = [(0.10, 1.00, 0.26, 6), (0.22, 0.88, 0.24, 6), (0.34, 0.74, 0.23, 5),
                                                                                    (0.46, 0.60, 0.22, 5), (0.58, 0.46, 0.21, 5), (0.70, 0.32, 0.20, 4)]
            for (index, tier) in tiers.enumerated() {
                let colour = index >= 4 ? upper : lower
                addTier(into: &mesh, base: base + SIMD3<Float>(0, height * tier.start, 0), radius: radius * tier.radius, height: height * tier.height,
                        tips: tier.tips, rotation: rotation + Float(index) * 0.7, droop: height * 0.035,
                        paletteA: colour, paletteB: colour == Index.snow ? Index.snow : partner(colour), underside: index == 0 ? Index.coniferDark : nil)
            }
            // The spire.
            mesh.addCone(base: base + SIMD3<Float>(0, height * 0.86, 0), radius: radius * 0.1, height: height * 0.14, sides: 4, rotation: rotation,
                         paletteIndex: upper, bottom: false)
        } else {
            mesh.addCone(base: base + SIMD3<Float>(0, height * 0.1, 0), radius: radius * 0.8, height: height * 0.9, sides: 6, rotation: rotation,
                         paletteIndex: upper == Index.snow ? lower : upper, bottom: false)
        }
    }

    /// One tier of branches: a cone whose rim has `tips` drooping points with notches between them. The faces alternate between the two colours.
    static func addTier(into mesh: inout MeshData, base: SIMD3<Float>, radius: Float, height: Float, tips: Int, rotation: Float, droop: Float,
                        paletteA: Int, paletteB: Int, underside: Int?) {
        let apex = base + SIMD3<Float>(0, height, 0)
        let inside = base + SIMD3<Float>(0, height * 0.3, 0)
        var ring: [SIMD3<Float>] = []
        for i in 0..<(tips * 2) {
            let angle = rotation + .pi * Float(i) / Float(tips)
            let isTip = i % 2 == 0
            let r = isTip ? radius : radius * 0.62
            ring.append(base + SIMD3<Float>(cos(angle) * r, isTip ? -droop : droop * 0.3, sin(angle) * r))
        }
        for i in 0..<ring.count {
            mesh.addFlatTriangle(apex, ring[i], ring[(i + 1) % ring.count], uv: ObjectPalette.uv(i % 2 == 0 ? paletteA : paletteB), awayFrom: inside)
        }
        if let underside {
            let centre = base + SIMD3<Float>(0, droop * 0.3, 0)
            for i in 0..<ring.count {
                mesh.addFlatTriangle(centre, ring[i], ring[(i + 1) % ring.count], uv: ObjectPalette.uv(underside), awayFrom: apex)
            }
        }
    }

    /// A broadleaf tree (beech, birch): a trunk with a flared foot and branches, and near (`full`) a crown of five lumpy blobs in two greens
    /// (a dark underside, light tops); far away one blob. Bare branches in winter.
    public static func broadleaf(into mesh: inout MeshData, base: SIMD3<Float>, height: Float, season: LiveSeason, birch: Bool, seed: UInt64, full: Bool,
                                 crown: (Int, Int) = (ObjectPalette.Index.leaf, ObjectPalette.Index.leafLight)) {
        typealias Index = ObjectPalette.Index
        let trunkColour = birch ? Index.birch : Index.trunk
        let crownRadius = height * 0.34
        mesh.addCone(base: base, radius: height * 0.03, height: height * 0.62, sides: 5, rotation: Float(seed % 7), paletteIndex: trunkColour, bottom: false)
        if full {
            // A flared foot.
            mesh.addCone(base: base, radius: height * 0.055, height: height * 0.1, sides: 5, rotation: Float(seed % 5), paletteIndex: trunkColour, bottom: false)
        }
        if season == .winter {
            for i in 0..<(full ? 5 : 3) {
                let angle = Float(i) * 2.1 + Float(seed % 5)
                let tip = base + SIMD3<Float>(cos(angle) * crownRadius * 0.8, height * (0.9 + 0.05 * Float(i % 2)), sin(angle) * crownRadius * 0.8)
                mesh.addBeam(from: base + SIMD3<Float>(0, height * 0.5, 0), to: tip, width: 0.1, height: 0.1, paletteIndex: trunkColour)
            }
            return
        }
        mesh.addRock(center: base + SIMD3<Float>(0, height * 0.68, 0), scale: SIMD3(crownRadius, crownRadius * 0.85, crownRadius), seed: seed,
                     paletteA: crown.0, paletteB: crown.1)
        guard full else { return }
        // Branches into the crown and the blobs on them.
        for (index, blob) in crownBlobs.enumerated() {
            let angle = blob.angle + Float(seed % 6) * 0.5
            let centre = base + SIMD3<Float>(cos(angle) * crownRadius * blob.out, height * blob.up, sin(angle) * crownRadius * blob.out)
            mesh.addBeam(from: base + SIMD3<Float>(0, height * 0.52, 0), to: centre - SIMD3<Float>(0, crownRadius * 0.2, 0), width: height * 0.035, height: height * 0.035,
                         paletteIndex: trunkColour)
            mesh.addRock(center: centre, scale: SIMD3(crownRadius * blob.size, crownRadius * blob.size * 0.85, crownRadius * blob.size), seed: seed &+ UInt64(index + 1),
                         paletteA: index % 2 == 0 ? crown.1 : crown.0, paletteB: index % 2 == 0 ? crown.0 : crown.1)
        }
    }
}
