// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Testing
import simd
@testable import ErgoLabKit

/// Night-shining clouds, the shadow of the earth, lens clouds, satellites, sheet lightning.
@Suite struct SkyGroupTests {
    static func environment(_ season: LiveSeasonSetting, _ hour: Double, _ weather: WeatherChoice = .clear, latitude: Double = 47) -> LiveEnvironment {
        LiveEnvironment(setting: season, time: .custom, customHour: hour, latitude: latitude, weather: weather)
    }
    /// The hour of the evening at which the sun has a height.
    static func evening(_ season: LiveSeasonSetting, sun: Double, _ weather: WeatherChoice = .clear) -> LiveEnvironment {
        let day = season.dayOfYear(date: Date(), latitude: 47), hour = SolarPosition.hour(atElevation: sun, afternoon: true, dayOfYear: day, latitude: 47)!
        return environment(season, hour, weather)
    }
    static func cover(_ pixels: [UInt8], _ width: Int, _ column: Int, _ row: Int) -> Int { Int(pixels[(row * width + column) * 4 + 3]) }
    /// Nothing of a picture reaches its edge, and nothing jumps beside it.
    static func hasSoftEdges(_ pixels: [UInt8], _ width: Int, _ height: Int) -> Bool {
        (0..<width).allSatisfy { cover(pixels, width, $0, 0) == 0 && cover(pixels, width, $0, 1) < 8 && cover(pixels, width, $0, height - 2) < 8 } && (0..<height).allSatisfy { cover(pixels, width, 0, $0) == 0 && cover(pixels, width, 1, $0) < 8 && cover(pixels, width, width - 2, $0) < 8 }
    }

    @Test func aPatchLiesWhereItsPictureSays() {
        let patch = SkyPatch(azimuth: 90, halfWidth: 30, low: 0, high: 20), mesh = patch.mesh(columns: 4, rows: 2)
        #expect(simd_distance(mesh.positions[7], SkyPatch.direction(azimuth: 90, elevation: 10) * SkyPatch.radius) < 50 && mesh.uvs[7] == SIMD2(0.5, 0.5))
        // Left on the picture is left for the eye: more to the north when one looks east.
        #expect(mesh.positions[0].z < -10_000 && mesh.uvs[0] == SIMD2(0, 0) && mesh.indices.count == 48)
        #expect(SkyPatch.turn(from: 350, to: 10) == 20 && SkyPatch.turn(from: 10, to: 350) == -20)
        let pixels = patch.pixels(width: 8, height: 8) { aside, e in (SIMD3(Float(e / 20), 0, 0), aside > 0 ? 1 : 0) }
        #expect(pixels[(8 + 6) * 4] > pixels[(6 * 8 + 6) * 4] && Self.cover(pixels, 8, 6, 3) == 255 && Self.cover(pixels, 8, 1, 3) == 0)
    }

