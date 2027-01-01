// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: the ride's road, other roads, stairs.
extension PlaygroundScene {
    /// The road levels around the rider: bridges and tunnels the route follows, found again when the map or the terrain changed or the rider
    /// has moved 1 km on. Sets the dimming of the sun inside a tunnel.
    func updateRoadLevels(route: LocalRoute) {
        let bridges = landCover?.bridges.count ?? 0, tunnels = landCover?.tunnels.count ?? 0, tiles = tilesArrived
        var unchanged = false
        if let key = roadLevelsKey { unchanged = key.bridges == bridges && key.tunnels == tunnels && key.tiles == tiles && abs(key.centre - distance) < 1000 }
        if !unchanged {
            roadLevelsKey = (bridges, tunnels, tiles, distance)
            if bridges + tunnels == 0 { roadLevels = RoadLevels() } else {
                let sampler = self.sampler
                roadLevels = RoadLevels.make(route: route, landCover: landCover, from: distance - 500, to: distance + 1500) { east, north in
                    sampler?.height(east: east, north: north)
                }
                renewTunnelGround()
            }
        }
        let dark = roadLevels.darkness(at: distance)
        if abs(dark - tunnelDark) > 0.01 {
            tunnelDark = dark
            sun.light.intensity = currentSunIntensity(flash: lastFlash)
        }
    }

    /// Tiles whose ground was cut for other tunnels than those known now (the map or the heights of a portal came later) are built again.
    func renewTunnelGround() {
        guard let route, let frame, let sampler else { return }
        for span in roadLevels.spans {
            guard let key = TunnelCut.Key(span, surfaces: surfaces) else { continue }
            let a = route.point(at: span.range.lowerBound), b = route.point(at: span.range.upperBound)
            // (With coarse heights at a portal the finest ones are still to come, or are gone because it is far away.)
            guard sampler.nearHeight(east: a.x, north: a.y) == span.startGround, sampler.nearHeight(east: b.x, north: b.y) == span.endGround else { continue }
            for id in route.tiles(from: span.range.lowerBound, to: span.range.upperBound, frame: frame, zoom: 14, sampleEvery: 10) {
                if let cut = terrainTunnels[id], !cut.contains(key) { staleTerrain.insert(id) }
            }
        }
    }

    // MARK: The surface of the ride's way

    /// Finds out in the background which ways of the map the route follows in some 1 km pieces (again when more of the map has arrived: a piece uses the
    /// ways of its neighbours too, and the forest of the land cover makes forest floor of an earth path).
    func matchWays(pieces: [Int]) {
        guard let route else { return }
        let count = OSMDetails.count(route: route), perPiece = Int(OSMDetails.length / RouteSurfaces.sampleSpacing)
        let total = Int((route.totalMeters / RouteSurfaces.sampleSpacing).rounded(.up))
        let penalty = model.sport == .cycling ? 4.0 : 1.5
        let land = landCover, serial = courseSerial
        var jobs: [(piece: Int, range: Range<Int>, ways: [RideWay])] = []
        for j in pieces where j >= 0 && j < count && j * perPiece < total {
            // The detail answer knows every way, the land window only those with a surface.
            let window = windowWays[OSMWindows.index(atDistance: (Double(j) + 0.5) * OSMDetails.length, route: route)] ?? []
            let near = [j - 1, j, j + 1].compactMap { detailWays[$0] }.flatMap { $0 }
            let ways = detailWays[j] != nil ? near : window + near
            guard !ways.isEmpty else { continue }
            jobs.append((j, (j * perPiece)..<min((j + 1) * perPiece, total), ways))
        }
        guard !jobs.isEmpty else { return }
        let work = jobs
        Task {
            let found = await Task.detached(priority: .userInitiated) { () -> [(Int, [RouteSurfaces.Sample?])] in
                work.map { job in
                    (job.piece, RideWayMatcher.samples(route: route, indices: job.range, ways: job.ways, pathPenalty: penalty) {
                        land?.landClass(east: $0.x, north: $0.y) ?? .unknown
                    })
                }
            }.value
            guard serial == self.courseSerial else { return }
            for (piece, samples) in found { self.waySamples[piece] = samples }
            self.assembleSurfaces(rebuild: true)
        }
    }

