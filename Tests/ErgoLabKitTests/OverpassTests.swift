// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Testing
import simd
@testable import ErgoLabKit

/// Bridges over the ride: the road runs east along north = 0, everything else crosses it at east = 100.
@Suite struct OverpassTests {
    private static let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13))
    private static let route: LocalRoute = {
        let points = stride(from: 0.0, through: 400, by: 10).map { x -> GeoPoint in
            let g = frame.geo(east: x, north: 0)
            return GeoPoint(latitude: g.latitude, longitude: g.longitude)
        }
        return LocalRoute(points: points, frame: frame)
    }()
    private let flat: (Double, Double) -> Double? = { _, _ in 500 }
    private let deck = [SIMD2(100.0, -8.0), SIMD2(100.0, 8.0)]

    /// The lowest point of a mesh over the ride's lanes that is above the road itself.
    private func lowest(_ mesh: MeshData) -> Float {
        mesh.positions.filter { abs($0.z) < 9 && abs($0.x - 100) < 4 }.map(\.y).min() ?? .infinity
    }

    @Test func deckIsRaisedOverTheRoad() throws {
        let extra = try #require(Overpass.raise(of: deck, lift: 0.28, route: Self.route, tunnels: [], bridges: [], heightAt: flat))
        // The underside is 4.6 m over the road.
        #expect(abs(500 + 0.28 + extra - 0.05 - 0.9 - (500.45 + 4.6)) < 1e-6)
        let inTunnel = try #require(Overpass.raise(of: deck, lift: 0.28, route: Self.route, tunnels: [80...120], bridges: [], heightAt: flat))
        #expect(inTunnel > extra + 1)
        // High enough already, not over the ride, the ride on a bridge of its own, or unknown heights.
        let valley: (Double, Double) -> Double? = { _, y in abs(y) < 5 ? 490 : 500 }
        #expect(Overpass.raise(of: deck, lift: 0.28, route: Self.route, tunnels: [], bridges: [], heightAt: valley) == 0)
        #expect(Overpass.raise(of: [SIMD2(100, 20), SIMD2(100, 40)], lift: 0.28, route: Self.route, tunnels: [], bridges: [], heightAt: flat) == 0)
        #expect(Overpass.raise(of: deck, lift: 0.28, route: Self.route, tunnels: [], bridges: [90...110], heightAt: flat) == 0)
        #expect(Overpass.raise(of: deck, lift: 0.28, route: Self.route, tunnels: [], bridges: [], heightAt: { _, _ in nil }) == nil)
        // The ride crosses over the bridge.
        #expect(Overpass.raise(of: deck, lift: 0.28, route: Self.route, tunnels: [], bridges: [], heightAt: { _, y in abs(y) < 5 ? 510 : 500 }) == 0)
    }

    @Test func railwayClimbsToItsBridge() {
        let bridge = OSMRailway(isPlatform: false, points: deck, isBridge: true)
        let north = OSMRailway(isPlatform: false, points: [SIMD2(100, 8), SIMD2(100, 60), SIMD2(100, 260)])
        let other = OSMRailway(isPlatform: false, points: [SIMD2(140, 20), SIMD2(140, 200)])
        for tunnel in [[], [OSMTunnel(kind: .secondary, points: [SIMD2(80, 0), SIMD2(120, 0)])]] {
            let mesh = StreetMesh.build(streets: [], railways: [bridge, north, other], heightAt: flat, avoiding: Self.route, tunnels: tunnel).mesh
            // Nothing hangs into the road (the end walls of the deck stand beside it).
            let overRoad = mesh.positions.indices.filter { abs(mesh.positions[$0].z) < 3.5 && abs(mesh.positions[$0].x - 100) < 4 }
            #expect(overRoad.allSatisfy { mesh.positions[$0].y > (tunnel.isEmpty ? 505.0 : 506.4) })
            // The track is high at the bridge and back on the ground after 120 m; the one beside it stays down.
            func top(_ from: Float, _ to: Float, _ x: Float) -> Float { mesh.positions.filter { -$0.z >= from && -$0.z <= to && abs($0.x - x) < 2.5 }.map(\.y).max() ?? 0 }
            #expect(top(9, 15, 100) > 505)
            #expect(top(60, 70, 100) < top(20, 30, 100) - 1)
            #expect(abs(top(150, 260, 100) - 500.37) < 0.01)
            #expect(abs(top(20, 200, 140) - 500.37) < 0.01)
        }
    }

    @Test func aWayDownToTheRoadEndsOnTheGround() {
        // A footbridge whose ramp comes down to the ride after 30 m.
        let way = [SIMD2(100.0, 8.0), SIMD2(130, 8), SIMD2(130, 0)]
        let ramps = Overpass.Ramps(ways: [way], bridges: [(deck, 5)], length: 60, route: Self.route)
        #expect(!ramps.isEmpty)
        #expect(ramps.raise(at: SIMD2(100, 8)) == 5)
        let raises = ramps.raises([SIMD2(100, 8), SIMD2(110, 8), SIMD2(120, 8), SIMD2(130, 0)], on: way)
        #expect(raises[0] == 5 && raises[1] < 5 && raises[2] < raises[1] && raises[3] == 0)
        #expect(ramps.raises([SIMD2(300, 50)], on: [SIMD2(280, 50), SIMD2(320, 50)]) == [0])
        #expect(Overpass.Ramps(ways: [way], bridges: [(deck, 0)], length: 60, route: nil).isEmpty)
    }
}