    @Test func nightShiningCloudsBelongToClearSummerNights() throws {
        typealias N = NightShiningClouds
        let night = Self.evening(.summer, sun: -10)
        #expect(N.strength(environment: night, precipitation: .none) > 0.95)
        for sun in [-4.0, -17] { #expect(N.strength(environment: Self.evening(.summer, sun: sun), precipitation: .none) == 0) }
        #expect(N.strength(environment: Self.evening(.winter, sun: -10), precipitation: .none) == 0 && N.strength(environment: Self.evening(.summer, sun: -10, .partlyCloudy), precipitation: .none) == 0)
        #expect(N.strength(environment: night, precipitation: .rain) == 0 && N.strength(environment: Self.environment(.summer, 19.2, latitude: 28), precipitation: .none) == 0)
        // Low in the north, towards the hidden sun (in the evening north-west).
        let patch = N.patch(environment: night)
        #expect(patch.azimuth < -10 && patch.azimuth > -41)
        for time in stride(from: 0.0, to: 9000, by: 100) { for layer in N.Layer.allCases { #expect(abs(N.drift(layer, time: time)) < 0.12 && abs(N.drift(layer, time: time + 1) - N.drift(layer, time: time)) < 0.0003) } }
        #expect(N.top(sunElevation: -7) > N.top(sunElevation: -14))
        for layer in N.Layer.allCases {
            let pixels = N.pixels(layer, environment: night, strength: 1)
            #expect(pixels.count == N.width * N.height * 4 && Self.hasSoftEdges(pixels, N.width, N.height))
            let strongest = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }.max()!
            #expect(strongest > 90 && strongest < 230)
        }
    }

    @Test func theShadowOfTheEarthRisesOppositeTheSun() throws {
        let dusk = Self.evening(.autumn, sun: -2.5), late = Self.evening(.autumn, sun: -4.5)
        #expect(EarthShadow.strength(environment: dusk, precipitation: .none) > 0.95)
        for sun in [4.0, -8] { #expect(EarthShadow.strength(environment: Self.evening(.autumn, sun: sun), precipitation: .none) == 0) }
        #expect(EarthShadow.strength(environment: Self.evening(.autumn, sun: -2.5, .partlyCloudy), precipitation: .none) == 0 && EarthShadow.edge(sunElevation: -4) > EarthShadow.edge(sunElevation: -2) + 2)
        #expect(simd_dot(EarthShadow.patch(environment: dusk).middle(elevation: 0), simd_normalize(dusk.sunDirection * SIMD3(1, 0, 1))) < -0.99)
        for one in [dusk, late] {
            let pixels = EarthShadow.pixels(environment: one, strength: 1), w = EarthShadow.width, h = EarthShadow.height
            #expect(Self.hasSoftEdges(pixels, w, h))
            func at(_ elevation: Double) -> [Int] { let row = Int((36 - elevation) / 43 * Double(h)); return (0..<4).map { Int(pixels[(row * w + w / 2) * 4 + $0]) } }
            // Blue below, pink above, nothing high up.
            let low = at(1), pink = at(EarthShadow.edge(sunElevation: one.sunElevation) + 5)
            #expect(low[2] > low[0] + 10 && pink[0] > pink[2] + 10 && low[3] > 150 && pink[3] > 100 && at(32)[3] < 5)
        }
    }

    static func route(_ length: Double = 30_000) -> LocalRoute {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13))
        return LocalRoute(points: stride(from: 0.0, through: length, by: 500).map { frame.geo(east: $0, north: 0) }.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }, frame: frame)
    }

