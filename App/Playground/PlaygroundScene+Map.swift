// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: OpenStreetMap land cover.
extension PlaygroundScene {
    // MARK: OpenStreetMap land cover

    var osmBlocksMeshing: Bool {
        guard let route else { return false }
        func settled(_ status: OSMStatus?) -> Bool {
            switch status {
            case .loaded?, .failed?: return true
            default: return false
            }
        }
        // The land cover window and the details piece under the rider are waited for, so that the ground, the trees and the houses are
        // not built twice: up to 45 s when the ride starts (or jumps), but only 8 s while riding. A ride at 70 km/h crosses a 1 km piece
        // in 51 s, so a slow server must not stop the rider (the waiting was 91 s in 10 minutes); what arrives later is built in again.
        let riding = terrainEntities.keys.contains { $0.zoom == 14 }
        let waitLimit: TimeInterval = riding ? 8 : 45
        if settled(osmStatus[OSMWindows.index(atDistance: distance, route: route)]),
           settled(osmDetailStatus[OSMDetails.index(atDistance: distance, route: route)]) {
            osmWaitStart = nil
            return false
        }
        let started = osmWaitStart ?? Date()
        osmWaitStart = started
        return Date().timeIntervalSince(started) < waitLimit
    }

    private enum OSMJob { case land(Int), detail(Int), roads(Int), stairs(Int) }

    /// Fetches the map data around the rider, one request at a time: the land cover window under the rider, the details (buildings, trees,
    /// streets, railways) of the piece under the rider, the next pieces ahead, then the land cover windows ahead.
    func updateOSM() {
        guard let route, landCover != nil else { return }
        for status in osmStatus.values { if case .loading = status { return } }
        for status in osmDetailStatus.values { if case .loading = status { return } }
        for status in osmStairStatus.values { if case .loading = status { return } }
        let now = Date()
        var jobs: [OSMJob] = [.land(OSMWindows.index(atDistance: distance, route: route)), .detail(OSMDetails.index(atDistance: distance, route: route))]
        for j in OSMDetails.indices(route: route, from: distance, to: distance + 2500) { jobs.append(.detail(j)) }
        for k in OSMWindows.indices(route: route, from: distance - 500, to: distance + 6000) { jobs.append(.land(k)) }
        for k in OSMWindows.indices(route: route, from: distance - 500, to: distance + 4000) { jobs.append(.roads(k)) }
        for k in OSMStairWindows.indices(route: route, from: distance - 500, to: distance + 4000) { jobs.append(.stairs(k)) }
        var nearFailed = false
        for job in jobs {
            switch job {
            case .land(let k):
                switch osmStatus[k] {
                case nil:
                    startOSM(k)
                    return
                case .failed(let when)? where now.timeIntervalSince(when) > 45:
                    startOSM(k)
                    return
                case .failed?:
                    nearFailed = true
                default:
                    continue
                }
            case .detail(let j):
                switch osmDetailStatus[j] {
                case nil:
                    startDetail(j)
                    return
                case .failed(let when)? where now.timeIntervalSince(when) > 45:
                    startDetail(j)
                    return
                case .failed?:
                    nearFailed = true
                default:
                    continue
                }
            case .roads(let k):
                switch osmFarStatus[k] {
                case nil:
                    startFar(k)
                    return
                case .failed(let when)? where now.timeIntervalSince(when) > 45:
                    startFar(k)
                    return
                case .failed?:
                    nearFailed = true
                default:
                    continue
                }
            case .stairs(let k):
                switch osmStairStatus[k] {
                case nil:
                    startStairs(k)
                    return
                case .failed(let when)? where now.timeIntervalSince(when) > 45:
                    startStairs(k)
                    return
                case .failed?:
                    nearFailed = true
                default:
                    continue
                }
            }
        }
        // Everything near the rider is served: the rest of the course goes into the cache (not while a server keeps failing for the rider).
        if !nearFailed, let frame { prefetchOSMAhead(route: route, frame: frame) }
    }