    /// Puts the matched pieces together. With `rebuild`, the road chunks whose way looks different now and the fine terrain whose cut under the
    /// way has changed are built again, and the map objects beside them (a street that crosses a path runs on, one that meets a road gets a patch).
    func assembleSurfaces(rebuild: Bool) {
        guard let route, let frame else { return }
        let total = Int((route.totalMeters / RouteSurfaces.sampleSpacing).rounded(.up)), perPiece = Int(OSMDetails.length / RouteSurfaces.sampleSpacing)
        var samples = [RouteSurfaces.Sample?](repeating: nil, count: total)
        for (piece, list) in waySamples {
            for (offset, sample) in list.enumerated() where piece * perPiece + offset < total { samples[piece * perPiece + offset] = sample }
        }
        let old = surfaces
        surfaces = RouteSurfaces(samples: samples, fallback: model.settings.surface)
        guard rebuild, surfaces != old else { return }
        for (index, entities) in Array(chunks) {
            let start = Double(index) * Self.chunkLength
            guard surfaces.differs(from: old, from: start, to: start + Self.chunkLength) else { continue }
            for entity in entities { entity.removeFromParent() }
            chunks[index] = nil
            chunkTriangles[index] = nil
        }
        grassObstacles = [:]
        renewTunnelGround()
        // A chunk that is being built right now has the old profile: it is dropped when it is finished (`finishChunk`).
        for range in surfaces.changes(from: old, length: route.totalMeters) {
            for id in route.tiles(from: range.lowerBound - 30, to: range.upperBound + 30, frame: frame, zoom: 14)
                where terrainEntities[id] != nil || meshing.contains(id) { staleTerrain.insert(id) }
            for j in OSMDetails.indices(route: route, from: range.lowerBound, to: range.upperBound) {
                detailComplete[j] = nil
                detailTileCount[j] = nil
            }
            // Where a stream crosses the way, it may be waded now, or not any more.
            for k in Array(waterPieceCount.keys) where range.upperBound > Double(k) * OSMWindows.length - 800
                && range.lowerBound < Double(k + 1) * OSMWindows.length + 800 { waterPieceCount[k] = nil }
        }
    }

    // MARK: Other roads in the distance

    func startFar(_ k: Int) {
        guard let route, let frame else { return }
        osmFarStatus[k] = .loading
        let serial = courseSerial
        let corridor = OSMWindows.corridor(route: route, index: k, frame: frame)
        let key = "\(courseKey)-r\(k)-v1"
        Task {
            let data = await OverpassLoader.shared.loadRoads(key: key, corridor: corridor)
            var streets: [OSMStreet]?
            if let data {
                streets = await Task.detached(priority: .utility) { () -> [OSMStreet]? in
                    OverpassParser.parse(data, frame: frame)?.streets
                }.value
            }
            self.finishFar(k, streets, serial)
        }
    }

    private func finishFar(_ k: Int, _ streets: [OSMStreet]?, _ serial: Int) {
        guard serial == courseSerial else { return }
        guard let streets else {
            osmFarStatus[k] = .failed(Date())
            return
        }
        osmFarStreets[k] = streets
        osmFarStatus[k] = .loaded
    }

    // MARK: Stairs

    func startStairs(_ k: Int) {
        guard let route, let frame else { return }
        osmStairStatus[k] = .loading
        let serial = courseSerial
        let corridor = OSMStairWindows.corridor(route: route, index: k, frame: frame)
        let key = "\(courseKey)-s\(k)-v1"
        Task {
            let data = await OverpassLoader.shared.loadStairs(key: key, corridor: corridor)
            var pieces: [Int: [OSMStairs]]?
            if let data {
                pieces = await Task.detached(priority: .utility) { () -> [Int: [OSMStairs]]? in
                    OverpassParser.parse(data, frame: frame).map { OSMStairWindows.byPiece($0.stairs, route: route, window: k) }
                }.value
            }
            guard serial == self.courseSerial else { return }
            guard let pieces else {
                self.osmStairStatus[k] = .failed(Date())
                return
            }
            self.osmStairStatus[k] = .loaded
            // The details of these pieces are built again, with their stairs.
            for (j, stairs) in pieces {
                self.pieceStairs[j] = stairs
                self.detailComplete[j] = nil
                self.detailTileCount[j] = nil
            }
        }
    }