    @Test func lensCloudsStandOverHighMountainsOnSomeDays() throws {
        typealias L = LensClouds
        let days = (0..<200).map { L.stand(environment: Self.environment(.summer, 12, .partlyCloudy), precipitation: .none, course: SIMD2(46 + Double($0) * 0.02, 13)) }.count { $0 }
        #expect(days > 90 && days < 150)
        for (hour, weather) in [(12.0, WeatherChoice.clear), (12, .overcast), (12, .foggy), (23, .partlyCloudy)] { #expect(!(0..<40).contains { L.stand(environment: Self.environment(.summer, hour, weather), precipitation: .none, course: SIMD2(46 + Double($0) * 0.02, 13)) }) }
        let route = Self.route()
        // A ridge in the north, the ride goes east.
        func ridge(_ e: Double, _ n: Double) -> Double? { 700 + 2300 * exp(-pow((n - 12_000) / 4000, 2)) * (0.8 + 0.2 * sin(e / 5000)) }
        let clouds = try #require(L.clouds(piece: 0, route: route, heightAt: ridge))
        #expect((1...L.most).contains(clouds.count) && clouds == L.clouds(piece: 0, route: route, heightAt: ridge))
        for cloud in clouds {
            #expect(-cloud.place.z > 6000 && Double(cloud.place.y) > ridge(Double(cloud.place.x), -Double(cloud.place.z))! + 1500 && (1...3).contains(cloud.plates))
            for other in clouds where other.id != cloud.id { #expect(simd_distance(cloud.place * SIMD3(1, 0, 1), other.place * SIMD3(1, 0, 1)) >= 6000) }
        }
        // Hills have none; and while heights are missing nothing is decided.
        #expect(L.clouds(piece: 0, route: route) { e, n in 400 + n / 100 } == [])
        #expect(L.clouds(piece: 0, route: route) { e, n in n > 15_000 ? nil : 3000 } == nil)
    }

    @Test func aLensCloudIsLitFromTheSideOfTheSun() throws {
        typealias L = LensClouds
        let cloud = L.Cloud(id: .init(x: 1, y: 2), place: SIMD3(0, 4500, -14_000), width: 6000, plates: 3, seed: 7), turn = L.facing(from: cloud.place, eye: SIMD3(0, 700, 0))
        #expect(turn.act(SIMD3(0, 0, 1)).z > 0.9 && turn.act(SIMD3(1, 0, 0)).x > 0.99 && turn.act(SIMD3(0, 1, 0)).y > 0.9)
        func sides(_ hour: Double) -> (left: Double, right: Double) {
            let pixels = L.pixels(cloud, environment: Self.environment(.summer, hour, .fewClouds), turn: turn)
            #expect(pixels.count == L.width * L.height * 4 && Self.hasSoftEdges(pixels, L.width, L.height))
            var sum = [0.0, 0.0], count = [1.0, 1.0]
            for row in 0..<L.height { for column in 0..<L.width where Self.cover(pixels, L.width, column, row) > 150 { let k = column < L.width / 2 ? 0 : 1; sum[k] += Double(pixels[(row * L.width + column) * 4]); count[k] += 1 } }
            #expect(count[0] + count[1] > 5000)
            return (sum[0] / count[0], sum[1] / count[1])
        }
        // One looks north: the morning sun is on the right.
        let morning = sides(7), evening = sides(17)
        #expect(morning.right > morning.left + 3 && evening.left > evening.right + 3)
    }

    @Test func aSatelliteCrossesTheSkyAndGoesOutInTheShadow() throws {
        typealias S = Satellites
        let clear = SkyConditions(cloudCover: 0, fog: 0)
        #expect(S.fly(sunElevation: -12, sky: clear, precipitation: .none) && !S.fly(sunElevation: -3, sky: clear, precipitation: .none) && !S.fly(sunElevation: -40, sky: clear, precipitation: .none))
        #expect(!S.fly(sunElevation: -12, sky: SkyConditions(cloudCover: 1, fog: 0), precipitation: .none))
        // Straight above: in the sun soon after dusk, in the shadow with the sun far below.
        func sun(_ e: Double) -> SIMD3<Double> { SIMD3(cos(e * .pi / 180), sin(e * .pi / 180), 0) }
        #expect(S.sunlight(SIMD3(0, S.earth + 600, 0), sun: sun(-10)) == 1 && S.sunlight(SIMD3(0, S.earth + 600, 0), sun: sun(-35)) == 0)
        // It stands highest where the pass says.
        let pass = S.Pass(height: 600, azimuth: 40, highest: 45, isToTheRight: true, middle: 300), top = simd_normalize(S.position(pass, after: 0) - SIMD3(0, S.earth, 0))
        #expect(abs(asin(top.y) * 180 / .pi - 45) < 0.01 && abs(atan2(top.x, -top.z) * 180 / .pi - 40) < 0.01 && abs(simd_length(S.position(pass, after: 90)) - S.earth - 600) < 0.01)
        let suns = [-11.0, -18].map { Self.evening(.summer, sun: $0).sunDirection }
        var seen = 0, fades = 0, last: (direction: SIMD3<Float>, light: Float)?, lastTime = 0.0
        for time in stride(from: 0.0, to: 24_000, by: 1) {
            let now = S.sight(time: time, ahead: 180, sun: suns[time < 12_000 ? 0 : 1])
            if let now {
                seen += 1
                #expect(now.direction.y > 0.13 && now.light <= 1)
                if let last, lastTime == time - 1 { #expect(acos(min(simd_dot(last.direction, now.direction), 1)) < 0.02 && abs(last.light - now.light) < 0.3) } else { #expect(now.light < 0.3) }
            } else if let last, lastTime == time - 1 { #expect(last.light < 0.3); if asin(last.direction.y) * 180 / .pi > 14 { fades += 1 } }
            if let now { last = now; lastTime = time }
        }
        #expect(seen > 2000 && seen < 14_000 && fades > 3, "\(seen) seconds, \(fades) fades")
        // (The clock of the app begins in the middle of the first one.)
        #expect(S.pass(number: 0, ahead: 0) != nil)
        #expect(S.pixels()[3] == 0 && S.pixels()[(16 * 32 + 16) * 4 + 3] == 255)
    }

    @Test func sheetLightningIsGentleAndRare() throws {
        typealias L = SheetLightning
        let night = Self.evening(.summer, sun: -14)
        #expect(L.strength(environment: night, precipitation: .none) == 1 && L.warmth(altitude: 2300) == 0 && L.warmth(altitude: 500.0) == 1 && L.strength(environment: night, precipitation: .rain) == 0)
        #expect(L.strength(environment: Self.evening(.autumn, sun: -14), precipitation: .none) == 0 && L.strength(environment: Self.evening(.summer, sun: 3), precipitation: .none) == 0)
        #expect(L.strength(environment: Self.evening(.summer, sun: -14, .overcast), precipitation: .none) == 0)
        // At most three a minute, more than ten seconds apart, no quicker than a swell.
        var starts: [Double] = [], before: Float = 0, dark = 100.0
        for step in 0..<72_000 {
            let time = Double(step) * 0.05, now = L.glow(time: time).light
            #expect(now >= 0 && now <= 1 && abs(now - before) < 0.4)
            if now > 0, before == 0, dark > 2 { starts.append(time) }
            dark = now > 0 ? 0 : dark + 0.05
            before = now
        }
        #expect(starts.count > 80 && zip(starts, starts.dropFirst()).allSatisfy { $1 - $0 > 10 })
        for start in starts { #expect(starts.count { $0 >= start && $0 < start + 60 } <= 3) }
    }

    @Test func theStormStandsWhereTheHorizonIsLow() throws {
        typealias L = SheetLightning
        // Mountains in the east, a plain in the west.
        func land(_ e: Double, _ n: Double) -> Double? { e > 1000 ? 2500 : 500 }
        func horizon(_ a: Double) -> Double? { L.horizon(azimuth: a, east: 0, north: 0, eye: 502, heightAt: land) }
        #expect(horizon(90)! > 20 && horizon(270)! < 1)
        let there = try #require(L.place(ahead: 180, avoid: nil, horizon: horizon))
        #expect(there.azimuth > 180 && there.azimuth < 260 && there.horizon < 1)
        #expect(L.place(ahead: 0, avoid: nil) { _ in nil } == nil)
        let other = try #require(L.place(ahead: 0, avoid: -20) { _ in 2 })
        #expect(abs(SkyPatch.turn(from: -20, to: other.azimuth)) >= 85)
        let night = Self.evening(.summer, sun: -14), patch = L.patch(azimuth: 200, horizon: 4), bank = L.bankPixels(environment: night, patch: patch, horizon: 4, strength: 1)
        #expect(Self.hasSoftEdges(bank, L.width, L.height))
        for part in 0...1 {
            let glow = L.glowPixels(part: part, patch: patch, horizon: 4, strength: 1)
            #expect(Self.hasSoftEdges(glow, L.width, L.height) && stride(from: 3, to: glow.count, by: 4).contains { glow[$0] > 120 })
        }
    }
}
