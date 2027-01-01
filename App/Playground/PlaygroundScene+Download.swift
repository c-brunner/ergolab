// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: the download of a whole course in advance.
extension PlaygroundScene {
    // MARK: Download of the whole course in advance

    /// Puts everything the course needs into the disk cache, in the background: all elevation tiles (`CoursePrefetch.terrainTiles`, four at a
    /// time) and all land cover windows and detail pieces (one request at a time, from `updateOSM` when the rider's own needs are served). A
    /// course that has been opened once then needs no network, also after the app was closed (the cache is kept on the disk).
    func startPrefetch() {
        prefetchSerial += 1
        prefetchTask?.cancel()
        prefetchTask = nil
        terrainPrefetchComplete = false
        osmPrefetching = false
        osmPrefetchRetryAfter = nil
        osmPrefetchDone = []
        osmPrefetchItems = []
        model.prefetchTilesDone = 0
        model.prefetchTilesTotal = 0
        model.prefetchMapDone = 0
        model.prefetchMapTotal = 0
        guard let route else { return }
        var items: [PrefetchItem] = []
        for k in 0..<OSMWindows.count(route: route) {
            items.append(PrefetchItem(key: "\(courseKey)-w\(k)-v6", position: Double(k) * OSMWindows.length, kind: .window, index: k))
            items.append(PrefetchItem(key: "\(courseKey)-r\(k)-v1", position: Double(k) * OSMWindows.length, kind: .roads, index: k))
        }
        for j in 0..<OSMDetails.count(route: route) {
            items.append(PrefetchItem(key: "\(courseKey)-d\(j)-v6", position: Double(j) * OSMDetails.length, kind: .detail, index: j))
        }
        for k in 0..<OSMStairWindows.count(route: route) {
            items.append(PrefetchItem(key: "\(courseKey)-s\(k)-v1", position: Double(k) * OSMStairWindows.length, kind: .stairs, index: k))
        }
        osmPrefetchItems = items
        startTerrainPrefetch()
    }

    func startTerrainPrefetch() {
        guard prefetchTask == nil, !terrainPrefetchComplete, let route, let frame else { return }
        let tiles = CoursePrefetch.terrainTiles(route: route, frame: frame)
        model.prefetchTilesTotal = tiles.count
        let serial = prefetchSerial
        prefetchTask = Task {
            var pending = tiles
            var done = 0
            while !pending.isEmpty {
                var failed: [TileID] = []
                for start in stride(from: 0, to: pending.count, by: 4) {
                    if Task.isCancelled { return }
                    let batch = Array(pending[start..<min(start + 4, pending.count)])
                    let results = await withTaskGroup(of: (TileID, Bool).self) { group -> [(TileID, Bool)] in
                        for id in batch { group.addTask { (id, await TerrainTileLoader.shared.prefetch(id)) } }
                        var collected: [(TileID, Bool)] = []
                        for await result in group { collected.append(result) }
                        return collected
                    }
                    for (id, ok) in results {
                        if ok { done += 1 } else { failed.append(id) }
                    }
                    if Task.isCancelled || serial != prefetchSerial { return }
                    model.prefetchTilesDone = done
                }
                pending = failed
                // Tiles that could not be had (no network) are tried again after half a minute.
                if !pending.isEmpty { try? await Task.sleep(for: .seconds(30)) }
                if Task.isCancelled || serial != prefetchSerial { return }
            }
            terrainPrefetchComplete = true
            prefetchTask = nil
        }
    }

    /// The next map answer of the course that is not in the cache yet, nearest ahead of the rider first (and then those behind). One request
    /// at a time; after a failure the next try comes after a minute.
    func prefetchOSMAhead(route: LocalRoute, frame: LocalFrame) {
        guard !osmPrefetching else { return }
        if let retry = osmPrefetchRetryAfter, Date() < retry { return }
        var best: PrefetchItem?
        var bestDistance = Double.infinity
        for item in osmPrefetchItems where !osmPrefetchDone.contains(item.key) {
            let status: OSMStatus?
            switch item.kind {
            case .window: status = osmStatus[item.index]
            case .detail: status = osmDetailStatus[item.index]
            case .roads: status = osmFarStatus[item.index]
            case .stairs: status = osmStairStatus[item.index]
            }
            if case .loaded? = status {
                osmPrefetchDone.insert(item.key)
                continue
            }
            let ahead = item.position >= distance - 1000 ? item.position - distance : item.position - distance + route.totalMeters + 1000
            if ahead < bestDistance {
                best = item
                bestDistance = ahead
            }
        }
        model.prefetchMapDone = osmPrefetchDone.count
        guard let item = best else { return }
        osmPrefetching = true
        let serial = prefetchSerial
        Task {
            let ok: Bool
            switch item.kind {
            case .window:
                let box = OSMWindows.box(route: route, index: item.index, frame: frame)
                ok = await OverpassLoader.shared.prefetch(key: item.key, south: box.south, west: box.west, north: box.north, east: box.east)
            case .detail:
                let corridor = OSMDetails.corridor(route: route, index: item.index, frame: frame)
                ok = await OverpassLoader.shared.prefetchDetails(key: item.key, corridor: corridor)
            case .roads:
                let corridor = OSMWindows.corridor(route: route, index: item.index, frame: frame)
                ok = await OverpassLoader.shared.prefetchRoads(key: item.key, corridor: corridor)
            case .stairs:
                let corridor = OSMStairWindows.corridor(route: route, index: item.index, frame: frame)
                ok = await OverpassLoader.shared.prefetchStairs(key: item.key, corridor: corridor)
            }
            guard serial == prefetchSerial else { return }
            osmPrefetching = false
            if ok {
                osmPrefetchDone.insert(item.key)
                model.prefetchMapDone = osmPrefetchDone.count
            } else {
                osmPrefetchRetryAfter = Date().addingTimeInterval(60)
            }
        }
    }

    /// Forgets what has been read from OpenStreetMap (the downloads on disk stay) so that it is read and painted again.
    func resetMapData() {
        courseSerial += 1
        osmStatus = [:]
        osmWaitStart = nil
        osmWater = [:]
        resetSurfaces()
        osmDetailStatus = [:]
        osmDetailData = [:]
        osmFarStatus = [:]
        osmFarStreets = [:]
        osmStairStatus = [:]
        pieceStairs = [:]
        resetLandCover()
    }
}
