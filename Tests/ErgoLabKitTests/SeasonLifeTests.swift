// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Trees in blossom, butterflies and fireflies.
@Suite struct SeasonLifeTests {
    @Test func someTreesBloomInSpringInTheValleys() {
        func share(_ season: LiveSeason, birch: Bool = false, altitude: Double = 600, inForest: Bool = false) -> Double {
            Double((0..<1000).filter { Blossom.colours(season: season, birch: birch, altitude: altitude, treeline: 2000, inForest: inForest, seed: UInt64($0)) != nil }.count) / 1000
        }
        #expect(share(.spring) > 0.4 && share(.spring) < 0.6 && share(.spring, inForest: true) > 0.05 && share(.spring, inForest: true) < 0.2)
        #expect(share(.summer) == 0 && share(.autumn) == 0 && share(.winter) == 0 && share(.spring, birch: true) == 0 && share(.spring, altitude: 1500) == 0)
        // The near and the far form of a tree have the same colours.
        let crown = (ObjectPalette.Index.blossomPink, ObjectPalette.Index.blossomRose), wanted = [crown.0, crown.1].map(ObjectPalette.uv)
        var near = MeshData(), far = MeshData(), green = MeshData()
        PlantMesh.broadleaf(into: &near, base: .zero, height: 9, season: .spring, birch: false, seed: 4, full: true, crown: crown)
        PlantMesh.reducedBroadleaf(into: &far, base: .zero, height: 9, season: .spring, birch: false, seed: 4, crown: crown)
        PlantMesh.broadleaf(into: &green, base: .zero, height: 9, season: .spring, birch: false, seed: 4, full: true)
        for mesh in [near, far] {
            #expect(wanted.allSatisfy { mesh.uvs.contains($0) } && !mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.leaf)) && !mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.leafLight)))
        }
        #expect(green.triangleCount == near.triangleCount && !green.uvs.contains(wanted[0]))
        #expect(ObjectPalette.Index.blossomRose == ObjectPalette.count - 1)
    }

    @Test func whatFliesWhen() {
        let fair = WeatherChoice.partlyCloudy.conditions
        func kind(_ season: LiveSeason, _ elevation: Double, _ sky: SkyConditions, _ rain: PrecipitationKind = .none) -> MeadowInsects.Kind? { MeadowInsects.kind(season: season, sunElevation: elevation, sky: sky, precipitation: rain) }
        #expect(kind(.summer, 40, fair) == .butterflies && kind(.summer, -20, fair) == .fireflies && kind(.summer, 2, fair) == nil)
        for season in [LiveSeason.spring, .autumn, .winter] { #expect(kind(season, 40, fair) == nil && kind(season, -20, fair) == nil) }
        #expect(kind(.summer, 40, WeatherChoice.showers.conditions, .rain) == nil && kind(.summer, 40, WeatherChoice.foggy.conditions) == nil && kind(.summer, 40, WeatherChoice.overcast.conditions) == nil)
    }

    @Test func insectsKeepTheirPlaceWhileTheRiderPasses() {
        let route = LaneArrowTests.route
        for kind in [MeadowInsects.Kind.butterflies, .fireflies] {
            func spots(_ s: Double, free: Bool = true) -> [MeadowInsects.Spot] { MeadowInsects.spots(kind, route: route, at: s, halfWidth: { _ in 3 }, isFree: { _, _ in free }) { _, _ in 400 } }
            let now = spots(100), later = spots(124)
            #expect(now.count > 5 && now.count < 120 && now == spots(100) && spots(100, free: false).isEmpty)
            // Those that are in reach of both are the same.
            #expect(now.filter { $0.place.x > 130 && $0.place.x < 200 } == later.filter { $0.place.x > 130 && $0.place.x < 200 })
            for spot in now {
                #expect(spot.place.y > 400.5 && spot.place.y < 401.8 && spot.own >= 0 && spot.own < 64)
                #expect(route.distanceToRoute(east: Double(spot.place.x), north: Double(-spot.place.z)) > 3.8)
            }
            let mesh = MeadowInsects.mesh(kind, now), parts = kind == .butterflies ? 2 : 1
            #expect(mesh.triangleCount == now.count * 2 * parts)
            for (index, uv) in mesh.uvs.enumerated() {
                let own = ((uv.y + 0.5) / 2).rounded(.down), part = ((uv.x + 0.5) / 2).rounded(.down)
                #expect(Int(own) == now[index / (4 * parts)].own && Int(part) == index / 4 % parts)
            }
            #expect(MeadowInsects.spots(kind, route: route, at: 100, halfWidth: { _ in 3 }, isFree: { _, _ in true }) { _, _ in 2600 }.isEmpty)
        }
    }

    @Test func theGraphsUseTheLight() {
        for kind in [MeadowInsects.Kind.butterflies, .fireflies] { #expect(MeadowInsectGraph.usda(kind).contains("= <\(MeadowInsectGraph.materialPath).inputs:light>")) }
    }
}
