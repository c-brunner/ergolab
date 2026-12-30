// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Lights of aircraft, the burner of balloons, the light of cars on the road.
@Suite struct NightLifeTests {
    @Test func aircraftCarryTheirLights() {
        let fair = SkyConditions(cloudCover: 0.2, fog: 0)
        #expect(AircraftLights.show(sunElevation: -12, sky: fair) && !AircraftLights.show(sunElevation: 10, sky: fair) && !AircraftLights.show(sunElevation: -12, sky: SkyConditions(cloudCover: 1, fog: 0)))
        // Red on the left, green on the right; all of them face the eye, near and far.
        for flight in HighFlight.flights(time: 5000) {
            let turn = simd_quatf(angle: flight.turn, axis: [0, 1, 0]), left = AircraftLights.place(.left, flight: flight), right = AircraftLights.place(.right, flight: flight)
            #expect(simd_dot(right.position - left.position, turn.act(SIMD3(1, 0, 0))) > 200)
            for lamp in AircraftLights.Lamp.allCases {
                let place = AircraftLights.place(lamp, flight: flight)
                #expect(simd_dot(place.orientation.act(SIMD3(0, 0, 1)), simd_normalize(-place.position)) > 0.9999 && abs(place.scale - simd_length(place.position)) < 1)
            }
        }
        #expect(AircraftLights.colour(.left).x > AircraftLights.colour(.left).y && AircraftLights.colour(.right).y > AircraftLights.colour(.right).x)
        let lit = (0..<1300).count(where: { AircraftLights.flashes(number: 3, time: 500 + Double($0) / 1000) })
        #expect(lit > 150 && lit < 210)
    }

    @Test func theBurnerFiresMoreWhenTheBalloonRises() {
        let balloon = HotAirBalloons.Balloon(start: .zero, way: SIMD3(1, 0, 0), look: 0, own: 0.3)
        var up: Float = 0, down: Float = 0, before = BurnerFlame.burns(balloon, time: 0), widest: Float = 0
        for k in 1..<18_000 {
            let t = Double(k) / 20, now = BurnerFlame.burns(balloon, time: t)
            if HotAirBalloons.position(balloon, time: t + 0.05).y > HotAirBalloons.position(balloon, time: t).y { up += now } else { down += now }
            #expect(now >= 0 && now <= 1)
            widest = max(widest, abs(now - before)); before = now
        }
        #expect(up > 3 * down && down > 0)
        let pixels = BurnerFlame.pixels(glow: 1), w = BurnerFlame.width
        #expect(pixels.count == w * BurnerFlame.rows * 4 && pixels[(32 * w + 16) * 4 + 3] > 200 && pixels[(32 * w) * 4 + 3] < 10)
        // Strong below, nothing at the top.
        #expect(pixels[(60 * w + 48) * 4 + 3] > 90 && pixels[(1 * w + 48) * 4 + 3] < 5)
        #expect(BurnerFlame.mesh().positions.allSatisfy { $0.y > 2 && $0.y < 25 } && BurnerFlame.mesh().triangleCount < 600)
        #expect(BurnerFlame.glow(sunElevation: 2) > BurnerFlame.glow(sunElevation: 20) && HotAirBalloons.clear(away: 3400) == 0 && HotAirBalloons.clear(away: 1000) == 1)
    }

    @Test func byDayACarLightsTheRoadOnlyInATunnel() {
        let tunnel = 100.0...160, shares = stride(from: 60.0, through: 200, by: 1).map { CarLight.inTunnel(along: $0, isTunnel: tunnel.contains) }
        #expect(shares.first == 0 && shares.last == 0 && shares[70] == 1 && zip(shares, shares.dropFirst()).allSatisfy { abs($0 - $1) < 0.13 })
    }

    @Test func theLightOfACarLiesInItsLaneTowardsTheRider() {
        let route = SkyAndShoreTests.long, surfaces = RouteSurfaces(fallback: .asphalt)
        let mesh = CarLight.mesh(from: 500, route: route, surfaces: surfaces, levels: RoadLevels()) { _, _ in 100 }
        #expect(!mesh.isEmpty && mesh.normals.allSatisfy { $0.y > 0.9 })
        for (p, uv) in zip(mesh.positions, mesh.uvs) {
            guard let near = route.nearest(east: Double(p.x), north: Double(-p.z), limit: 30) else { continue }
            #expect(abs(Double(uv.y) * CarLight.reach - (500 - near.along)) < 3.5 && near.along < 503 && near.along > 500 - CarLight.reach - CarLight.spare - 4)
        }
        // The middle of the beam is in the other lane: left of the rider.
        let p = route.point(at: 480), t = route.tangent(at: 480), lane = p - SIMD2(t.y, -t.x) * surfaces.width(at: 480) / 4
        let near = zip(mesh.positions, mesh.uvs).filter { simd_distance(SIMD2(Double($0.0.x), Double(-$0.0.z)), lane) < 6 }
        #expect(!near.isEmpty && near.contains { $0.1.x < 0.5 } && near.contains { $0.1.x > 0.5 })
        #expect(CarLight.clear(ahead: 300) == 0 && CarLight.clear(ahead: 50) == 1 && CarLight.clear(ahead: -40) == 1 && CarLight.pixels().count == BikeLight.columns * BikeLight.rows * 4)
    }
}