    /// Builds the lake surfaces and river ribbons of the windows near the rider. A window is built again when terrain
    /// heights have arrived since a lake had to be left out.
    func updateWater() {
        guard let route, let sampler else { return }
        // Water far behind is taken down (its map data stays).
        let wanted = Set(OSMWindows.indices(route: route, from: distance - 1000, to: distance + 3500))
        let here = route.point(at: distance)
        for k in Array(waterComplete.keys) where !wanted.contains(k) {
            let start = Double(k) * OSMWindows.length
            if SceneryDetail.passes(route: route, from: start, to: min(start + OSMWindows.length, route.totalMeters), within: SceneryDetail.waterReach,
                                    of: here) { continue }
            waterEntities[k]?.removeFromParent()
            waterEntities[k] = nil
            streamEntities[k]?.removeFromParent()
            streamEntities[k] = nil
            waterFords[k] = nil
            lakeBoats[k] = nil
            wakeMeshes[k] = nil
            lakeBirds[k] = nil
            lakeHerons[k] = nil
            windowLakes[k] = nil
            ringLakes[k] = nil
            ringPlace = nil
            windowIce[k] = nil
            reedBanks[k] = nil
            waterComplete[k] = nil
            waterTileCount[k] = nil
            waterPieceCount[k] = nil
            chunkTriangles[-1 - k] = nil
        }
        guard waterBuilding.isEmpty else { return }
        for k in OSMWindows.indices(route: route, from: distance - 1000, to: distance + 3500) {
            guard let data = osmWater[k], !(data.polygons.isEmpty && data.waterways.isEmpty) else { continue }
            // The houses near the lake come with the detail pieces: the water is built again when one more of them has arrived.
            let from = Double(k) * OSMWindows.length - 800, to = Double(k + 1) * OSMWindows.length + 800
            let pieces = OSMDetails.indices(route: route, from: max(from, 0), to: to).filter { osmDetailData[$0] != nil }
            // (And when another window has measured one of its lakes better.)
            let isShared = (windowLakes[k] ?? [:]).allSatisfy { key, level in lakeLevels[key].map { abs($0 - level) < 0.001 || abs($0 - level) >= WaterMesh.widestShare } ?? true }
            if isShared {
                if waterComplete[k] == true, waterPieceCount[k] == pieces.count { continue }
                if let seen = waterTileCount[k], seen == tilesArrived, waterPieceCount[k] == pieces.count { continue }
            }
            waterTileCount[k] = tilesArrived
            waterPieceCount[k] = pieces.count
            waterBuilding.insert(k)
            let snapshot = sampler
            let started = generation
            let serial = courseSerial
            let clip = OSMWindows.bounds(route: route, index: k, padding: 800), levelsNow = lakeLevels, isFrozen = model.settings.lakeIce && environment?.season == .winter
            let houses = pieces.compactMap { osmDetailData[$0] }.flatMap { $0.buildings.map { $0.ring } }
            // (No birds where the houses and piers are not known yet.)
            let piers = pieces.compactMap { osmDetailData[$0] }.flatMap { $0.piers.map(\.points) }
            let missing = OSMDetails.indices(route: route, from: max(from, 0), to: to).filter { osmDetailData[$0] == nil }.map { OSMDetails.bounds(route: route, index: $0) }
            let way = surfaces, land = landCover
            let start = Double(k) * OSMWindows.length, hasReeds = model.settings.reeds
            Task.detached(priority: .utility) {
                let levels = RoadLevels.make(route: route, landCover: land, from: start - 800, to: start + OSMWindows.length + 800) { snapshot.height(east: $0, north: $1) }
                let result = WaterMesh.build(data, clip: clip, buildings: houses, levels: levelsNow, crossings: .init(route: route, surfaces: way, levels: levels),
                                             heightAt: { snapshot.height(east: $0, north: $1) }, trench: { way.trench(route: route, east: $0, north: $1) })
                let far = { route.distanceToRoute(east: $0, north: $1) }
                // Which of the lakes were measured on the finest ground: most of the shore near the way.
                let fine = Set(result.lakes.compactMap { lake -> LakeKey? in
                    let near = lake.ring.filter { $0.x > clip.minEast && $0.x < clip.maxEast && $0.y > clip.minNorth && $0.y < clip.maxNorth && route.distanceToRoute(east: $0.x, north: $0.y, limit: 300) < 300 }
                    return near.count >= 8 && near.count(where: { snapshot.nearHeight(east: $0.x, north: $0.y) != nil }) * 10 >= near.count * 9 ? lake.key : nil
                })
                let banks = hasReeds ? ReedBelt.useful(result.banks).filter { bank in
                    !houses.contains { PolygonTriangulator.contains($0, bank.place) } && land?.landClass(east: bank.place.x, north: bank.place.y) != .urban
                } : []
                let fleet = result.lakes.flatMap { LakeBoats.boats(on: $0, clip: clip, wayDistance: far) }
                let birds = WaterBirds.groups(banks: result.banks, lakes: result.lakes, houses: houses + piers, isKnown: { p in !missing.contains { p.x > $0.minEast && p.x < $0.maxEast && p.y > $0.minNorth && p.y < $0.maxNorth } }, heightAt: { snapshot.height(east: $0, north: $1) }, wayDistance: { route.distanceToRoute(east: $0, north: $1, limit: 200) })
                let waders = Herons.herons(banks: result.banks, birds: birds, houses: houses + piers, isKnown: { p in !missing.contains { p.x > $0.minEast && p.x < $0.maxEast && p.y > $0.minNorth && p.y < $0.maxNorth } }, heightAt: { snapshot.height(east: $0, north: $1) }, wayDistance: far)
                await self.finishWater(k, result, banks, fleet, birds, waders, fine, isFrozen ? [LakeIce.layer(result.mesh), LakeIce.rim(result.shore)] : [], started, serial)
            }
            return
        }
    }

