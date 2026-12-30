// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

@Suite struct BirdsAndMistTests {
    static let clear = SkyConditions(cloudCover: 0.2, fog: 0)

    @Test func birdsStayAboveTheGroundAndFlyForwards() throws {
        var seen = 0
        for piece in 0..<40 {
            let birds = try #require(BirdFlight.birds(piece: piece, route: LaneArrowTests.route) { _, _ in 200 })
            #expect(birds == BirdFlight.birds(piece: piece, route: LaneArrowTests.route) { _, _ in 200 } && birds.count <= 7)
            seen += birds.isEmpty ? 0 : 1
            for bird in birds {
                for time in [0.0, 3, 77.7, 5000] {
                    let now = BirdFlight.pose(bird, time: time), later = BirdFlight.pose(bird, time: time + 0.02)
                    #expect(now.position.y > 212 && now.wings >= -1.5 && now.wings <= 1.01)
                    let way = simd_normalize(later.position - now.position), nose = now.orientation.act(SIMD3<Float>(0, 0, -1))
                    #expect(simd_dot(way, nose) > 0.97)
                    // The wing towards the middle of the circle hangs lower.
                    let inner = simd_normalize(SIMD3(bird.centre.x - now.position.x, 0, bird.centre.z - now.position.z)), right = now.orientation.act(SIMD3<Float>(1, 0, 0))
                    #expect((simd_dot(right, inner) > 0) == (right.y < 0))
                }
            }
        }
        #expect(seen > 15 && seen < 38)
        #expect((0..<40).contains { BirdFlight.birds(piece: $0, route: LaneArrowTests.route) { _, _ in nil } == nil })
        #expect(BirdFlight.pieces(at: 0, total: 5000) == [0, 1, 2] && BirdFlight.pieces(at: 4900, total: 5000) == [6, 7])
    }

    @Test func birdsRestByNightAndInBadWeather() {
        #expect(BirdFlight.flies(sunElevation: 30, sky: Self.clear, precipitation: .none))
        #expect(!BirdFlight.flies(sunElevation: -3, sky: Self.clear, precipitation: .none) && !BirdFlight.flies(sunElevation: 30, sky: Self.clear, precipitation: .rain))
        #expect(!BirdFlight.flies(sunElevation: 30, sky: SkyConditions(cloudCover: 0.2, fog: 0.6), precipitation: .none))
    }

    @Test func mistOnlyInTheMorning() {
        func strength(_ elevation: Double, _ azimuth: Double, _ rain: PrecipitationKind = .none) -> Float { ValleyMist.strength(sunElevation: elevation, sunAzimuth: azimuth, sky: Self.clear, precipitation: rain) }
        #expect(strength(6, 80) > 0.8 && strength(12, 110) > 0.5)
        #expect(strength(6, 280) == 0 && strength(40, 150) == 0 && strength(-12, 60) == 0 && strength(6, 80, .rain) == 0)
    }

    @Test func mistLiesInTheValleyAndNotOnTheMountains() {
        // A valley along the north axis: flat for 400 m on each side, then steep.
        let height: (Double, Double) -> Double? = { x, _ in 500 + max(abs(x) - 400, 0) * 0.8 }
        let mesh = ValleyMist.mesh(around: SIMD2(50, 30), heightAt: height)
        #expect(!mesh.isEmpty && mesh.triangleCount < 16_000)
        for (p, uv) in zip(mesh.positions, mesh.uvs) {
            if abs(p.x) > 1500 { #expect(uv.x == 0 || Double(p.y) < 500 + (Double(abs(p.x)) - 400) * 0.8) }
            if abs(p.x) < 300, abs(p.z) < 1500 { #expect(uv.x > 0.9 && p.y > 505 && p.y < 600) }
        }
        // The same place has the same mist after the rider has moved on.
        let next = ValleyMist.mesh(around: SIMD2(50, 1000), heightAt: height)
        func levels(_ mesh: MeshData) -> [Float] { mesh.positions.filter { $0.x == 0 && $0.z == -480 }.map(\.y) }
        #expect(!levels(mesh).isEmpty && levels(mesh) == levels(next))
        #expect(ValleyMist.mesh(around: .zero) { _, _ in nil }.isEmpty)
        for input in MistGraph.Input.allCases { #expect(MistGraph.usda().contains("= <\(MistGraph.materialPath).inputs:\(input.rawValue)>")) }
    }
}
