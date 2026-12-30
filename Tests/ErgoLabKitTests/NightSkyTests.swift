// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Testing
import simd
@testable import ErgoLabKit

/// What the sky and the houses show after sunset, falling leaves, and thin high clouds.
@Suite struct NightSkyTests {
    private func environment(elevation: Double, cover: Double = 0) -> LiveEnvironment {
        var result = LiveEnvironment(setting: .summer, time: .noon, customHour: 12, latitude: 47)
        result.sunElevation = elevation
        result.sunAzimuth = 330
        result.sky = SkyConditions(cloudCover: cover, fog: 0)
        return result
    }

    @Test func starsMoonAndLampsComeOutOneAfterTheOther() {
        #expect(NightSky.lamps(sunElevation: 10) == 0 && NightSky.stars(sunElevation: 0) == 0 && NightSky.moon(sunElevation: 0) == 0)
        #expect(NightSky.lamps(sunElevation: -5) == 1 && NightSky.stars(sunElevation: -5) == 0)
        #expect(NightSky.stars(sunElevation: -14) == 1 && NightSky.moon(sunElevation: -14) == 1)
    }

    @Test func theStarsLieBetweenTheDomesAndAboveTheHorizon() {
        let mesh = NightSky.starMesh(radius: 1000)
        #expect(mesh.triangleCount == NightSky.count * 6 + MilkyWay.stars * 4 && mesh.uvs.count == mesh.positions.count)
        #expect(mesh.positions.allSatisfy { abs(simd_length($0) - 1000) < 1 && $0.y > 20 })
        #expect(mesh.uvs.allSatisfy { $0.x > 0 && $0.x < 1 && $0.y > 0 && $0.y < 1 })
        let moon = NightSky.moonDirection(sunAzimuth: 330)
        #expect(abs(simd_length(moon) - 1) < 1e-5 && moon.y > 0.3)
    }

    @Test func theyGrowOutOfTheColourOfTheSky() {
        // The faintest star has the colour of the sky, so nothing dark is ever seen; by night the brightest are nearly white.
        let night = NightSky.starPixels(environment: environment(elevation: -20)), dusk = NightSky.starPixels(environment: environment(elevation: -5))
        #expect(night.count == NightSky.brightnesses * NightSky.heights * 4)
        let last = (NightSky.brightnesses - 1) * 4
        #expect(night[0] < 12 && night[last + 1] > 220)
        #expect(dusk[last + 1] == dusk[1])
        #expect(NightSky.moonPixels(environment: environment(elevation: -20)).count == NightSky.moonSize * NightSky.moonSize * 4)
    }

    @Test func cloudsLoseTheirOrangeAfterSunset() {
        let evening = CloudLook(environment: environment(elevation: 1, cover: 0.5)).lit, night = CloudLook(environment: environment(elevation: -15, cover: 0.5)).lit
        #expect(evening.x > evening.z * 1.2)
        #expect(night.x < night.z && night.y < 0.3)
    }

    @Test func theSkyBesideAHighSunStaysBlue() {
        var noon = environment(elevation: 35)
        noon.sunAzimuth = 180
        // 40 degrees beside the sun, at its height.
        let width = 360, height = 100, pixels = SkyBaker.bake(width: width, height: height, environment: noon, layer: .base), i = (55 * width + 220) * 4
        #expect(Int(pixels[i + 2]) > Int(pixels[i]) + 50)
    }

    @Test func highCloudsAreThinAndNeedSomeCloudInTheWeather() {
        #expect(HighClouds.share(WeatherChoice.clear.conditions) == 0 && HighClouds.share(WeatherChoice.overcast.conditions) == 0)
        #expect(HighClouds.share(WeatherChoice.fewClouds.conditions) > 0.9)
        var covered = 0, all = 0
        for a in stride(from: Float(0), to: 6.28, by: 0.05) {
            for y in stride(from: Float(0.1), to: 1, by: 0.1) {
                let flat = (1 - y * y).squareRoot(), alpha = HighClouds.alpha(SIMD3(sin(a) * flat, y, cos(a) * flat))
                #expect(alpha >= 0 && alpha <= 0.56)
                all += 1
                if alpha > 0.08 { covered += 1 }
            }
        }
        #expect(covered > all / 10 && covered < all * 7 / 10)
    }

