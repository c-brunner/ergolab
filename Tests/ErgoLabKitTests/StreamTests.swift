// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Testing
import simd
@testable import ErgoLabKit

/// Streams that cross the ride, which runs east along north = 0.
@Suite struct StreamTests {
    private static let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13))
    private static let route = LocalRoute(points: stride(from: 0.0, through: 400, by: 10).map { frame.geo(east: $0, north: 0) }
        .map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }, frame: frame)

    private func build(_ ways: [OSMWaterway], on surface: RoadSurface, bridge: Bool = false, heightAt: (Double, Double) -> Double? = { _, _ in 500 }) -> WaterMesh.Result {
        var data = OSMData()
        data.waterways = ways
        var map = LandCoverMap(minEast: -500, minNorth: -500, maxEast: 900, maxNorth: 500)
        if bridge {
            var land = OSMData()
            land.bridges = [OSMBridge(kind: .minor, points: [SIMD2(80, 0), SIMD2(120, 0)])]
            map.paint(land)
        }
        let levels = RoadLevels.make(route: Self.route, landCover: map, from: 0, to: 400, heightAt: heightAt)
        return WaterMesh.build(data, crossings: .init(route: Self.route, surfaces: RouteSurfaces(fallback: surface), levels: levels), heightAt: heightAt)
    }
    private let across = OSMWaterway(width: 2, points: [SIMD2(100, 60), SIMD2(100, -60)])
    /// The nearest that the water comes to the line of the ride.
    private func gap(_ mesh: MeshData) -> Float {
        (0..<mesh.triangleCount).map { t -> Float in
            let z = (0..<3).map { mesh.positions[Int(mesh.indices[t * 3 + $0])].z }
            return (z.min() ?? 0) * (z.max() ?? 0) <= 0 ? 0 : min(abs(z.min() ?? 0), abs(z.max() ?? 0))
        }.min() ?? .infinity
    }

    @Test func aStreamRunsUnderARoadThroughAPipe() {
        let road = build([across], on: .asphalt)
        #expect(gap(road.streams) > 3 && gap(road.streams) < 5)
        #expect(!road.objects.isEmpty && road.fords.isEmpty)
        // One mouth on each side, beside the road and not on it.
        #expect(road.objects.positions.contains { $0.z > 3 } && road.objects.positions.contains { $0.z < -3 })
        #expect(road.objects.positions.allSatisfy { abs($0.z) > 3 && abs($0.z) < 5 && abs($0.x - 100) < 2 })
        #expect(gap(build([across], on: .track).streams) > 1.5)
    }

    @Test func aNarrowTrailIsWaded() throws {
        let trail = build([across], on: .rocky)
        #expect(gap(trail.streams) == 0)
        let ford = try #require(trail.fords.first)
        #expect(trail.fords.count == 1 && ford.contains(100) && ford.upperBound - ford.lowerBound < 4)
        // Stones beside the line of the runner, never on it.
        #expect(!trail.objects.isEmpty && trail.objects.positions.allSatisfy { abs($0.z) > 0.12 && abs($0.z) < 1.1 && $0.y < 500.4 })
    }

    @Test func waterStaysUnderABridge() {
        let result = build([across], on: .asphalt, bridge: true)
        #expect(gap(result.streams) == 0 && result.objects.isEmpty)
    }

    @Test func pipesOfTheMapAreNotDrawnButTheirMouths() {
        let parts = [OSMWaterway(width: 2, points: [SIMD2(100, 60), SIMD2(100, 9)]),
                     OSMWaterway(width: 2, points: [SIMD2(100, 9), SIMD2(100, -12)], isCovered: true),
                     OSMWaterway(width: 2, points: [SIMD2(100, -12), SIMD2(100, -60)])]
        let result = build(parts, on: .rocky)
        #expect(abs(gap(result.streams) - 9) < 0.1 && result.fords.isEmpty)
        #expect(result.objects.positions.contains { abs($0.z + 9) < 0.5 } && result.objects.positions.contains { abs($0.z - 12) < 0.5 })
    }

    @Test func aStreamBesideTheRideHasNoMouths() {
        let result = build([OSMWaterway(width: 2, points: [SIMD2(20, 30), SIMD2(60, 2), SIMD2(200, 1), SIMD2(240, 30)])], on: .asphalt)
        #expect(!result.streams.isEmpty && gap(result.streams) > 2 && result.objects.isEmpty)
    }

    @Test func streamsFollowTheGround() {
        // A hump between two mapped points 100 m apart: the water goes over it instead of through it.
        func ground(_ east: Double, _ north: Double) -> Double? { 500 + 6 * exp(-pow((north - 250) / 20, 2)) }
        let line = OSMWaterway(width: 2, points: [SIMD2(300, 200), SIMD2(300, 300)])
        let mesh = build([line], on: .asphalt, heightAt: ground).streams
        for p in mesh.positions { #expect(abs(Double(p.y) - (ground(0, Double(-p.z)) ?? 0) - 0.15) < 0.01) }
        #expect((mesh.positions.map(\.y).max() ?? 0) > 505.5)
        #expect(mesh.triangleCount > 8 && build([line], on: .asphalt).streams.triangleCount == 2)
    }

    @Test func waterThatFallsIsWhite() {
        let line = OSMWaterway(width: 2, points: [SIMD2(300, 200), SIMD2(300, 300)])
        func looks(_ rise: Double) -> Set<Int> {
            Set(build([line], on: .asphalt, heightAt: { _, north in 500 + max(north - 250, 0) * rise }).streams.uvs.map { Int($0.x * Float(StreamLook.allCases.count)) })
        }
        #expect(looks(0.2) == [StreamLook.calm.rawValue] && looks(1.2).isSuperset(of: [StreamLook.calm.rawValue, StreamLook.falls.rawValue]))
        #expect(looks(0.4).contains(StreamLook.rapid.rawValue) && !looks(0.4).contains(StreamLook.falls.rawValue))
    }

    @Test func waterRunsDownstreamAndFasterWhereItIsSteep() {
        // Down to the south, first gently, then steeply.
        let line = OSMWaterway(width: 2, points: [SIMD2(300, 300), SIMD2(300, 200), SIMD2(300, 100)])
        let mesh = build([line], on: .asphalt, heightAt: { _, north in 500 + (north > 200 ? (north - 200) * 0.05 : (north - 200)) }).streams
        let far = mesh.positions.indices.sorted { mesh.positions[$0].z < mesh.positions[$1].z }
        #expect(zip(far, far.dropFirst()).allSatisfy { mesh.uvs[$0].y <= mesh.uvs[$1].y + 1e-4 })
        func growth(_ from: Float, _ to: Float) -> Float {
            let v = { (z: Float) in mesh.uvs[mesh.positions.indices.min { abs(mesh.positions[$0].z - z) < abs(mesh.positions[$1].z - z) }!].y }
            return v(to) - v(from)
        }
        // Per metre the picture is stretched, so with the same offset it moves faster.
        #expect(growth(-200, -100) < growth(-300, -200) / 2)
        #expect(StreamTexture.offset(seconds: 0.5) > StreamTexture.offset(seconds: 0.1) && (0...1).contains(StreamTexture.offset(seconds: 12345.6)))
    }

    @Test func theTextureRepeatsWithoutASeam() {
        let pixels = StreamTexture.bake(season: .summer), width = StreamTexture.width, height = StreamTexture.height
        #expect(pixels.count == width * height * 4)
        func difference(_ a: Int, _ b: Int) -> Int { (0..<(width * 4)).reduce(0) { $0 + abs(Int(pixels[a * width * 4 + $1]) - Int(pixels[b * width * 4 + $1])) } }
        #expect(difference(0, height - 1) < 3 * (difference(100, 101) + difference(300, 301)))
        func brightness(_ look: StreamLook) -> Int {
            let x = look.rawValue * width / 4 + width / 8
            return (0..<height).reduce(0) { $0 + Int(pixels[($1 * width + x) * 4]) }
        }
        #expect(brightness(.falls) > brightness(.rapid) && brightness(.rapid) > brightness(.calm))
        #expect(StreamTexture.bake(season: .winter) != pixels)
    }

    @Test func pipesAndDamsAreRead() throws {
        func way(_ id: Int, _ tags: String) -> String {
            "{\"type\":\"way\",\"id\":\(id),\"tags\":{\(tags)},\"geometry\":[{\"lat\":47,\"lon\":13},{\"lat\":47.001,\"lon\":13}]}"
        }
        let json = "{\"elements\":[" + [way(1, "\"waterway\":\"stream\",\"tunnel\":\"culvert\""), way(2, "\"waterway\":\"stream\",\"tunnel\":\"no\""),
                                        way(3, "\"waterway\":\"dam\""), way(4, "\"waterway\":\"stream\",\"intermittent\":\"yes\"")].joined(separator: ",") + "]}"
        let ways = try #require(OverpassParser.parse(Data(json.utf8), frame: Self.frame)).waterways
        #expect(ways.map(\.isCovered) == [true, false, false] && ways.map(\.width) == [2, 2, 1.2])
    }
}