    /// Builds the roads of the distance (beyond the 280 m of the detail pieces) of the windows near the rider, as far as the finest terrain
    /// heights are loaded, and again when more tiles have arrived; windows far behind or ahead are taken down again.
    func updateFarMeshes() {
        guard let route, let sampler else { return }
        let keep = Set(OSMWindows.indices(route: route, from: distance - 1500, to: distance + 3500))
        for k in Array(farEntities.keys) where !keep.contains(k) {
            farEntities[k]?.removeFromParent()
            farEntities[k] = nil
            farComplete[k] = nil
            farTileCount[k] = nil
            chunkTriangles[-20_000 - k] = nil
        }
        guard farBuilding.isEmpty, !waitsForRoads else { return }
        for k in keep.sorted() {
            guard let streets = osmFarStreets[k], !streets.isEmpty else { continue }
            if farComplete[k] == true { continue }
            if let seen = farTileCount[k], seen == tilesArrived { continue }
            farTileCount[k] = tilesArrived
            farBuilding.insert(k)
            let snapshot = sampler
            let started = generation
            let serial = courseSerial, snowLine = environment?.snowLine ?? .infinity
            Task.detached(priority: .utility) {
                _ = StreetTexture.pixels          // (baked here once and not on the main thread)
                let heightAt: (Double, Double) -> Double? = { east, north in snapshot.nearHeight(east: east, north: north) }
                let result = StreetMesh.build(streets: streets, railways: [], heightAt: heightAt, avoiding: route, reach: 0, limit: 2500,
                                              minimumDistance: 285, spacing: 12, drawsWhatIsKnown: true, textured: true, snowLine: snowLine)
                await self.finishFarMesh(k, result.roads, result.skipped, started, serial)
            }
            return
        }
    }

    private func finishFarMesh(_ k: Int, _ mesh: MeshData, _ skipped: Int, _ started: Int, _ serial: Int) async {
        let made = started == generation ? await shaper.make([.init(mesh: mesh, name: "roads \(k)", facesSun: true)]) : [:]
        enqueue("roads \(k)") { [self] in
            farBuilding.remove(k)
            guard started == generation, serial == courseSerial else { return }
            farComplete[k] = skipped == 0
            farEntities[k]?.removeFromParent()
            farEntities[k] = nil
            guard let entity = streetEntity(made["roads \(k)"]) else { return }
            farEntities[k] = entity
            chunkTriangles[-20_000 - k] = mesh.triangleCount
        }
    }

    // MARK: Road, rails, plants (route chunks)

    func updateChunks() {
        guard let route, let environment else { return }
        // The plants wait a moment for their material (their coordinates belong to it), the ride does not wait for long.
        if let since = plantLoadingSince ?? roadLoadingSince, Date().timeIntervalSince(since) < 4 { return }
        let first = Int(max(0, distance - Self.lookBehind) / Self.chunkLength)
        let last = Int(min(distance + Self.lookAhead, route.totalMeters) / Self.chunkLength)
        for (k, entities) in chunks where k < first || k > last {
            for entity in entities { entity.removeFromParent() }
            chunks[k] = nil
            chunkTriangles[k] = nil
        }
        if !chunkBuilding.isEmpty, let began = chunkBuildStarted, Date().timeIntervalSince(began) > 30 {
            chunkBuilding = []                       // a build that never reported back must not block the others for ever
            chunkBuildStarted = nil
            chunkFailures += 1
        }
        guard chunkBuilding.isEmpty else { return }
        // The chunk under the rider first, then ahead, then behind.
        guard last >= first else { return }
        let current = min(max(first, Int(distance / Self.chunkLength)), last)
        let order: [Int] = Array(current...last) + Array(first..<current)
        // (A chunk that uses the road of one that is gone is built again; it stays until the new one is there.)
        chunkUsesRoad = chunkUsesRoad.filter { chunks[$0.key] != nil }
        for k in order where chunks[k] == nil || chunkUsesRoad[k].map({ $0 < first }) == true {
            if let retry = chunkRetryAfter[k], retry > Date() { continue }
            startChunk(k, environment: environment, roadFrom: Double(first) * Self.chunkLength)
            break
        }
    }

