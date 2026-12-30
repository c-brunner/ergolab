// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Shadows of clouds, rainbow, aircraft and balloons.
@Suite struct SkyLifeTests {
    static let fair = WeatherChoice.partlyCloudy.conditions, showers = WeatherChoice.showers.conditions

    @Test func cloudsThrowShadowsOnlyWithSunAndGaps() {
        func amount(_ weather: WeatherChoice, _ elevation: Double = 40) -> Float { CloudShade.amount(sunElevation: elevation, sky: weather.conditions, precipitation: weather.precipitation) }
        #expect(amount(.partlyCloudy) == 0.5 && amount(.fewClouds) == 0.5)
        for weather in [WeatherChoice.clear, .overcast, .foggy, .rain, .showers, .snowfall, .thunderstorm] { #expect(amount(weather) == 0) }
        #expect(amount(.partlyCloudy, 1) == 0 && amount(.partlyCloudy, 5) > 0 && amount(.partlyCloudy, 5) < 0.5)
    }

    @Test func moreCloudsMoreShadowAndNoSeam() {
        func shares(_ cover: Double) -> (Double, [UInt8]) {
            let pixels = CloudShade.pattern(cover: cover), reds = stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] }
            return (Double(reds.filter { $0 > 128 }.count) / Double(reds.count), reds)
        }
        let few = shares(0.22), half = shares(0.5), n = CloudShade.size
        #expect(few.0 > 0.08 && few.0 < 0.25 && half.0 > 0.3 && half.0 < 0.5)
        // The step over the edge is no bigger than steps inside.
        func step(_ a: (Int) -> Int, _ b: (Int) -> Int) -> Int { (0..<n).map { abs(Int(half.1[a($0)]) - Int(half.1[b($0)])) }.reduce(0, +) }
        #expect(step({ $0 * n }, { $0 * n + n - 1 }) < 3 * max(step({ $0 * n + 100 }, { $0 * n + 101 }), n) && step({ $0 }, { (n - 1) * n + $0 }) < 3 * max(step({ 100 * n + $0 }, { 101 * n + $0 }), n))
    }

    @Test func allGroundMaterialsKnowTheShadows() {
        for (text, root) in [(GroundGraph.usda(), GroundGraph.materialPath), (GroundGraph.usda(lit: true), GroundGraph.materialPath), (RoadGraph.usda(), RoadGraph.materialPath),
                             (GrassGraph.usda(), GrassGraph.materialPath), (PlantGraph.usda(), PlantGraph.materialPath), (FarGroundGraph.usda(), FarGroundGraph.materialPath)] {
            for input in ["clouds", "shade"] { #expect(text.contains("= <\(root).inputs:\(input)>")) }
        }
        #expect(FarGroundGraph.usda().contains("= <\(FarGroundGraph.materialPath).inputs:base>"))
        #expect(GrassGraph.cloudsInput == FarGroundGraph.Input.clouds.rawValue && GrassGraph.shadeInput == FarGroundGraph.Input.shade.rawValue)
    }

    @Test func rainbowNeedsRainAndALowSun() {
        #expect(WeatherChoice.showers.precipitation == .rain && Self.showers.sunVisibility > 0.5)
        #expect(Rainbow.strength(sunElevation: 20, sky: Self.showers, precipitation: .rain) == 1)
        #expect(Rainbow.strength(sunElevation: 20, sky: Self.fair, precipitation: .none) == 0 && Rainbow.strength(sunElevation: 50, sky: Self.showers, precipitation: .rain) == 0)
        #expect(Rainbow.strength(sunElevation: -2, sky: Self.showers, precipitation: .rain) == 0)
        let rain = WeatherChoice.rain
        #expect(Rainbow.strength(sunElevation: 20, sky: rain.conditions, precipitation: rain.precipitation) == 0)
    }

    @Test func rainbowStandsOppositeTheSunWithRedOutside() {
        let sun = simd_normalize(SIMD3<Float>(0.8, 0.3, 0.2)), mesh = Rainbow.mesh(sun: sun)
        for (p, uv) in zip(mesh.positions, mesh.uvs) {
            let angle = acos(simd_dot(simd_normalize(p), -sun)) * 180 / .pi
            #expect(abs(simd_length(p) - Rainbow.distance) < 1 && angle > 39 && angle < 55)
            // The red edge is the outer one of the first bow and the inner one of the second.
            #expect((uv.x == 1) == (angle > 42 && angle < 52))
            if p.y < -200 { #expect(uv.y < 0.03) }
        }
        let pixels = Rainbow.pixels(strength: 1), row = 0
        let red = (row * Rainbow.width + 54) * 4, violet = (row * Rainbow.width + 10) * 4
        #expect(pixels[red] > pixels[red + 2] && pixels[violet + 2] > pixels[violet] && pixels[red + 3] > 60)
        #expect(pixels[((Rainbow.height - 1) * Rainbow.width + 30) * 4 + 3] == 0)
    }

    @Test func aircraftFlyStraightAndAreNeverMoreThanFour() {
        var most = 0
        for time in stride(from: 0.0, to: 6000, by: 37) {
            let now = HighFlight.flights(time: time), later = HighFlight.flights(time: time + 1)
            most = max(most, now.count)
            for flight in now {
                #expect(flight.position.y > 8000)
                // (Nobody sees one come or go.)
                if simd_length(SIMD3(flight.position.x, 0, flight.position.z)) > 51_500 { #expect(flight.clear < 0.2) }
                #expect(later.contains { $0.number == flight.number } || flight.clear < 0.01)
                guard let next = later.first(where: { $0.number == flight.number }) else { continue }
                let way = next.position - flight.position, nose = simd_quatf(angle: flight.turn, axis: [0, 1, 0]).act(SIMD3<Float>(0, 0, -1))
                #expect(abs(simd_length(way) - Float(HighFlight.speed)) < 1 && simd_dot(simd_normalize(way), nose) > 0.999)
            }
        }
        #expect(most > 1 && most <= 4)
        #expect(HighFlight.trailMesh().positions.allSatisfy { $0.z > 80 } && HighFlight.aircraftMesh().positions.allSatisfy { abs($0.x) < 32 })
        let trail = HighFlight.pixels(colour: SIMD3(1, 1, 1))
        #expect(trail[trail.count - 1 - 4 * HighFlight.width / 2] == 0 && trail[(20 * HighFlight.width + 16) * 4 + 3] > 150)
    }

    @Test func balloonsStayAboveTheLand() throws {
        // A valley along the way with steep sides.
        let route = LaneArrowTests.route, land: (Double, Double) -> Double? = { x, y in 500 + max(hypot(x, y) - 300, 0) * 0.25 }
        var seen = 0
        for piece in 0..<30 {
            let balloons = try #require(HotAirBalloons.balloons(piece: piece, route: route, heightAt: land))
            #expect(balloons == HotAirBalloons.balloons(piece: piece, route: route, heightAt: land) && balloons.count <= 5)
            seen += balloons.count
            for balloon in balloons {
                for time in stride(from: 0.0, through: 2000, by: 50) {
                    let p = HotAirBalloons.position(balloon, time: time)
                    #expect(Double(p.y) > land(Double(p.x), Double(-p.z))! + 30)
                }
            }
        }
        #expect(seen > 20)
        #expect((0..<30).contains { HotAirBalloons.balloons(piece: $0, route: route) { _, _ in nil } == nil })
        #expect(HotAirBalloons.fly(sunElevation: 12, sky: Self.fair, precipitation: .none) && !HotAirBalloons.fly(sunElevation: 50, sky: Self.fair, precipitation: .none))
        #expect(!HotAirBalloons.fly(sunElevation: 12, sky: Self.showers, precipitation: .rain) && !HotAirBalloons.fly(sunElevation: -4, sky: Self.fair, precipitation: .none))
        for look in 0..<HotAirBalloons.looks {
            let mesh = HotAirBalloons.mesh(look: look)
            #expect(mesh.positions.count == mesh.normals.count && mesh.positions.count == mesh.uvs.count && mesh.triangleCount < 600)
            #expect(mesh.positions.allSatisfy { $0.y >= -0.01 && $0.y < 25 && hypot($0.x, $0.z) < 9.4 })
        }
    }
}