    private func finishWater(_ k: Int, _ result: WaterMesh.Result, _ banks: [ReedBelt.Bank], _ fleet: [LakeBoats.Boat], _ birds: [WaterBirds.Group], _ waders: [Herons.Heron], _ fine: Set<LakeKey>, _ ice: [MeshData], _ started: Int, _ serial: Int) async {
        var orders: [MeshShaper.Order] = []
        if started == generation, serial == courseSerial {
            orders = [.init(mesh: result.mesh, name: "water \(k)", shaded: true, receives: true), .init(mesh: result.streams, name: "streams \(k)", facesSun: true),
                      .init(mesh: result.objects, name: "pipes \(k)", shaded: true, receives: true)]
            if model.settings.waterShine {
                let shines = await Task.detached(priority: .utility) { [WaterShine.layer(result.mesh, shore: result.shore), WaterShine.layer(result.streams)] }.value
                orders += [.init(mesh: shines[0], name: "shine water"), .init(mesh: shines[1], name: "shine streams")]
            }
        }
        if !orders.isEmpty {
            if model.settings.boats, model.settings.boatWakes { orders += fleet.enumerated().map { .init(mesh: BoatWake.mesh($1), name: "wake \($0)") } }
        }
        async let pictures: Void = orders.isEmpty ? () : prepare(streams: !result.streams.isEmpty)
        let made = await shaper.make(orders)
        await pictures
        enqueue("water \(k)") { [self] in
            waterBuilding.remove(k)
            guard started == generation, serial == courseSerial else { return }
            waterComplete[k] = result.skipped == 0
            waterEntities[k]?.removeFromParent()
            waterEntities[k] = nil
            waterFords[k] = result.fords
            lakeBoats[k] = fleet
            wakeMeshes[k] = Dictionary(fleet.enumerated().compactMap { n, boat in made["wake \(n)"].map { (boat.cell, $0) } }, uniquingKeysWith: { a, _ in a })
            lakeBirds[k] = birds
            lakeHerons[k] = waders
            // (The first level that was measured on fine ground counts for all windows of the lake.)
            for lake in result.lakes { if let key = lake.key, fine.contains(key), lakeLevels[key] == nil { lakeLevels[key] = lake.level } }
            windowLakes[k] = Dictionary(result.lakes.compactMap { lake in lake.key.map { ($0, lake.level) } }, uniquingKeysWith: { a, _ in a })
            ringLakes[k] = result.lakes
            ringPlace = nil
            waterBirdCheck = 0
            reedBanks[k] = banks.isEmpty ? nil : banks
            reedPlace = nil
            boatCheck = 0
            streamEntities[k]?.removeFromParent()
            streamEntities[k] = nil
            chunkTriangles[-1 - k] = result.mesh.triangleCount + result.streams.triangleCount + result.objects.triangleCount
            @MainActor func add(_ name: String, _ material: (any Material)?, haze: HazeKind) -> ModelEntity? {
                guard let material, let resource = made["\(name) \(k)"] else { return nil }
                let entity = ModelEntity(mesh: resource, materials: [material])
                registerHaze(entity, kind: haze)
                return entity
            }
            // What lies on the water goes away with it.
            @MainActor func addShine(_ name: String, to water: ModelEntity) {
                guard let resource = made["shine \(name)"] else { return }
                let layer = ModelEntity(mesh: resource, materials: [])
                layer.name = "shine"
                layer.components.set(DynamicLightShadowComponent(castsShadow: false))
                water.addChild(layer)
                shine(on: water)
            }
            // (Water would darken its own bed.)
            if let lakes = add("water", waterMaterial(band: 0), haze: .water) {
                lakes.components.set(DynamicLightShadowComponent(castsShadow: false))
                sceneryRoot.addChild(lakes)
                waterEntities[k] = lakes
                addShine("water", to: lakes)
                windowIce[k] = model.settings.lakeIce && environment?.season == .winter ? ice : nil
                if let layers = windowIce[k] { addIce(layers, to: lakes) }
            }
            if let streams = add("streams", streamMaterial(band: 0), haze: .stream) {
                receiveShadows(streams)
                sceneryRoot.addChild(streams)
                streamEntities[k] = streams
                addShine("streams", to: streams)
                if let mouths = add("pipes", objectMaterial, haze: .palette) { streams.addChild(mouths) }
            }
        }
    }

