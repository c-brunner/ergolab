// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// The Milky Way, the glare of the sun, paragliders, reeds in the wind.
@Suite struct SkyAndShoreTests {
    static let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13))
    static let long = LocalRoute(points: (0...400).map { k in let p = frame.geo(east: Double(k) * 50, north: 0); return GeoPoint(latitude: p.latitude, longitude: p.longitude) }, frame: frame)

    @Test func theMilkyWayIsABandAboveTheHorizon() {
        let stars = MilkyWay.places()
        #expect(stars.count == MilkyWay.stars && stars == MilkyWay.places() && stars.allSatisfy { $0.y > 0.03 && abs(simd_length($0) - 1) < 1e-3 && abs(asin(simd_dot($0, MilkyWay.axis))) < 0.4 })
        #expect(MilkyWay.light(MilkyWay.axis) == 0)
        let brightest = stars.map { MilkyWay.light($0) }.max()!
        #expect(brightest > 0.4 && brightest < 1.3)
        // No light without stars, and no seam where the band closes.
        #expect(MilkyWay.glow(stars[0], share: 0) == .zero)
        for star in stars.prefix(400) { #expect(abs(MilkyWay.light(star) - MilkyWay.light(simd_normalize(star + SIMD3(0.0008, 0, 0.0008)))) < 0.08) }
    }

    @Test func theSunBlindsOnlyWhereItIsSeen() {
        let clear = SkyConditions(cloudCover: 0.1, fog: 0), up = simd_normalize(SIMD3<Double>(1, 0.2, 0))
        #expect(SunGlare.share(sunElevation: 20, sky: clear) > 0.8 && SunGlare.share(sunElevation: -2, sky: clear) == 0 && SunGlare.share(sunElevation: 20, sky: SkyConditions(cloudCover: 1, fog: 0.8)) == 0)
        #expect(SunGlare.facing(angle: 0.1) == 1 && SunGlare.facing(angle: 1.2) == 0)
        func open(_ mountain: Double, wood: Bool = false) -> Float {
            SunGlare.open(eye: SIMD3(0, 502, 0), direction: up, heightAt: { e, _ in e > 3000 && e < 6000 ? 500 + mountain : 500 }, isWood: { _, _ in wood })
        }
        #expect(open(0) == 1 && open(2000) == 0 && open(0, wood: true) == 0)
        let pixels = SunGlare.pixels(colour: SIMD3(1, 0.9, 0.7)), n = SunGlare.size
        #expect(pixels.count == n * n * 4 && pixels[(n / 2 * n + n / 2) * 4] > 180)
        // (Black at the edge: nothing is added there, no square is seen.)
        for k in 0..<n { for at in [k, (n - 1) * n + k, k * n, k * n + n - 1] { #expect(pixels[at * 4] <= 1) } }
    }

    @Test func paraglidersCircleFreelyOverSlopes() {
        func height(_ e: Double, _ n: Double) -> Double? { 800 + max(n, 0) * 0.45 }
        let all = (0..<7).flatMap { Paragliders.gliders(piece: $0, route: Self.long, heightAt: height) ?? [] }
        #expect(all.count > 2 && (0..<7).allSatisfy { Paragliders.gliders(piece: $0, route: Self.long) { _, _ in 800 }!.isEmpty })
        for glider in all {
            for k in 0..<400 {
                let t = Double(k) * 0.5, a = Paragliders.pose(glider, time: t), b = Paragliders.pose(glider, time: t + 1.0 / 30)
                #expect(simd_distance(a.position, b.position) < 0.5 && Double(a.position.y) > height(Double(a.position.x), Double(-a.position.z))! + 15 && abs(a.position.z) > 100)
                // It looks where it flies, and the wing leans into the circle.
                #expect(simd_dot(a.orientation.act(SIMD3(0, 0, -1)), simd_normalize(b.position - a.position)) > 0.97)
                #expect(simd_dot(a.orientation.act(SIMD3(0, 1, 0)), (glider.centre - a.position) * SIMD3(1, 0, 1)) > 0)
            }
        }
        #expect(Paragliders.clear(away: 2050) == 0 && Paragliders.clear(away: 900) == 1)
        #expect(!Paragliders.fly(sunElevation: 40, sky: SkyConditions(cloudCover: 0.2, fog: 0), precipitation: .rain, season: .summer) && Paragliders.fly(sunElevation: 40, sky: SkyConditions(cloudCover: 0.2, fog: 0), precipitation: .none, season: .summer))
        for look in 0..<Paragliders.looks { let mesh = Paragliders.mesh(look: look); #expect(mesh.triangleCount < 700 && mesh.positions.map(\.y).max()! > 6 && mesh.positions.map(\.x).max()! > 4) }
    }

    @Test func reedsStandFirmAtTheFoot() {
        let bank = (0..<200).map { ReedBelt.Bank(place: SIMD2(Double($0) * 4, 0), inward: SIMD2(0, 1), level: 440) }
        let belt = ReedBelt.belt(ReedBelt.useful(bank), around: SIMD2(300, -20), season: .summer, heightAt: { _, _ in 440 }, wayDistance: { _, _ in 50 }), uvs = ReedBelt.swaying(belt.mesh, blades: belt.blades)
        #expect(!belt.mesh.isEmpty && uvs.count == belt.mesh.positions.count && belt.blades.map(\.vertices.count).reduce(0, +) == uvs.count)
        for blade in belt.blades.prefix(300) {
            for index in blade.vertices {
                let up = belt.mesh.positions[index].y - blade.foot, part = uvs[index].y - uvs[index].y.rounded(.down)
                #expect(up < 0.01 ? part < 0.001 : part > 0 && part < 0.9)
            }
        }
    }
}
