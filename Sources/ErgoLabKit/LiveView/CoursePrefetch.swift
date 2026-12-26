// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// What a whole course needs from the network, worked out in advance so it can be put into the cache before the ride.
public enum CoursePrefetch {
    /// Every elevation tile the live view can ask for while riding the route: the same rings as the scene uses (the tile under the rider and its
    /// eight neighbours at zoom 14, 12 and 10) plus the neighbours to the east and south that the scene needs for the heights at a tile's edge.
    /// Ordered so that the start of the course comes first (the few coarse tiles before the fine ones).
    public static func terrainTiles(route: LocalRoute, frame: LocalFrame) -> [TileID] {
        guard !route.isEmpty else { return [] }
        var seen = Set<TileID>()
        var out: [TileID] = []
        func add(_ id: TileID) { if seen.insert(id).inserted { out.append(id) } }
        for (zoom, spacing) in [(10, 500.0), (12, 500.0), (14, 100.0)] {
            for centre in route.tiles(from: 0, to: route.totalMeters, frame: frame, zoom: zoom, sampleEvery: spacing) {
                for dy in -1...1 {
                    for dx in -1...1 {
                        let id = TileID(zoom: zoom, x: centre.x + dx, y: centre.y + dy)
                        add(id)
                        add(id.east)
                        add(id.south)
                        add(id.southEast)
                    }
                }
            }
        }
        return out
    }
}
