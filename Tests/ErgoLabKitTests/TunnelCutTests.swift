// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd
import Testing
@testable import ErgoLabKit

/// No ground inside the tunnels of the ride's road (`TunnelCut`).
struct TunnelCutTests {
    private let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))

    /// 400 m to the east, with a tunnel from about 100 to 250 m.
    private func world() -> (route: LocalRoute, land: LandCoverMap) {
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        let route = LocalRoute(points: (0...8).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }, frame: frame)
        var data = OSMData()
        data.tunnels = [OSMTunnel(kind: .secondary, points: [SIMD2(100, 0), SIMD2(250, 0)])]
        var land = LandCoverMap(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300, cell: 10)
        land.paint(data)
        return (route, land)
    }

    /// A hill over the tunnel, `top` metres high.
    private func height(_ east: Double, top: Double) -> Double { 1000 + top * max(0, 1 - abs(east - 175) / 70) }

    /// Ground with a corner every 7 m, like the finest terrain.
    private func ground(top: Double) -> MeshData {
        var mesh = MeshData()
        let columns = 58, rows = 16
        for j in 0...rows { for i in 0...columns {
            let x = Double(i) * 7, z = Double(j - rows / 2) * 7
            mesh.positions.append(SIMD3(Float(x), Float(height(x, top: top)), Float(z)))
            mesh.uvs.append(SIMD2(Float(x), Float(z)))
        } }
        for j in 0..<rows { for i in 0..<columns {
            let a = UInt32(j * (columns + 1) + i), b = a + UInt32(columns + 1)
            mesh.indices += [a, b, a + 1, a + 1, b, b + 1]
        } }
        return mesh
    }

    private func cut(top: Double) -> (cut: TunnelCut, before: MeshData, after: MeshData) {
        let (route, land) = world()
        func height(_ east: Double, _ north: Double) -> Double? { self.height(east, top: top) }
        let levels = RoadLevels.make(route: route, landCover: land, from: 0, to: route.totalMeters, heightAt: height)
        let cut = TunnelCut(route: route, surfaces: RouteSurfaces(samples: [], fallback: .asphalt), levels: levels, heightAt: height), before = ground(top: top)
        return (cut, before, cut.apply(to: before))
    }

    private func area(_ mesh: MeshData) -> Float {
        stride(from: 0, to: mesh.indices.count, by: 3).reduce(0) { sum, t in
            let p = (0..<3).map { mesh.positions[Int(mesh.indices[t + $0])] }
            return sum + abs(simd_cross(p[1] - p[0], p[2] - p[0]).y) / 2
        }
    }

    /// Heights of a mesh straight over a place.
    private func heights(_ mesh: MeshData, _ x: Float, _ z: Float) -> [Float] {
        stride(from: 0, to: mesh.indices.count, by: 3).compactMap { t in
            let p = (0..<3).map { mesh.positions[Int(mesh.indices[t + $0])] }
            let a = SIMD2(p[1].x - p[0].x, p[1].z - p[0].z), b = SIMD2(p[2].x - p[0].x, p[2].z - p[0].z), q = SIMD2(x - p[0].x, z - p[0].z), d = a.x * b.y - a.y * b.x
            guard abs(d) > 1e-6 else { return nil }
            let u = (q.x * b.y - q.y * b.x) / d, v = (a.x * q.y - a.y * q.x) / d
            return u >= 0 && v >= 0 && u + v <= 1 ? p[0].y + (p[1].y - p[0].y) * u + (p[2].y - p[0].y) * v : nil
        }
    }

    @Test func aLowHillDoesNotLieOnTheRoadInTheTunnel() {
        let (cut, before, after) = cut(top: 3)
        #expect(cut.keys.count == 1 && !cut.isEmpty)
        for x in stride(from: Float(130), through: 220, by: 4.3) {
            for z in [Float(-3.5), -1, 0.3, 2, 3.7] {
                #expect(!heights(before, x, z).isEmpty)
                #expect(heights(after, x, z).isEmpty, "ground at \(x), \(z)")
            }
            // Outside the walls it is all there.
            for z in [Float(-6), 6] { #expect(!heights(after, x, z).isEmpty) }
        }
        #expect(!heights(after, 60, 0.3).isEmpty && !heights(after, 320, 0.3).isEmpty)
    }

    @Test func aHighHillStaysOverTheRoof() {
        let (_, _, after) = cut(top: 40)
        for x in stride(from: Float(140), through: 210, by: 6.1) { #expect(heights(after, x, 0.4).allSatisfy { $0 > 1000 + TunnelMesh.clearHeight } && !heights(after, x, 0.4).isEmpty) }
        // Near the portals the hill is between the road and the roof.
        #expect(heights(after, 110, 0.4).isEmpty)
    }

    @Test func onlyTheTubeIsMissing() {
        let (cut, before, after) = cut(top: 3)
        // The whole length of the tunnel, and (3 + 0.9 + 0.4) m to each side.
        let range = cut.keys[0].range, wanted = Float(range.upperBound - range.lowerBound) * 8.6
        #expect(abs(area(before) - area(after) - wanted) < 2)
        for t in stride(from: 0, to: after.indices.count, by: 3) {
            let p = (0..<3).map { after.positions[Int(after.indices[t + $0])] }
            #expect(simd_cross(p[1] - p[0], p[2] - p[0]).y > -1e-3)          // (none is turned over)
        }
        // The picture of the ground stays where it is.
        for (p, uv) in zip(after.positions, after.uvs) { #expect(abs(p.x - uv.x) < 0.01 && abs(p.z - uv.y) < 0.01) }
    }

    @Test func groundWithoutATunnelStaysAsItIs() {
        let mesh = ground(top: 3), route = world().route
        let none = TunnelCut(route: route, surfaces: RouteSurfaces(samples: [], fallback: .asphalt), levels: RoadLevels()) { _, _ in 1000 }
        #expect(none.isEmpty && none.keys.isEmpty && none.apply(to: mesh) == mesh)
    }

    /// The road chunks, the ground and the rider ask for other ranges and have to find the same portals.
    @Test func aTunnelBeginsAtTheSamePlaceWhateverRangeIsSearched() {
        let (route, land) = world()
        let all = TunnelMesh.routeIntervals(route: route, tunnels: land.tunnels, from: 0, to: route.totalMeters)
        #expect(all.count == 1)
        for from in [1.0, 20, 37.5, 70] { #expect(TunnelMesh.routeIntervals(route: route, tunnels: land.tunnels, from: from, to: 390) == all) }
    }

    @Test func noMarkerPostsAndAFloorInTheTube() throws {
        let (route, land) = world()
        let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 1000, surface: .asphalt)
        let data = try #require(SceneryChunk.build(route: route, from: 0, to: 390, params: params, landCover: land) { east, _ in self.height(east, top: 3) })
        let red = ObjectPalette.uv(ObjectPalette.Index.postRed), posts = zip(data.objects.positions, data.objects.uvs).filter { $0.1 == red }.map(\.0.x)
        #expect(posts.contains { $0 < 90 } && posts.contains { $0 > 260 })
        #expect(!posts.contains { $0 > 105 && $0 < 245 })
        #expect(heights(data.objects, 175.3, 3.5).contains { abs($0 - (SceneryChunk.roadLift - 0.05)) < 0.02 })
    }
}
