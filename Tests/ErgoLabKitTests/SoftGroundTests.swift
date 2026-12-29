// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Testing
import simd
@testable import ErgoLabKit

/// Grass tracks, sand, mud, and what rain does to a path.
@Suite struct SoftGroundTests {
    private func way(_ tags: [String: String]) -> RideWay? { RideWay.make(tags: tags, points: [SIMD2(-10, 0), SIMD2(410, 0)]) }

    @Test func softSurfacesAreReadFromTheMap() {
        #expect(way(["highway": "track", "tracktype": "grade5"])?.surface == .meadow)
        #expect(way(["highway": "track", "tracktype": "grade5", "surface": "gravel"])?.surface == .track)     // the surface goes first
        #expect(way(["highway": "track", "surface": "grass"])?.surface == .meadow)
        #expect(way(["highway": "path", "surface": "sand"])?.surface == .sand)
        #expect(way(["highway": "track", "surface": "mud"])?.surface == .mud)
        // As wide as a track or a path; the mapped width goes first.
        #expect(way(["highway": "track", "surface": "mud"])?.width == 3 && way(["highway": "path", "surface": "mud"])?.width == nil)
        #expect(abs((way(["highway": "path", "surface": "grass"])?.width ?? 0) - 1.4) < 0.001 && way(["highway": "track", "surface": "grass"])?.width == nil)
        #expect(way(["highway": "track", "surface": "sand", "width": "2"])?.width == 2)
        // A road stays a road.
        #expect(way(["highway": "unclassified", "surface": "sand"])?.surface == .gravel)
    }

