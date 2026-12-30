// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Testing
import simd
@testable import ErgoLabKit

/// Dense grass beside a ride that runs east along north = 0.
@Suite struct GrassMeshTests {
    private static let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13))
    private static let route = LocalRoute(points: stride(from: 0.0, through: 400, by: 10).map { frame.geo(east: $0, north: 0) }
        .map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }, frame: frame)
    private let green = SIMD3<Float>(0.3, 0.5, 0.2)

    private func build(_ index: Int = 5, season: LiveSeason = .summer, surface: RoadSurface = .asphalt, density: Double = 1, height: Double = 600,
                       land: LandClass? = nil, obstacles: GrassMesh.Obstacles = .init(), slope: Double = 0) -> GrassMesh.Piece? {
        var map: LandCoverMap?
        if let land {
            var cover = LandCoverMap(minEast: -500, minNorth: -500, maxEast: 900, maxNorth: 500), data = OSMData()
            data.polygons = [OSMPolygon(landClass: land, ring: [SIMD2(-400, -400), SIMD2(800, -400), SIMD2(800, 400), SIMD2(-400, 400), SIMD2(-400, -400)])]
            cover.paint(data)
            map = cover
        }
        let params = SceneryParams(season: season, latitude: 47, baseHeight: 0, surface: surface, seed: 7, density: density, surfaces: RouteSurfaces(fallback: surface), isWet: false)
        return GrassMesh.build(route: Self.route, index: index, params: params, landCover: map, obstacles: obstacles, heightAt: { _, n in height + n * slope }) { _, _ in green }
    }

    @Test func itGrowsBesideTheWayAndNotOnIt() throws {
        let mesh = try #require(build()).mesh, half = Float(RouteSurfaces(fallback: .asphalt).width(at: 110) / 2)
        #expect(mesh.triangleCount > 9000 && mesh.triangleCount < 21000)
        #expect(mesh.positions.allSatisfy { abs($0.z) > half - 0.15 && abs($0.z) < half + Float(GrassMesh.reach) + 1 && $0.x > 98.5 && $0.x < 121.5 })
        #expect(mesh.positions.contains { $0.z > 4 } && mesh.positions.contains { $0.z < -4 })
        #expect(mesh.positions.allSatisfy { $0.y > 600 - Float(SceneryRules.roadTrench(distance: 0)) - 0.1 && $0.y < 600.8 })
        // Closer together at the way.
        let near = mesh.positions.filter { abs($0.z) < half + 3 }.count, far = mesh.positions.filter { abs($0.z) > half + 8 }.count
        #expect(near > far * 2)
        #expect(mesh.positions == build()?.mesh.positions)
    }

    @Test func noGrassOnRockInTownInSnowOrOnASteepWall() throws {
        for land in [LandClass.rock, .water, .scree] { #expect(try #require(build(land: land)).mesh.isEmpty) }
        #expect(try #require(build(season: .winter, height: 2200)).mesh.isEmpty)
        #expect(try #require(build(slope: 3)).mesh.isEmpty)
        let meadow = try #require(build(land: .meadow)).mesh.triangleCount
        #expect(try #require(build(land: .forest)).mesh.triangleCount < meadow * 4 / 5)
        #expect(try #require(build(density: 0.3)).mesh.triangleCount < meadow / 2)
    }

    @Test func inAVillageItGrowsOnlyWhereTheGroundIsLawn() throws {
        let meadow = try #require(build(land: .meadow)).mesh.triangleCount
        var town = 0
        for index in 2..<18 {
            let mesh = try #require(build(index, land: .urban)).mesh
            town += mesh.triangleCount
            // Mown: no blade as high as in a meadow, and none in the middle of a paved place.
            #expect(mesh.positions.allSatisfy { $0.y < 600.5 })
            #expect(mesh.positions.allSatisfy { p in
                [-2.5, 0, 2.5].contains { x in [-2.5, 0, 2.5].contains { z in GroundClassifier.lawn(east: Double(p.x) + x, north: Double(-p.z) + z) > 0 } }
            })
        }
        #expect(town > meadow * 16 / 10 && town < meadow * 16 * 8 / 10)
        func ground(_ lawn: Float) -> SIMD3<Float> {
            GroundClassifier.sample(altitude: 600, slopeDegrees: 2, noiseLarge: 0.5, noiseMedium: 0.5, noiseFine: 0.5, season: .summer, latitude: 47, land: .urban, lawn: lawn).albedo
        }
        #expect(ground(1).y - ground(1).z > ground(0).y - ground(0).z + 0.1)
    }

    @Test func streetsHousesAndStreamsStayFree() throws {
        var details = OSMData(), land = OSMData()
        details.streets = [OSMStreet(kind: .minor, points: [SIMD2(110, 80), SIMD2(110, 0)]), OSMStreet(kind: .secondary, points: [SIMD2(0, 1), SIMD2(400, 1)])]
        details.buildings = [OSMBuilding(ring: [SIMD2(102, -6), SIMD2(108, -6), SIMD2(108, -12), SIMD2(102, -12), SIMD2(102, -6)], wallHeight: 5, roof: .flat, hasTower: false)]
        land.waterways = [OSMWaterway(width: 2, points: [SIMD2(116, -60), SIMD2(116, 60)])]
        let blocked = GrassMesh.Obstacles(details: details, land: land, route: Self.route, surfaces: RouteSurfaces(fallback: .asphalt))
        let mesh = try #require(build(obstacles: blocked)).mesh
        #expect(!mesh.positions.contains { abs($0.x - 110) < 2.4 && $0.z < -4 })
        #expect(!mesh.positions.contains { $0.x > 102.5 && $0.x < 107.5 && $0.z > 6.5 && $0.z < 11.5 })
        #expect(!mesh.positions.contains { abs($0.x - 116) < 0.7 })
        // The street that is the ride's own road takes no grass away at its edges.
        #expect(mesh.positions.contains { $0.x < 107 && $0.z < -3.2 && $0.z > -4.5 })
    }

    @Test func aBladeStartsInTheColourOfTheGround() throws {
        let piece = try #require(build()), width = GrassMesh.textureWidth
        let foot = ((GrassMesh.textureHeight - 1) * width + 1) * 4, tip = 4
        #expect(abs(Int(piece.pixels[foot + 1]) - 128) <= 1)
        #expect(piece.pixels[tip + 1] > piece.pixels[foot + 1] + 20)
        // The foot of every tuft is at the lower rim of the texture.
        #expect(piece.mesh.uvs.allSatisfy { $0.y >= GrassMesh.footV - 1e-5 && $0.y <= GrassMesh.tipV + 1e-5 && $0.x > 0 && $0.x < 1 })
    }

    @Test func withoutKnownGroundThereIsNoPiece() {
        let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 0, surface: .asphalt, seed: 7, density: 1, surfaces: RouteSurfaces(fallback: .asphalt), isWet: false)
        #expect(GrassMesh.build(route: Self.route, index: 2, params: params, landCover: nil, obstacles: .init(), heightAt: { _, _ in 600 }) { _, _ in nil } == nil)
        #expect(build(4000) == nil)
    }

    @Test func groundPictureIsReadBetweenThePixels() {
        let picture = GroundPicture(size: 2, pixels: [0, 0, 0, 255, 255, 0, 0, 255, 0, 0, 255, 255, 255, 0, 255, 255])
        #expect(simd_length(picture.colour(0, 0)) < 1e-5)
        #expect(simd_length(picture.colour(0.5, 0) - SIMD3(0.5, 0, 0)) < 1e-5)
        #expect(simd_length(picture.colour(0.5, 0.5) - SIMD3(0.5, 0, 0.5)) < 1e-5)
        #expect(simd_length(picture.colour(1, 1) - SIMD3(1, 0, 1)) < 1e-5)
    }

    @Test func everyConnectionOfTheGraphLeadsSomewhere() {
        for lit in [false, true] {
            let text = GrassGraph.usda(lit: lit)
            var defined: Set<String> = [], node = ""
            for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if line.hasPrefix("def Shader") { node = "/" + line.split(separator: "\"")[1] }
                if line.contains(".connect") { continue }
                let words = line.split(separator: " ")
                if words.count >= 2, words[1].hasPrefix("outputs:") || (node.isEmpty && words[1].hasPrefix("inputs:")) { defined.insert(GrassGraph.materialPath + node + "." + words[1]) }
            }
            let targets = text.components(separatedBy: ".connect = <").dropFirst().map { String($0.prefix { $0 != ">" }) }
            #expect(targets.count > 25 && targets.allSatisfy(defined.contains))
            #expect(targets.contains { $0.hasSuffix(GrassGraph.windInput) } && targets.contains { $0.hasSuffix(GrassGraph.textureInput) })
        }
    }
}