    private func startChunk(_ k: Int, environment: LiveEnvironment, roadFrom: Double) {
        guard let route, let sampler else { return }
        chunkBuilding.insert(k)
        chunkBuildStarted = Date()
        let params = SceneryParams(season: environment.season, latitude: environment.latitude, baseHeight: 0, surface: model.settings.surface,
                                   seed: 7, density: model.settings.plantDensity, surfaces: surfaces,
                                   isWet: model.settings.weather.precipitation == .rain, movesHerds: model.settings.movingHerds)
        let start = Double(k) * Self.chunkLength
        let end = min(start + Self.chunkLength, route.totalMeters)
        let flip = model.settings.flipV
        let snapshot = sampler
        let started = generation
        let land = landCover
        // (The chunk is built again when the map of its piece arrives.)
        let details = OSMDetails.source(atDistance: (start + end) / 2, route: route) { osmDetailData[$0] != nil }.flatMap { osmDetailData[$0] }
        Task.detached(priority: .userInitiated) {
            let obstacles = details.map { GrassMesh.Obstacles(details: $0, land: nil, route: route, surfaces: params.surfaces, reach: 310) }
            let data = SceneryChunk.build(route: route, from: start, to: end, params: params, flipV: flip, landCover: land, obstacles: obstacles, roadFrom: roadFrom) { east, north in
                snapshot.nearHeight(east: east, north: north)
            }
            await self.finishChunk(k, data, params.surfaces, started)
        }
    }

    private func finishChunk(_ k: Int, _ data: SceneryChunkData?, _ way: RouteSurfaces, _ started: Int) async {
        guard let data else {
            chunkBuilding.remove(k)
            chunkFailures += 1
            if started == generation { chunkRetryAfter[k] = Date().addingTimeInterval(1.5) }      // terrain under the road is not in yet
            return
        }
        var orders: [MeshShaper.Order] = []
        let detailed = started == generation && plantMaterial(band: -1) != nil
        if started == generation {
            orders = data.roads.enumerated().map { .init(mesh: $1.mesh, name: "road \($0)", facesSun: true) }
            orders += [.init(mesh: data.rails, name: "rails", shaded: true, receives: true), .init(mesh: data.puddles, name: "puddles", shaded: true, receives: true),
                       .init(mesh: data.objects, name: "near plants", shaded: true, receives: true, trees: detailed ? data.trees : nil),
                       .init(mesh: data.distant, name: "distant plants", shaded: true, receives: true, trees: detailed ? data.distantTrees : nil)]
        }
        // (The road first: the ride may wait for it.)
        async let pictures: Void = orders.isEmpty ? () : prepare(roads: Set(data.roads.map { RoadLook(surface: $0.surface, snowy: $0.snowy) }), priority: .userInitiated)
        let made = await shaper.make(orders, priority: .userInitiated)
        await pictures
        enqueue("road chunk \(k)") { [self] in
            chunkBuilding.remove(k)
            guard started == generation else { return }
            // Built with a way that is out of date: it is built again.
            let start = Double(k) * Self.chunkLength
            guard !surfaces.differs(from: way, from: start, to: start + Self.chunkLength) else { return }
            // (The leaves came or went meanwhile: the coordinates of these plants belong to the other material.)
            guard detailed == (plantMaterial(band: -1) != nil) else { return }
            applyChunk(k, data, made)
        }
    }