    private func startOSM(_ k: Int) {
        guard let route, let frame else { return }
        osmStatus[k] = .loading
        let serial = courseSerial
        let box = OSMWindows.box(route: route, index: k, frame: frame)
        let key = "\(courseKey)-w\(k)-v6"
        let snapshot = landCover
        let knownStreets = osmDetailData.values.flatMap { $0.streets.map(\.points) }
        Task {
            let data = await OverpassLoader.shared.load(key: key, south: box.south, west: box.west, north: box.north, east: box.east)
            var painted: (map: LandCoverMap, data: OSMData)?
            if let data, let snapshot {
                painted = await Task.detached(priority: .utility) { () -> (map: LandCoverMap, data: OSMData)? in
                    guard var parsed = OverpassParser.parse(data, frame: frame) else { return nil }
                    OverpassParser.dropEngulfing(&parsed.polygons, route: route)
                    var map = snapshot
                    map.paint(parsed)
                    Self.keepRoadsFree(of: &map, route: route, lines: parsed.roads.map(\.points) + knownStreets)
                    var water = OSMData()
                    water.polygons = parsed.polygons.filter { $0.landClass == .water }
                    water.waterways = parsed.waterways
                    water.rideWays = parsed.rideWays
                    return (map, water)
                }.value
            }
            self.finishOSM(k, painted?.map, painted?.data, serial)
        }
    }