    @Test func litWindowsLookLikeTheOthersByDayAndGlowByNight() {
        typealias Index = ObjectPalette.Index
        func colour(_ table: [UInt8], _ index: Int) -> [UInt8] { Array(table[index * 4..<index * 4 + 3]) }
        let day = ObjectPalette.shadedRGBA(season: .summer), night = ObjectPalette.shadedRGBA(season: .summer, factor: 0.35, night: 1)
        #expect(colour(day, Index.windowLit) == colour(day, Index.window) && colour(day, Index.lampGlass) == colour(day, Index.postWhite))
        #expect(colour(night, Index.windowLit)[0] == 255 && colour(night, Index.window)[0] < 30)
        let lit = (0..<100).flatMap { house in (0..<10).map { HouseDetail.isLit(house: house, window: $0) } }.filter { $0 }.count
        #expect(lit > 250 && lit < 480)
        #expect((0..<100).contains { house in (0..<40).allSatisfy { !HouseDetail.isLit(house: house, window: $0) } })
    }
}

@Suite struct FallingLeavesTests {
    @Test func theLeavesFillOneTileAndCarryTheirOwnTurn() {
        let mesh = FallingLeaves.mesh(), size = PrecipitationMesh.tileSize
        #expect(mesh.triangleCount == FallingLeaves.count * 2)
        #expect(mesh.positions.allSatisfy { $0.x > -0.1 && $0.x < size + 0.1 && $0.z > -0.1 && $0.z < size + 0.1 })
        #expect(mesh.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-5 })
        let leaves = [ObjectPalette.uv(ObjectPalette.Index.leaf).x, ObjectPalette.uv(ObjectPalette.Index.leafLight).x]
        #expect(mesh.uvs.allSatisfy { leaves.contains($0.x) && $0.y >= 0 && $0.y <= 1 })
    }

    @Test func theyFallOnlyNearBroadleafTrees() {
        let origins = PrecipitationMesh.tileOrigins(camera: SIMD3(8, 502, 8), time: 0, fallSpeed: FallingLeaves.fallSpeed)
        #expect(!FallingLeaves.shown(origins: origins, trees: []).contains { $0 != nil })
        let tree = SIMD3<Float>(20, 500, 8), shown = FallingLeaves.shown(origins: origins, trees: [.init(foot: tree, kind: .leaves)])
        #expect(shown.contains(.leaves) && shown.contains(nil))
        for (origin, shows) in zip(origins, shown) where shows != nil {
            #expect(tree.x > origin.x - 6 && tree.x < origin.x + 22)
        }
    }

    @Test func theGraphIsWhole() {
        let text = GraphText(LeafGraph.usda(), material: LeafGraph.materialPath)
        #expect(!text.targets.isEmpty && text.targets.allSatisfy(text.defined.contains))
    }
}

@Suite struct LampLightTests {
    private let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13))

    @Test func aLampLightsTheRoadUnderIt() throws {
        let route = LocalRoute(points: stride(from: 0.0, through: 300, by: 10).map { frame.geo(east: $0, north: 0) }.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }, frame: frame)
        let surfaces = RouteSurfaces(fallback: .asphalt)
        let furniture = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 5), kind: .lamp)], route: route) { _, _ in 600 }
        let lamp = try #require(furniture.lamps.first)
        // Its head hangs over towards the road.
        #expect(furniture.lamps.count == 1 && abs(lamp.along - 100) < 0.5 && lamp.head.y > 605.5 && -lamp.head.z < 5 && -lamp.head.z > 3)
        #expect(furniture.mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.lampGlass)))
        let mesh = LampLight.mesh(lamps: furniture.lamps, route: route, surfaces: surfaces) { _, _ in 600 }
        let road = Float(600 + surfaces.lift(at: 100) + LampLight.roadLift), half = Float(surfaces.width(at: 100) / 2)
        #expect(mesh.positions.contains { abs($0.z.magnitude - half) < 0.01 && abs($0.y - road) < 0.001 })
        // On the road it lies on the ribbon, beside it on the lowered ground.
        for p in mesh.positions where p.y < 602 {
            if abs(p.z) <= half + 0.01 { #expect(abs(p.y - road) < 0.001) } else { #expect(p.y < 600) }
        }
        #expect(mesh.uvs.allSatisfy { $0.x >= 0 && $0.x <= 1 && $0.y >= 0 && $0.y <= 1 })
        #expect(mesh.triangleCount < 200)
        // Nothing at the rim of the light.
        let pixels = LampLight.pixels(strength: 1), size = LampLight.size
        let row = size / 2 * size * 2
        for column in [0, size - 1, size, size * 2 - 1] { #expect(pixels[(row + column) * 4 + 3] < 8) }
        #expect(pixels[(row + size / 2) * 4 + 3] > 28 && pixels[(row + size * 3 / 2) * 4 + 3] > 180)
    }
}