    @Test func noMeadowUnderTrees() throws {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13))
        let route = LocalRoute(points: stride(from: 0.0, through: 400, by: 10).map { frame.geo(east: $0, north: 0) }.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }, frame: frame)
        func surface(_ tags: [String: String], _ land: LandClass) throws -> RoadSurface? {
            RideWayMatcher.samples(route: route, indices: 20..<21, ways: [try #require(way(tags))], pathPenalty: 0, landClass: { _ in land }).first??.surface
        }
        let track = ["highway": "track", "tracktype": "grade5"], path = ["highway": "path", "surface": "grass"]
        #expect(try surface(track, .meadow) == .meadow && surface(track, .forest) == .track)
        #expect(try surface(path, .meadow) == .meadow && surface(path, .forest) == .forestTrail)
    }

    private func pixel(_ surface: RoadSurface, season: LiveSeason = .summer, wet: Bool = false) -> SIMD3<Double> {
        let pixels = RoadTextureBaker.bake(surface: surface, width: 64, height: 128, season: season, wet: wet)
        var sum = SIMD3<Double>()
        for row in 0..<128 { for column in 16..<48 { let i = (row * 64 + column) * 4; sum += SIMD3(Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2])) } }
        return sum / Double(128 * 32)
    }

    @Test func coloursFollowSeasonAndRain() {
        let summer = pixel(.meadow), autumn = pixel(.meadow, season: .autumn)
        #expect(summer.y > summer.x * 1.1 && autumn.x > autumn.y)
        #expect(pixel(.sand).sum() > 1.6 * pixel(.trail).sum() && pixel(.mud).sum() < 0.9 * pixel(.trail).sum())
        for surface in [RoadSurface.trail, .forestTrail, .track, .meadow, .sand, .mud] { #expect(pixel(surface, wet: true).sum() < 0.97 * pixel(surface).sum()) }
        #expect(pixel(.asphalt, wet: true) == pixel(.asphalt))
    }

    /// 600 m of way in 3 m pieces, climbing by `slope`.
    private func puddles(_ surface: RoadSurface, wet: Bool, slope: Float = 0, half: Float = 0.7) -> MeshData {
        var mesh = MeshData()
        func station(_ i: Int) -> RoadStation {
            let y = Float(i) * 3 * slope
            return RoadStation(center: SIMD3(Float(i) * 3, y, 0), leftY: y - 0.02, rightY: y + 0.02, tangent: SIMD2(1, 0), halfWidth: half)
        }
        for i in 0..<200 { PuddleMesh.add(surface: surface, from: station(i), to: station(i + 1), index: i, seed: 7, wet: wet, into: &mesh) }
        return mesh
    }

    @Test func puddlesNeedRainAndLevelGround() {
        #expect(!puddles(.trail, wet: true).isEmpty && puddles(.trail, wet: false).isEmpty)
        #expect(puddles(.trail, wet: true, slope: 0.12).isEmpty)
        #expect(!puddles(.mud, wet: false).isEmpty && puddles(.mud, wet: true).triangleCount > puddles(.mud, wet: false).triangleCount)
        for surface in [RoadSurface.sand, .boardwalk, .asphalt] { #expect(puddles(surface, wet: true).isEmpty) }
        #expect(puddles(.mud, wet: true).triangleCount < 200 * 2 * 33)
    }

    @Test func puddlesLieFlatInsideTheWay() {
        let path = puddles(.trail, wet: true), track = puddles(.track, wet: true, half: 1.5)
        for (mesh, half) in [(path, Float(0.7)), (track, Float(1.5))] {
            #expect(mesh.positions.allSatisfy { abs($0.z) < half && $0.y > -0.02 && $0.y < 0.05 })
            #expect(mesh.normals.allSatisfy { $0.y > 0.99 })
        }
        // In the ruts of a track, not between them.
        #expect(track.positions.allSatisfy { abs($0.z) > 0.2 })
        #expect(puddles(.trail, wet: true).positions == path.positions)
    }

    @Test func puddlesComeWithTheChunk() throws {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13))
        let route = LocalRoute(points: stride(from: 0.0, through: 400, by: 10).map { frame.geo(east: $0, north: 0) }.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }, frame: frame)
        func chunk(_ season: LiveSeason, wet: Bool, height: Double = 500) throws -> SceneryChunkData {
            let params = SceneryParams(season: season, latitude: 47, baseHeight: 0, surface: .trail, isWet: wet)
            return try #require(SceneryChunk.build(route: route, from: 0, to: 250, params: params, heightAt: { _, _ in height }))
        }
        #expect(try !chunk(.summer, wet: true).puddles.isEmpty && chunk(.summer, wet: false).puddles.isEmpty)
        #expect(try chunk(.winter, wet: true, height: 2500).puddles.isEmpty)                  // under trodden snow
    }

    @Test func soundAndSplashes() {
        #expect(GroundContact.on(.trail, snowy: false, wet: true) == .mud && GroundContact.on(.trail, snowy: false, wet: false) == .earth)
        #expect(GroundContact.on(.sand, snowy: false, wet: true) == .sand && GroundContact.on(.mud, snowy: true, wet: true) == .snow)
        func puff(_ surface: RoadSurface, _ rain: PrecipitationKind, snowy: Bool = false) -> GroundPuffKind? {
            .on(surface, snowy: snowy, precipitation: rain, season: .summer, inTunnel: false)
        }
        #expect(puff(.mud, .none) == .mud && puff(.trail, .rain) == .mud && puff(.trail, .none) == .dust)
        #expect(puff(.sand, .none) == .dust && puff(.sand, .rain) == nil && puff(.meadow, .none) == nil && puff(.mud, .none, snowy: true) == .snow)
    }

    @Test func thePuddleHasTheColourOfTheSky() {
        let sky = SIMD3<Float>(0.2, 0.4, 0.8), table = ObjectPalette.shadedRGBA(season: .summer, factor: 0.3, puddle: sky)
        for row in 0..<ObjectPalette.shadeRows {
            let i = (row * ObjectPalette.count + ObjectPalette.Index.puddle) * 4
            #expect(Array(table[i..<(i + 3)]) == [51, 102, 204])
        }
    }
}