    private func finishOSM(_ k: Int, _ map: LandCoverMap?, _ water: OSMData?, _ serial: Int) {
        guard serial == courseSerial else { return }
        guard let map else {
            osmStatus[k] = .failed(Date())
            return
        }
        landCover = map
        osmWater[k] = water
        windowWays[k] = water?.rideWays ?? []
        osmStatus[k] = .loaded
        invalidate(window: k)
        if let route { matchWays(pieces: (0..<OSMDetails.count(route: route)).filter { OSMWindows.index(atDistance: (Double($0) + 0.5) * OSMDetails.length, route: route) == k }) }
    }

    private func startDetail(_ j: Int) {
        guard let route, let frame else { return }
        osmDetailStatus[j] = .loading
        let serial = courseSerial
        let corridor = OSMDetails.corridor(route: route, index: j, frame: frame)
        let key = "\(courseKey)-d\(j)-v6"
        let snapshot = landCover
        let bounds = OSMDetails.bounds(route: route, index: j)
        Task {
            let data = await OverpassLoader.shared.loadDetails(key: key, corridor: corridor)
            var painted: (map: LandCoverMap, data: OSMData)?
            if let data, let snapshot {
                painted = await Task.detached(priority: .utility) { () -> (map: LandCoverMap, data: OSMData)? in
                    guard var parsed = OverpassParser.parse(data, frame: frame) else { return nil }
                    OverpassParser.dropEngulfing(&parsed.polygons, route: route)
                    var map = snapshot
                    map.paint(parsed)
                    Self.keepRoadsFree(of: &map, route: route, lines: parsed.streets.map(\.points))
                    // Trees are known along this piece now: no more guessed ones where the map shows no forest.
                    map.markSurveyed(minEast: bounds.minEast, minNorth: bounds.minNorth, maxEast: bounds.maxEast, maxNorth: bounds.maxNorth)
                    var keep = OSMData()
                    keep.buildings = parsed.buildings
                    keep.streets = parsed.streets
                    keep.rideWays = parsed.rideWays
                    keep.railways = parsed.railways
                    keep.bridges = parsed.bridges
                    keep.tunnels = parsed.tunnels
                    keep.barriers = parsed.barriers
                    keep.signs = parsed.signs
                    keep.wires = parsed.wires
                    keep.cliffs = parsed.cliffs
                    keep.boulders = parsed.boulders
                    keep.furniture = parsed.furniture
                    keep.landmarks = parsed.landmarks
                    keep.piers = parsed.piers
                    keep.destinations = parsed.destinations
                    keep.polygons = parsed.polygons.filter { $0.crop != nil }
                    return (map, keep)
                }.value
            }
            self.finishDetail(j, painted?.map, painted?.data, serial)
        }
    }

    /// Ice does not lie on a road: the cells along the ride route and the mapped roads and streets lose their glacier class.
    nonisolated private static func keepRoadsFree(of map: inout LandCoverMap, route: LocalRoute, lines: [[SIMD2<Double>]]) {
        map.clear(.glacier, alongRoute: route, radius: 12)
        for line in lines { map.clear(.glacier, near: line, radius: 10) }
    }

    private func finishDetail(_ j: Int, _ map: LandCoverMap?, _ data: OSMData?, _ serial: Int) {
        guard serial == courseSerial else { return }
        guard let map else {
            osmDetailStatus[j] = .failed(Date())
            return
        }
        landCover = map
        osmDetailData[j] = data
        osmDetailStatus[j] = .loaded
        detailWays[j] = data?.rideWays ?? []
        matchWays(pieces: [j - 1, j, j + 1])
        if data?.destinations.isEmpty == false {          // a board for a junction at its start may stand on the piece before
            detailComplete[j - 1] = nil
            detailTileCount[j - 1] = nil
        }
        // Road chunks of this piece built before its trees and land use were known are built again.
        let start = Double(j) * OSMDetails.length - 100, end = Double(j + 1) * OSMDetails.length + 100
        for (index, entities) in Array(chunks) {
            let middle = (Double(index) + 0.5) * Self.chunkLength
            guard middle >= start, middle <= end else { continue }
            for entity in entities { entity.removeFromParent() }
            chunks[index] = nil
            chunkTriangles[index] = nil
        }
    }
}
