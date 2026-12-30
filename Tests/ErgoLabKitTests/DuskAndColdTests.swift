// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// The glow of the mountains, shooting stars, petals, breath in the cold and the wake of boats.
@Suite struct DuskAndColdTests {
    @Test func onlyHighGroundGlowsAndOnlyWithTheSunOnTheHorizon() {
        let clear = WeatherChoice.clear.conditions
        func glow(_ altitude: Float, _ sun: Double, _ sky: SkyConditions? = nil) -> Float { AlpineGlow.amount(altitude: altitude, sunElevation: sun, sky: sky ?? clear) }
        #expect(glow(2800, 1) > 0.9 && glow(800, 1) == 0 && glow(2800, 20) == 0 && glow(2800, -6) == 0)
        #expect(glow(2800, 1, WeatherChoice.overcast.conditions) == 0 && glow(2800, 1, WeatherChoice.foggy.conditions) == 0)
        // After sunset the shadow of the earth climbs: the lower mountains go out first.
        #expect(AlpineGlow.shadowHeight(sunElevation: 0) == 0 && abs(AlpineGlow.shadowHeight(sunElevation: -2.55) - 3883) < 30)
        #expect(glow(3700, -2.2) > glow(2700, -2.2) && glow(2100, -2.2) == 0)
        for sun in stride(from: -4.0, through: 8, by: 0.05) { #expect(abs(glow(3000, sun) - glow(3000, sun + 0.05)) < 0.3) }
    }

    @Test func theFaceTowardsTheSunTurnsPink() {
        // A ridge from north to south: one side looks west, to the evening sun.
        let size = 32, heights = (0..<size * size).map { Float(2900 - abs($0 % size - 16) * 18) }
        func pixels(_ on: Bool) -> [UInt8] {
            let environment = LiveEnvironment(setting: .summer, time: .custom, customHour: 19.4, latitude: 47)
            var settings = GroundBakeSettings(environment: environment, metersPerPixel: 26, noiseOriginX: 0, noiseOriginY: 0, noiseStep: 38, haze: 0)
            settings.alpineGlow = on
            #expect(environment.sunElevation > 0 && environment.sunElevation < 5, "\(environment.sunElevation)")
            return GroundBaker.bake(heights: heights, size: size, settings: settings)
        }
        func redness(_ p: [UInt8], _ x: Int) -> Int { let i = (16 * size + x) * 4; return Int(p[i]) - Int(p[i + 2]) }
        let off = pixels(false), on = pixels(true)
        #expect(redness(on, 8) > redness(off, 8) + 15 && abs(redness(on, 24) - redness(off, 24)) < 4)
    }

    @Test func shootingStarsComeNowAndThenAndFall() {
        #expect(ShootingStars.fall(sunElevation: -20, sky: WeatherChoice.clear.conditions) && !ShootingStars.fall(sunElevation: 5, sky: WeatherChoice.clear.conditions))
        #expect(!ShootingStars.fall(sunElevation: -20, sky: WeatherChoice.overcast.conditions))
        var seen = Set<Int>(), last: ShootingStars.Streak?, frames = 0
        for k in 0..<60 * 60 * 20 {
            let time = Double(k) / 60, streak = ShootingStars.streak(time: time, ahead: 1)
            if let streak {
                frames += 1
                seen.insert(ShootingStars.number(time: time))
                #expect(abs(simd_length(streak.head) - 1) < 1e-3 && streak.head.y > 0.05 && streak.light >= 0 && streak.light <= 1)
                // It comes and goes softly and moves on without a jump, downwards.
                if let last { #expect(simd_distance(last.head, streak.head) < 0.02 && abs(last.light - streak.light) < 0.35 && streak.head.y < last.head.y) } else { #expect(streak.light < 0.3) }
                let place = ShootingStars.place(streak), head = place.position + place.orientation.act(SIMD3(place.scale.x / 2, 0, 0))
                #expect(simd_distance(head, streak.head * ShootingStars.radius) < 1500)
            } else if let last { #expect(last.light < 0.3) }
            last = streak
        }
        #expect(seen.count > 14 && seen.count < 32 && frames < 60 * 32)
        #expect(ShootingStars.pixels().count == ShootingStars.columns * ShootingStars.rows * 4)
    }

    @Test func petalsHaveTheColourOfTheirTree() {
        let origins = PrecipitationMesh.tileOrigins(camera: SIMD3(8, 502, 8), time: 0, fallSpeed: FallingLeaves.fallSpeed)
        let shown = FallingLeaves.shown(origins: origins, trees: [.init(foot: SIMD3(-2, 500, 8), kind: .white), .init(foot: SIMD3(22, 500, 8), kind: .pink)])
        #expect(shown.contains(.white) && shown.contains(.pink) && !shown.contains(.leaves))
        for kind in FallingLeaves.Kind.allCases {
            let mesh = FallingLeaves.mesh(kind), colours = [ObjectPalette.uv(kind.colours.0).x, ObjectPalette.uv(kind.colours.1).x]
            #expect(mesh.triangleCount == kind.count * 2 && mesh.uvs.allSatisfy { colours.contains($0.x) })
        }
        let text = GraphText(LeafGraph.usda(petals: true), material: LeafGraph.materialPath)
        #expect(text.isWhole)
    }

    @Test func theBreathFollowsTheBreathing() {
        func cold(_ season: LiveSeason, _ altitude: Double, _ rain: PrecipitationKind = .none) -> Bool { ColdBreath.isCold(season: season, altitude: altitude, snowLine: 2800, precipitation: rain) }
        #expect(cold(.winter, 500) && cold(.summer, 2900) && cold(.autumn, 900, .snow) && !cold(.summer, 900) && !cold(.winter, 500, .rain))
        #expect(ColdBreath.strength(phase: 3) == 0 && ColdBreath.strength(phase: 3.12) > 0.5 && ColdBreath.strength(phase: 3.6) == 0)
        #expect(ColdBreath.rate(moving: true) > ColdBreath.rate(moving: false))
        var puffs = GroundPuffs()
        puffs.breathe(at: SIMD3(0, 1.5, 0), forward: SIMD3(0, 0, -1), speed: 8, strength: 1)
        #expect(puffs.puffs.count == 1 && puffs.puffs[0].opacity == 0)
        for _ in 0..<12 { puffs.advance(0.05) }
        // It goes along with the rider for a while and hardly rises.
        #expect(puffs.puffs[0].position.z < -2 && puffs.puffs[0].position.z > -4.8 && abs(puffs.puffs[0].position.y - 1.6) < 0.2 && puffs.puffs[0].opacity > 0.02)
        for _ in 0..<12 { puffs.advance(0.05) }
        #expect(!puffs.puffs[0].isAlive)
        // The ground never throws it up.
        for surface in RoadSurface.allCases { #expect(GroundPuffKind.on(surface, snowy: false, precipitation: .none, season: .summer, inTunnel: false) != .breath) }
    }

    @Test func theWakeFollowsItsBoat() {
        for kind in [LakeBoats.Kind.sailing, .rowing] {
            for turn in [Float(0.05), -0.05] {
                let boat = LakeBoats.Boat(cell: .zero, kind: kind, centre: SIMD3(100, 440, -50), radius: 40, start: 1.3, turn: turn), mesh = BoatWake.mesh(boat)
                for time in [0.0, 17, 400] {
                    let pose = LakeBoats.pose(boat, time: time), wake = BoatWake.turn(boat, time: time)
                    let places = mesh.positions.map { boat.centre + wake.act($0) }
                    let bow = (places[0] + places[1]) / 2, end = (places[places.count - 2] + places[places.count - 1]) / 2, ahead = pose.orientation.act(SIMD3(0, 0, -1))
                    #expect(simd_distance(bow, pose.position) < 3 && abs(simd_distance(end, pose.position) - BoatWake.length(kind)) < 4)
                    #expect(simd_dot(simd_normalize(SIMD3(ahead.x, 0, ahead.z)), simd_normalize(end - pose.position)) < -0.7)
                    #expect(places.allSatisfy { abs($0.y - boat.centre.y) < 1e-3 })
                }
            }
        }
        #expect(BoatWake.pixels(light: 1).count == BoatWake.columns * BoatWake.rows * 4)
    }
}
