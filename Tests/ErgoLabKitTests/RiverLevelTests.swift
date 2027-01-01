// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd
import Testing
@testable import ErgoLabKit

/// A winding river, 12 km from west to east, that falls 80 cm per kilometre (too little of its box is water to count as a lake).
@Suite struct RiverLevelTests {
    private static let length = 12_000.0
    private static func middle(_ e: Double) -> Double { 3000 * sin(e / 1900) }
    private static func level(_ e: Double) -> Double { 201 - e * 0.0008 }
    /// The elevation data: bumps of up to 15 cm on the water, and a bank in the last 15 m before the northern shore.
    private static func ground(_ e: Double, _ n: Double) -> Double {
        level(e) + 0.15 * sin(e * 0.21) * sin(n * 0.17) + max(n - middle(e) - 85, 0) * 0.17
    }
    private static let ring: [SIMD2<Double>] = {
        let along = stride(from: 0.0, through: length, by: 10).map { $0 }
        return along.map { SIMD2($0, middle($0) - 100) } + along.reversed().map { SIMD2($0, middle($0) + 100) }
    }()
    private static func river() -> WaterMesh.Result {
        var data = OSMData()
        data.polygons = [OSMPolygon(landClass: .water, ring: ring)]
        return WaterMesh.build(data, heightAt: ground)
    }

    @Test func aWideRiverIsLevelAndReachesItsShores() {
        let result = Self.river(), mesh = result.mesh
        #expect(result.steepLeftOut == 0 && result.skipped == 0)
        var area = 0.0
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let (a, b, c) = (mesh.positions[Int(mesh.indices[t])], mesh.positions[Int(mesh.indices[t + 1])], mesh.positions[Int(mesh.indices[t + 2])])
            area += Double(abs((b.x - a.x) * (c.z - a.z) - (c.x - a.x) * (b.z - a.z)) / 2)
        }
        // (The outline itself has an area of 240 ha.)
        #expect(abs(area - abs(PolygonTriangulator.signedArea(Self.ring))) < 24_000)
        for p in mesh.positions {
            let e = Double(p.x), n = Double(-p.z), height = Double(p.y)
            #expect(height > Self.ground(e, n) + 0.3)                                                  // never under the ground
            if n < Self.middle(e) + 60 { #expect(abs(height - 0.35 - Self.level(e)) < 0.25) }         // no bumps of its own
        }
        // A river is no lake: no boats, no mirror, no reeds.
        #expect(result.lakes.isEmpty && result.banks.isEmpty)
    }

    @Test func twoWindowsGetTheSameLevel() throws {
        // The second window knows the ground only from 1 km on.
        let all = RiverLevel(ring: Self.ring, holes: [], heightAt: Self.ground), part = RiverLevel(ring: Self.ring, holes: []) { $0 < 1000 ? nil : Self.ground($0, $1) }
        for e in stride(from: 1600.0, to: 11_000, by: 170) {
            let p = SIMD2(e, Self.middle(e)), one = try #require(all.level(at: p)), two = try #require(part.level(at: p))
            #expect(one == two)
        }
    }

    @Test func slopeWaterHasNoLevel() {
        #expect(RiverLevel(ring: Self.ring, holes: []) { e, _ in 900 - e * 0.02 }.isEmpty)
        #expect(RiverLevel(ring: Self.ring, holes: []) { _, _ in nil }.isEmpty)
    }

    @Test func hollowsAreFilledOnlySoFar() throws {
        let level = RiverLevel(ring: Self.ring, holes: [], heightAt: Self.ground), p = SIMD2(1500, Self.middle(1500)), height = try #require(level.level(at: p)).height
        #expect(abs(level.surface(at: p, ground: height - 0.3) - height) < 1e-9)
        #expect(abs(level.surface(at: p, ground: height - 5) - (height - 5 + RiverLevel.deepest)) < 1e-9)
        #expect(level.surface(at: p, ground: height + 2) == height + 2)
        #expect(level.isBank(at: p, ground: height + 2) && !level.isBank(at: p, ground: height + 9))
    }

    @Test func anOutlineKeepsItsShapeWithFewerPoints() {
        let reduced = PolygonTriangulator.reduce(Self.ring + [Self.ring[0]], tolerance: 3, maxPoints: 1200)
        #expect(reduced.count < Self.ring.count / 4)
        for (a, b) in zip(reduced, reduced.dropFirst() + [reduced[0]]) { #expect(a != b) }
        #expect(abs(PolygonTriangulator.signedArea(reduced) - PolygonTriangulator.signedArea(Self.ring)) < 24_000)
        #expect(PolygonTriangulator.reduce(Self.ring, tolerance: 0.001, maxPoints: 40).count <= 40)
    }
}
