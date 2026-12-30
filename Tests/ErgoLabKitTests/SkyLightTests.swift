// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// The ring around the sun and the moon, warning lights, lamps in fog.
@Suite struct SkyLightTests {
    static let some = SkyConditions(cloudCover: 0.3, fog: 0)

    @Test func theRingStandsAroundTheSunOrTheMoon() throws {
        let day = try #require(SkyHalo.light(sunElevation: 30, sky: Self.some, precipitation: .none)), night = try #require(SkyHalo.light(sunElevation: -15, sky: Self.some, precipitation: .none))
        #expect(day.light == .sun && night.light == .moon && day.strength > night.strength)
        for sky in [SkyConditions(cloudCover: 0, fog: 0), SkyConditions(cloudCover: 1, fog: 0), SkyConditions(cloudCover: 0.3, fog: 0.5)] { #expect(SkyHalo.light(sunElevation: 30, sky: sky, precipitation: .none) == nil) }
        #expect(SkyHalo.light(sunElevation: 30, sky: Self.some, precipitation: .rain) == nil && SkyHalo.light(sunElevation: 1, sky: Self.some, precipitation: .none) == nil)
        let sun = simd_normalize(SIMD3<Float>(0.6, 0.7, -0.4)), mesh = SkyHalo.mesh(around: sun)
        for p in mesh.positions { let a = acos(simd_dot(simd_normalize(p), sun)) * 180 / .pi; #expect(a > 21 && a < 26.2 && abs(simd_length(p) - SkyHalo.distance) < 100) }
        // Parts of it are seen, not all of it is equally strong; it closes; below the horizon there is nothing.
        let shares = mesh.uvs.map(\.y)
        #expect(shares.max()! > shares.min()! + 0.2 && simd_distance(mesh.positions[0], mesh.positions[mesh.positions.count - 2]) < 1)
        for (p, uv) in zip(SkyHalo.mesh(around: SIMD3(1, 0.1, 0)).positions, SkyHalo.mesh(around: SIMD3(1, 0.1, 0)).uvs) where p.y < -6000 { #expect(uv.y < 0.03) }
        let pixels = SkyHalo.pixels(strength: 1), w = SkyHalo.width
        #expect(pixels.count == w * SkyHalo.height * 4 && pixels[3] == 0 && pixels[(w - 1) * 4 + 3] == 0 && pixels[9 * 4 + 3] > 90)
        // Red inside.
        #expect(pixels[4 * 4] > pixels[4 * 4 + 2] + 40)
    }

    @Test func highThingsCarryAWarningLight() {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13)), route = LocalRoute(points: [0.0, 300].map { frame.geo(east: $0, north: 0) }.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }, frame: frame)
        let things = [OSMLandmark(position: SIMD2(100, 200), kind: .windTurbine, height: 90), OSMLandmark(position: SIMD2(150, 200), kind: .tower, height: 60), OSMLandmark(position: SIMD2(200, 200), kind: .tower, height: 12),
                      OSMLandmark(position: SIMD2(250, 200), kind: .waterTower, height: 50), OSMLandmark(position: SIMD2(280, 200), kind: .tower)]
        let result = LandmarkMesh.build(landmarks: things, route: route, spinning: true) { _, _ in 500 }
        #expect(result.beacons.count == 3 && result.count == 5)
        #expect(result.beacons.map { ($0.y - 500).rounded() } == [92, 61, 36] && result.beacons.map(\.x) == [100, 150, 280])
        let on = (0..<300).map { WarningLights.glow(time: Double($0) / 100) }
        #expect(on.max() == 1 && on.min() == 0 && on.count(where: { $0 > 0.5 }) > 130 && on.count(where: { $0 > 0.5 }) < 170)
        #expect(WarningLights.show(sunElevation: -10) && !WarningLights.show(sunElevation: 10) && WarningLights.size(away: 10) == 1.1 && WarningLights.size(away: 2000) == 13)
        for eye in [SIMD3<Float>(3, 4, 5), SIMD3(-20, -80, 3)] { #expect(simd_dot(WarningLights.facing(eye).act(SIMD3(0, 0, 1)), simd_normalize(eye)) > 0.9999) }
    }

    @Test func lampsGlowInFog() {
        let fog = SkyConditions(cloudCover: 0.6, fog: 0.7), route = SkyAndShoreTests.long
        #expect(FogGlow.strength(sunElevation: -10, sky: fog) > 0.9 && FogGlow.strength(sunElevation: 20, sky: fog) == 0 && FogGlow.strength(sunElevation: -10, sky: Self.some) == 0)
        let mesh = FogGlow.mesh(lamps: [.init(head: SIMD3(5, 106, 3), along: 40)], route: route), middle = mesh.positions.reduce(.zero, +) / Float(mesh.positions.count)
        #expect(mesh.triangleCount == 2 && abs(middle.y - 106) < 0.01 && mesh.positions.allSatisfy { $0.y > 101 })
        #expect(FogGlow.usda().contains("<\(FogGlow.materialPath).inputs:\(FogGlow.strengthInput)>"))
    }
}