    private func applyChunk(_ k: Int, _ data: SceneryChunkData, _ made: [String: MeshResource]) {
        var entities: [ModelEntity] = []
        func add(_ name: String, _ material: any Material, haze: HazeKind) {
            var isPalette = false
            switch haze {
            case .palette, .water: isPalette = true
            case .road, .wall, .stream, .plants: break
            }
            guard let resource = made[name] else { return }
            let entity = ModelEntity(mesh: resource, materials: [material])
            if !isPalette { receiveShadows(entity) }
            sceneryRoot.addChild(entity)
            entities.append(entity)
            registerHaze(entity, kind: haze)
        }
        for (n, piece) in data.roads.enumerated() {
            let look = RoadLook(surface: piece.surface, snowy: piece.snowy)
            if let material = roadMaterial(look, band: 0) { add("road \(n)", material, haze: .road(look)) }
        }
        if let objectMaterial {
            add("rails", objectMaterial, haze: .palette)
        }
        if !data.puddles.isEmpty, let material = waterMaterial(band: 0) { add("puddles", material, haze: .water) }
        for old in chunks[k] ?? [] { old.removeFromParent() }
        chunks[k] = entities
        chunkUsesRoad[k] = data.usesRoadAt.map { Int($0 / Self.chunkLength) }
        puddlePlaces[k] = model.settings.render.contains(.particles) && !data.puddles.isEmpty ? PuddleMesh.places(data.puddles) : nil
        leafTrees[k] = data.leafTrees.isEmpty ? nil : data.leafTrees
        snowTrees[k] = data.snowTrees.isEmpty ? nil : data.snowTrees
        removeHerd(k)
        herds[k] = data.herds.isEmpty ? nil : data.herds
        herdCheck = 0
        var plants = ChunkPlants(showsNear: chunkIsNear(k, wasNear: false), nearTriangles: data.objects.triangleCount,
                                 distantTriangles: data.distant.triangleCount, otherTriangles: data.road.triangleCount + data.rails.triangleCount)
        if plants.showsNear { plants.near = addPlants(made["near plants"], data.objects, k) } else { plants.distant = addPlants(made["distant plants"], data.distant, k, isDistant: true, moving: data.movingIndices) }
        chunkPlants[k] = plants
        countTriangles(k)
        // The other mesh is a job of its own, so that one frame does not have to upload both. (A chunk that is built again comes later in
        // the queue, so what is found here is still this one.)
        let started = generation
        enqueue("plants \(k)") { [self] in
            guard started == generation, chunks[k] != nil, var plants = chunkPlants[k] else { return }
            if plants.showsNear { plants.distant = addPlants(made["distant plants"], data.distant, k, isDistant: true, moving: data.movingIndices) } else { plants.near = addPlants(made["near plants"], data.objects, k) }
            (plants.showsNear ? plants.distant : plants.near)?.isEnabled = false
            chunkPlants[k] = plants
        }
    }

    private func addPlants(_ resource: MeshResource?, _ mesh: MeshData, _ k: Int, isDistant: Bool = false, moving: [Range<Int>] = []) -> ModelEntity? {
        guard let objectMaterial, let resource else { return nil }
        let detailed = plantMaterial(band: -1)
        let entity = ModelEntity(mesh: resource, materials: [detailed ?? objectMaterial])
        sceneryRoot.addChild(entity)
        chunks[k]?.append(entity)
        registerHaze(entity, kind: detailed == nil ? .palette : .plants)
        if softShadows {
            // (The simpler plants throw the shadows, also while the others are shown: so nothing changes in them when the rider comes near.)
            if isDistant {
                // (Without the animals that walk about in the other mesh.)
                var still = mesh
                for range in moving.reversed() { still.indices.removeSubrange(range) }
                castSoftly(entity, still, isRigid: false)
            } else { entity.components.set(DynamicLightShadowComponent(castsShadow: false)) }
        }
        return entity
    }

    private func chunkIsNear(_ k: Int, wasNear: Bool) -> Bool {
        guard let route else { return true }
        let start = Double(k) * Self.chunkLength
        return SceneryDetail.isNear(route: route, from: start, to: min(start + Self.chunkLength, route.totalMeters), rider: route.point(at: distance), wasNear: wasNear)
    }

    /// Shows the full plants of the chunks near the rider and the reduced ones of the others.
    func updateChunkDetail() {
        for (k, old) in chunkPlants {
            guard chunks[k] != nil else { chunkPlants[k] = nil; continue }
            guard let near = old.near, let distant = old.distant else { continue }          // the second mesh is not uploaded yet
            let showsNear = chunkIsNear(k, wasNear: old.showsNear)
            guard showsNear != old.showsNear else { continue }
            near.isEnabled = showsNear
            distant.isEnabled = !showsNear
            chunkPlants[k]?.showsNear = showsNear
            herdCheck = 0          // (its animals come or go in the same frame)
            countTriangles(k)
        }
    }

    private func countTriangles(_ k: Int) {
        guard let plants = chunkPlants[k] else { return }
        chunkTriangles[k] = plants.otherTriangles + (plants.showsNear ? plants.nearTriangles : plants.distantTriangles)
    }
}
