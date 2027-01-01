// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
import simd
@testable import ErgoLabKit

private func faceNormal(_ mesh: MeshData, _ triangle: Int) -> SIMD3<Float> {
    let a = mesh.positions[Int(mesh.indices[triangle * 3])]
    let b = mesh.positions[Int(mesh.indices[triangle * 3 + 1])]
    let c = mesh.positions[Int(mesh.indices[triangle * 3 + 2])]
    return simd_cross(b - a, c - a)
}

private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
    utcCalendar().date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
}

@Suite struct LiveTileTests {
    @Test func pixelAndCoordinateRoundTrip() {
        let p = TileMath.pixel(latitude: 47.1265, longitude: 12.825, zoom: 14)
        let c = TileMath.coordinate(pixelX: p.x, pixelY: p.y, zoom: 14)
        #expect(abs(c.latitude - 47.1265) < 1e-6)
        #expect(abs(c.longitude - 12.825) < 1e-6)
    }

    @Test func tileContainsItsPixel() {
        let id = TileMath.tile(latitude: 47.1265, longitude: 12.825, zoom: 14)
        let p = TileMath.pixel(latitude: 47.1265, longitude: 12.825, zoom: 14)
        #expect(Double(id.x * 256) <= p.x && p.x < Double((id.x + 1) * 256))
        #expect(Double(id.y * 256) <= p.y && p.y < Double((id.y + 1) * 256))
    }

    @Test func groundResolutionMatchesTheKnownValue() {
        #expect(abs(TileMath.metersPerPixel(latitude: 0, zoom: 0) - 156_543.03) < 0.1)
        #expect(abs(TileMath.metersPerPixel(latitude: 60, zoom: 0) - 78_271.5) < 0.2)
    }

    @Test func terrariumDecoding() {
        #expect(TileMath.height(red: 128, green: 0, blue: 0) == 0)
        #expect(TileMath.height(red: 129, green: 0, blue: 0) == 256)
        #expect(abs(TileMath.height(red: 131, green: 232, blue: 128) - 1000.5) < 0.01)
    }

    @Test func tileFromRGBA() {
        var rgba = [UInt8](repeating: 0, count: 256 * 256 * 4)
        for i in 0..<(256 * 256) { rgba[4 * i] = 130; rgba[4 * i + 1] = 0; rgba[4 * i + 2] = 0 }
        let tile = HeightTile(id: TileID(zoom: 14, x: 1, y: 1), rgba: rgba)
        #expect(tile?.heights[1000] == 512)
        #expect(HeightTile(id: TileID(zoom: 14, x: 1, y: 1), rgba: [0, 0, 0, 0]) == nil)
    }

    @Test func localFrameRoundTrip() {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47.2, longitude: 12.8))
        let p = frame.local(latitude: 47.25, longitude: 12.9)
        #expect(p.y > 5000 && p.y < 6000)
        #expect(p.x > 7000 && p.x < 8000)
        let back = frame.geo(east: p.x, north: p.y)
        #expect(abs(back.latitude - 47.25) < 1e-9)
        #expect(abs(back.longitude - 12.9) < 1e-9)
    }

    @Test func samplerInterpolatesTheStepGrid() {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47.1265, longitude: 12.825))
        var sampler = TerrainSampler(frame: frame)
        sampler.steps = [14: 2]
        let id = TileMath.tile(latitude: 47.1265, longitude: 12.825, zoom: 14)
        // Height rises 1 m per pixel to the east.
        var heights = [Float](repeating: 0, count: 256 * 256)
        for y in 0..<256 { for x in 0..<256 { heights[y * 256 + x] = Float(x) } }
        for dx in 0...1 { for dy in 0...1 {
            let neighbour = TileID(zoom: 14, x: id.x + dx, y: id.y + dy)
            sampler.tiles[neighbour] = HeightTile(id: neighbour, heights: heights)
        } }
        let p = TileMath.pixel(latitude: 47.1265, longitude: 12.825, zoom: 14)
        let local = Double(p.x) - Double(id.x * 256)
        let h = sampler.nearHeight(east: 0, north: 0)
        #expect(h != nil)
        #expect(abs((h ?? 0) - local) < 2)
        #expect(sampler.nearHeight(east: 100_000, north: 0) == nil)
    }

    @Test func samplerFollowsTheTrianglesOfTheTerrainMeshNotABilinearBlend() {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47.1265, longitude: 12.825))
        var sampler = TerrainSampler(frame: frame)
        sampler.steps = [14: 2]
        let id = TileMath.tile(latitude: 47.1265, longitude: 12.825, zoom: 14)
        let p = TileMath.pixel(latitude: 47.1265, longitude: 12.825, zoom: 14)
        let cellX = Int((p.x / 2).rounded(.down)) * 2, cellY = Int((p.y / 2).rounded(.down)) * 2
        // Flat ground at 0 m with one 10 m spike on the south-east corner of the cell around the origin.
        for dx in -1...1 { for dy in -1...1 {
            let neighbour = TileID(zoom: 14, x: id.x + dx, y: id.y + dy)
            var heights = [Float](repeating: 0, count: 256 * 256)
            if neighbour == TileID(zoom: 14, x: (cellX + 2) >> 8, y: (cellY + 2) >> 8) {
                heights[((cellY + 2) & 255) * 256 + ((cellX + 2) & 255)] = 10
            }
            sampler.tiles[neighbour] = HeightTile(id: neighbour, heights: heights)
        } }
        // The middle of the cell lies on the diagonal between the two flat corners: the mesh is flat there (a bilinear blend gives 2.5 m).
        let middle = TileMath.coordinate(pixelX: Double(cellX + 1), pixelY: Double(cellY + 1), zoom: 14)
        let local = frame.local(latitude: middle.latitude, longitude: middle.longitude)
        let h = sampler.nearHeight(east: local.x, north: local.y)
        #expect(h != nil)
        #expect(abs(h ?? 99) < 0.2)
        // On the spike corner itself it reaches the full height.
        let corner = TileMath.coordinate(pixelX: Double(cellX + 2), pixelY: Double(cellY + 2), zoom: 14)
        let cornerLocal = frame.local(latitude: corner.latitude, longitude: corner.longitude)
        #expect(abs((sampler.nearHeight(east: cornerLocal.x, north: cornerLocal.y) ?? 0) - 10) < 0.2)
    }
}

@Suite struct LiveEnvironmentTests {
    @Test func sunHeightFollowsTheSeasons() {
        let equinox = SolarPosition.position(dayOfYear: 80, solarHour: 12, latitude: 47)
        let summer = SolarPosition.position(dayOfYear: 172, solarHour: 12, latitude: 47)
        let winter = SolarPosition.position(dayOfYear: 355, solarHour: 12, latitude: 47)
        #expect(abs(equinox.elevation - 43) < 2)
        #expect(abs(summer.elevation - 66.5) < 1.5)
        #expect(abs(winter.elevation - 19.5) < 1.5)
        #expect(abs(summer.azimuth - 180) < 3)
    }

    @Test func sunIsEastInTheMorningAndWestInTheAfternoon() {
        let morning = SolarPosition.position(dayOfYear: 172, solarHour: 8, latitude: 47)
        let afternoon = SolarPosition.position(dayOfYear: 172, solarHour: 16, latitude: 47)
        #expect(morning.azimuth < 120)
        #expect(afternoon.azimuth > 240)
        #expect(morning.elevation > 0 && afternoon.elevation > 0)
    }

    @Test func goldenHourIsInTheEvening() {
        let hour = SolarPosition.hour(atElevation: 7, afternoon: true, dayOfYear: 172, latitude: 47)
        #expect(hour != nil)
        let elevation = SolarPosition.position(dayOfYear: 172, solarHour: hour ?? 12, latitude: 47).elevation
        #expect((hour ?? 0) > 16)
        #expect(abs(elevation - 7) < 0.5)
        // The sun never gets that high in the polar night.
        #expect(SolarPosition.hour(atElevation: 7, afternoon: true, dayOfYear: 355, latitude: 80) == nil)
    }

    @Test func autoSeasonFollowsTheDate() {
        let calendar = utcCalendar()
        #expect(LiveSeasonSetting.auto.resolve(date: date(2026, 12, 17), latitude: 47, calendar: calendar) == .winter)
        #expect(LiveSeasonSetting.auto.resolve(date: date(2026, 4, 10), latitude: 47, calendar: calendar) == .spring)
        #expect(LiveSeasonSetting.auto.resolve(date: date(2026, 7, 10), latitude: 47, calendar: calendar) == .summer)
        #expect(LiveSeasonSetting.auto.resolve(date: date(2026, 10, 10), latitude: 47, calendar: calendar) == .autumn)
        // Southern hemisphere: December is summer.
        #expect(LiveSeasonSetting.auto.resolve(date: date(2026, 12, 17), latitude: -33, calendar: calendar) == .summer)
        // A forced season wins over the date.
        #expect(LiveSeasonSetting.summer.resolve(date: date(2026, 12, 17), latitude: 47, calendar: calendar) == .summer)
    }

    @Test func forcedSeasonUsesTheMiddleOfTheSeasonForTheSun() {
        let calendar = utcCalendar()
        let summerDay = LiveSeasonSetting.summer.dayOfYear(date: date(2026, 12, 17), latitude: 47, calendar: calendar)
        let autoDay = LiveSeasonSetting.auto.dayOfYear(date: date(2026, 12, 17), latitude: 47, calendar: calendar)
        #expect(summerDay == 200)
        #expect(autoDay == 351)
    }

    @Test func snowLineRisesFromWinterToSummer() {
        let lines = [LiveSeason.winter, .spring, .autumn, .summer].map { SeasonRules.snowLine(season: $0, latitude: 47) }
        #expect(lines == lines.sorted())
        #expect(SeasonRules.treeline(latitude: 47) == 1900)
        #expect(SeasonRules.treeline(latitude: 65) < SeasonRules.treeline(latitude: 47))
    }

    @Test func environmentResolvesSunAndSeason() {
        let env = LiveEnvironment(setting: .summer, time: .noon, customHour: 12, latitude: 47)
        #expect(env.season == .summer)
        #expect(env.sunElevation > 60)
        #expect(env.sunDirection.y > 0.85)
        let golden = LiveEnvironment(setting: .summer, time: .goldenHour, customHour: 12, latitude: 47)
        #expect(golden.sunElevation < 10 && golden.sunElevation > 4)
    }
}

@Suite struct LiveGroundTests {
    private func settings(_ env: LiveEnvironment, stride: Int = 1) -> GroundBakeSettings {
        GroundBakeSettings(environment: env, metersPerPixel: 10, noiseOriginX: 0, noiseOriginY: 0, noiseStep: 10, haze: 0, stride: stride)
    }

    @Test func lowGroundIsGreenInSummer() {
        let g = GroundClassifier.sample(altitude: 700, slopeDegrees: 5, noiseLarge: 0.5, noiseMedium: 0.5, noiseFine: 0.5, season: .summer, latitude: 47)
        #expect(g.albedo.y > g.albedo.x && g.albedo.y > g.albedo.z)
        #expect(g.snow < 0.05)
    }

    @Test func highGroundIsSnowyInWinterButNotInSummer() {
        let winter = GroundClassifier.sample(altitude: 2600, slopeDegrees: 10, noiseLarge: 0.5, noiseMedium: 0.5, noiseFine: 0.5, season: .winter, latitude: 47)
        let summer = GroundClassifier.sample(altitude: 2600, slopeDegrees: 10, noiseLarge: 0.5, noiseMedium: 0.5, noiseFine: 0.5, season: .summer, latitude: 47)
        #expect(winter.snow > 0.9)
        #expect(summer.snow < 0.2)
    }

    @Test func steepGroundIsRock() {
        let g = GroundClassifier.sample(altitude: 1500, slopeDegrees: 60, noiseLarge: 0.5, noiseMedium: 0.5, noiseFine: 0.5, season: .summer, latitude: 47)
        #expect(g.rock > 0.95)
    }

    @Test func rockShowsLayersAndKeepsSnowOnItsLedges() {
        func brightness(_ altitude: Float, _ season: LiveSeason) -> Float {
            let g = GroundClassifier.sample(altitude: altitude, slopeDegrees: 60, noiseLarge: 0.5, noiseMedium: 0.5, noiseFine: 0.9, season: season, latitude: 47)
            return (g.albedo.x + g.albedo.y + g.albedo.z) / 3
        }
        let heights = stride(from: Float(600), through: 620, by: 0.5).map { $0 }
        let summer = heights.map { brightness($0, .summer) }
        #expect((summer.max() ?? 0) - (summer.min() ?? 0) > 0.05)
        let winter = heights.map { brightness($0, .winter) }
        #expect((winter.max() ?? 0) > (summer.max() ?? 1) + 0.15)
    }

    @Test func autumnMeadowsAreYellowerThanSummerOnes() {
        let summer = GroundClassifier.sample(altitude: 2100, slopeDegrees: 5, noiseLarge: 0.9, noiseMedium: 0.9, noiseFine: 0.5, season: .summer, latitude: 47)
        let autumn = GroundClassifier.sample(altitude: 2100, slopeDegrees: 5, noiseLarge: 0.9, noiseMedium: 0.9, noiseFine: 0.5, season: .autumn, latitude: 47)
        #expect(autumn.albedo.x > summer.albedo.x)
    }

    @Test func bakedFlatLowlandIsGreenAndSnowFieldIsWhite() {
        let summer = LiveEnvironment(setting: .summer, time: .noon, customHour: 12, latitude: 47)
        let flat = [Float](repeating: 700, count: 64 * 64)
        let pixels = GroundBaker.bake(heights: flat, size: 64, settings: settings(summer))
        #expect(pixels.count == 64 * 64 * 4)
        let centre = (32 * 64 + 32) * 4
        #expect(pixels[centre + 1] > pixels[centre] && pixels[centre + 1] > pixels[centre + 2])
        #expect(pixels[centre + 3] == 255)

        let winter = LiveEnvironment(setting: .winter, time: .noon, customHour: 12, latitude: 47)
        let high = [Float](repeating: 3200, count: 64 * 64)
        let snow = GroundBaker.bake(heights: high, size: 64, settings: settings(winter))
        #expect(snow[centre] > 150 && snow[centre + 1] > 150 && snow[centre + 2] > 150)
    }

    @Test func strideShrinksTheTexture() {
        let env = LiveEnvironment(setting: .summer, time: .noon, customHour: 12, latitude: 47)
        let pixels = GroundBaker.bake(heights: [Float](repeating: 700, count: 64 * 64), size: 64, settings: settings(env, stride: 2))
        #expect(pixels.count == 32 * 32 * 4)
    }

    @Test func slopeFacingTheSunIsBrighterThanOneFacingAway() {
        // A ramp rising to the east: its surface faces west. With the sun in the west (afternoon) it is lit, in the east it is not.
        var ramp = [Float](repeating: 0, count: 64 * 64)
        for y in 0..<64 { for x in 0..<64 { ramp[y * 64 + x] = 700 + Float(x) * 4 } }
        let west = LiveEnvironment(setting: .summer, time: .custom, customHour: 17, latitude: 47)
        let east = LiveEnvironment(setting: .summer, time: .custom, customHour: 7, latitude: 47)
        let lit = GroundBaker.bake(heights: ramp, size: 64, settings: settings(west))
        let shaded = GroundBaker.bake(heights: ramp, size: 64, settings: settings(east))
        let centre = (32 * 64 + 32) * 4
        let litSum = Int(lit[centre]) + Int(lit[centre + 1]) + Int(lit[centre + 2])
        let shadedSum = Int(shaded[centre]) + Int(shaded[centre + 1]) + Int(shaded[centre + 2])
        #expect(litSum > shadedSum)
    }

    @Test func skyIsBrighterAroundTheSun() {
        let env = LiveEnvironment(setting: .summer, time: .goldenHour, customHour: 12, latitude: 47)
        let width = 128, height = 64
        let pixels = SkyBaker.bake(width: width, height: height, environment: env)
        func brightness(azimuth: Double) -> Int {
            let column = Int((azimuth.truncatingRemainder(dividingBy: 360)) / 360 * Double(width - 1))
            let row = Int((90 - env.sunElevation) / 100 * Double(height - 1))
            let i = (row * width + column) * 4
            return Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])
        }
        #expect(brightness(azimuth: env.sunAzimuth) > brightness(azimuth: env.sunAzimuth + 180))
    }

    @Test func roadTexturesHaveLinesAndRuts() {
        let asphalt = RoadTextureBaker.bake(surface: .asphalt)
        func pixel(_ column: Int, _ row: Int) -> Int { Int(asphalt[(row * 128 + column) * 4]) }
        #expect(pixel(63, 10) > 200)         // dash of the centre line
        #expect(pixel(63, 200) < 130)        // gap between the dashes
        #expect(pixel(7, 150) > 200)         // edge line
        #expect(pixel(30, 150) < 130)        // plain asphalt
        let gravel = RoadTextureBaker.bake(surface: .gravel)
        #expect(gravel.count == 128 * 256 * 4)
    }

    @Test func plantPaletteChangesWithTheSeason() {
        let summer = ObjectPalette.colors(season: .summer), autumn = ObjectPalette.colors(season: .autumn)
        #expect(summer.count == ObjectPalette.count)
        #expect(summer[ObjectPalette.Index.tuft] != autumn[ObjectPalette.Index.tuft])
        #expect(ObjectPalette.rgba(season: .winter).count == ObjectPalette.count * 4)
        #expect(ObjectPalette.uv(15).x < 1 && ObjectPalette.uv(0).x > 0)
    }

    @Test func theFigureTableHasBrightClothesInEverySeason() {
        for season in [LiveSeason.spring, .summer, .autumn, .winter] {
            let figure = ObjectPalette.figureColors(season: season)
            #expect(figure.count == ObjectPalette.count)
            #expect(ObjectPalette.figureRGBA(season: season).count == ObjectPalette.count * 4)
            for index in [ObjectPalette.Index.jersey, ObjectPalette.Index.shorts, ObjectPalette.Index.helmet, ObjectPalette.Index.frame] {
                let colour = figure[index]
                #expect((colour.max() - colour.min()) > 0.5, "clothes are saturated")
            }
        }
        #expect(ObjectPalette.figureColors(season: .summer)[ObjectPalette.Index.jersey] != ObjectPalette.colors(season: .summer)[ObjectPalette.Index.jersey])
        #expect(ObjectPalette.figureColors(season: .summer)[ObjectPalette.Index.tuft] == ObjectPalette.colors(season: .summer)[ObjectPalette.Index.tuft])
    }
}

@Suite struct LiveMeshTests {
    @Test func terrainMeshHasTheExpectedShapeAndFacesUp() {
        let tile = TileID(zoom: 14, x: 8000, y: 5400)
        let geo = TileMath.coordinate(pixelX: Double(tile.x * 256), pixelY: Double(tile.y * 256), zoom: 14)
        let frame = LocalFrame(origin: GeoPoint(latitude: geo.latitude, longitude: geo.longitude))
        let mesh = TerrainMesh.build(tile: tile, step: 64, frame: frame, baseHeight: 1000, skirt: 20, flipV: true) { _, _ in 1100 }
        // 5 x 5 grid vertices plus 16 skirt vertices; 32 surface triangles plus 16 skirt quads in both directions.
        #expect(mesh.positions.count == 25 + 16)
        #expect(mesh.indices.count == 4 * 4 * 6 + 16 * 12)
        for triangle in 0..<32 { #expect(faceNormal(mesh, triangle).y > 0) }
        #expect(mesh.uvs.allSatisfy { $0.x >= 0 && $0.x <= 1 && $0.y >= 0 && $0.y <= 1 })
        #expect(abs(mesh.positions[0].y - 100) < 0.001)
        #expect(mesh.positions[0].x < mesh.positions[4].x)      // east to the right
        #expect(mesh.positions[0].z < mesh.positions[20].z)     // south has larger z
        // The north-west corner has the texture's top-left corner (v = 1 when flipped).
        #expect(mesh.uvs[0] == SIMD2<Float>(0, 1))
    }

    private func straightRoad(length: Int = 10) -> [RoadStation] {
        (0...length).map { RoadStation(center: SIMD3(0, 0, -3 * Float($0)), leftY: 0, rightY: 0, tangent: SIMD2(0, -1)) }
    }

    @Test func roadRibbonFacesUpAndHasTheRightWidth() {
        let mesh = RoadMesh.build(stations: straightRoad(), startDistance: 0, spacing: 3, textureLength: 12, flipV: false)
        #expect(!mesh.isEmpty)
        for triangle in 0..<mesh.triangleCount { #expect(faceNormal(mesh, triangle).y > 0) }
        let xs = mesh.positions.map(\.x)
        #expect(abs((xs.max() ?? 0) - 3) < 0.001 && abs((xs.min() ?? 0) + 3) < 0.001)
        #expect(mesh.uvs.allSatisfy { $0.y >= 0 && $0.y <= 1 })
        #expect(mesh.normals.count == mesh.positions.count)
    }

    @Test func roadTextureRestartsEveryTextureLength() {
        // 30 m of road with a 12 m texture: the texture coordinate must jump back at 12 m and 24 m without a quad across the jump.
        let mesh = RoadMesh.build(stations: straightRoad(), startDistance: 0, spacing: 3, textureLength: 12, flipV: false)
        let rows = mesh.positions.count / 2
        #expect(rows == 11 + 2)                             // 11 stations plus one doubled row at each of 12 m and 24 m
        #expect(mesh.triangleCount == 2 * (rows - 1 - 2))   // no quads across the two jumps
    }

    @Test func skyDomeFacesInwards() {
        let mesh = SkyDomeMesh.build(radius: 100, rings: 8, segments: 16, flipV: true)
        for triangle in 0..<mesh.triangleCount {
            let a = mesh.positions[Int(mesh.indices[triangle * 3])]
            let b = mesh.positions[Int(mesh.indices[triangle * 3 + 1])]
            let c = mesh.positions[Int(mesh.indices[triangle * 3 + 2])]
            let normal = faceNormal(mesh, triangle)
            if simd_length(normal) < 0.05 { continue }        // the ring at the zenith collapses to a point
            #expect(simd_dot(normal, (a + b + c) / 3) < 0)
        }
        #expect(mesh.positions.map(\.y).max()! > 99)
    }

    @Test func theCacheKeepsWithinItsLimitAndDropsTheOldestFirst() {
        let gb = CachePolicy.bytesPerGigabyte
        #expect(CachePolicy.limitBytes(gigabytes: 8) == 8 * gb)
        #expect(CachePolicy.limitBytes(gigabytes: 100) == 8 * gb)
        #expect(CachePolicy.limitBytes(gigabytes: 0.01) == gb / 4)
        #expect(CachePolicy.limitBytes(gigabytes: 0) == 2 * gb)
        #expect(CachePolicy.limitBytes(gigabytes: .nan) == 2 * gb)

        let now = Date()
        let entries = (0..<10).map { CachePolicy.Entry(path: "file\($0)", bytes: 100, lastUsed: now.addingTimeInterval(Double($0) * 60)) }
        #expect(CachePolicy.evictions(entries, limitBytes: 1000).isEmpty)
        #expect(CachePolicy.evictions(entries, limitBytes: 1500).isEmpty)
        // 1000 bytes in a limit of 900: down to 85 % = 765, so three files go, the three oldest.
        #expect(CachePolicy.evictions(entries.shuffled(), limitBytes: 900) == ["file0", "file1", "file2"])
        // A file that was used again is kept.
        var refreshed = entries
        refreshed[0].lastUsed = now.addingTimeInterval(10_000)
        #expect(CachePolicy.evictions(refreshed, limitBytes: 900) == ["file1", "file2", "file3"])
        #expect(CachePolicy.evictions([], limitBytes: 10).isEmpty)
        // One file bigger than the limit goes alone.
        #expect(CachePolicy.evictions([CachePolicy.Entry(path: "big", bytes: 5000, lastUsed: now)], limitBytes: 1000) == ["big"])
    }

    @Test func storedAnswersAreCheckedByTheirEnd() {
        let good = Data("{\"version\":0.6,\"elements\":[]}\n".utf8)
        #expect(CachePolicy.looksComplete(good))
        #expect(!CachePolicy.looksComplete(Data("{\"version\":0.6,\"elements\":[{\"type\":".utf8)))
        #expect(!CachePolicy.looksComplete(Data()))
        #expect(!CachePolicy.looksComplete(Data("<html>error page that is long enough</html>".utf8)))
        #expect(!CachePolicy.looksComplete(Data(repeating: 0x20, count: 40)))
    }

    @Test func theShadedColourTableHasARowPerBrightness() {
        let rows = ObjectPalette.shadeRows
        #expect(rows == ObjectPalette.shadeBrightness.count && rows >= 3)
        let table = ObjectPalette.shadedRGBA(season: .summer)
        #expect(table.count == ObjectPalette.count * rows * 4)
        // Row 0 is the colour table itself, the next rows are darker, with full alpha.
        let flat = ObjectPalette.rgba(season: .summer)
        #expect(Array(table[0..<flat.count]) == flat)
        let mid = ObjectPalette.Index.coniferMid
        let green = { (row: Int) in Int(table[(row * ObjectPalette.count + mid) * 4 + 1]) }
        for row in 1..<rows { #expect(green(row) < green(row - 1)) }
        #expect(stride(from: 3, to: table.count, by: 4).allSatisfy { table[$0] == 255 })
        // The sun factor darkens everything.
        let dusk = ObjectPalette.shadedRGBA(season: .summer, factor: 0.5)
        #expect(Int(dusk[mid * 4 + 1]) < Int(table[mid * 4 + 1]) * 6 / 10)
    }

    @Test func theTerrainIsLoweredAlongTheRoad() {
        #expect(SceneryRules.roadTrench(distance: 0) == 0.8)
        #expect(SceneryRules.roadTrench(distance: 9) == 0.8)
        #expect(SceneryRules.roadTrench(distance: 24) == 0)
        #expect(SceneryRules.roadTrench(distance: 100) == 0)
        var last = 1.0
        for distance in stride(from: 0.0, through: 30, by: 2) {
            let value = SceneryRules.roadTrench(distance: distance)
            #expect(value <= last + 1e-12 && value >= 0)
            last = value
        }
    }

    @Test func treesChangeWithAltitude() {
        let line = 1900.0
        // Valley: mostly leaves; high up: needles only.
        #expect(SceneryRules.broadleafShare(altitude: 300, treeline: line, mixNoise: 0.5) > 0.85)
        #expect(SceneryRules.broadleafShare(altitude: 700, treeline: line, mixNoise: 0.5) > 0.8)
        #expect(SceneryRules.broadleafShare(altitude: 1500, treeline: line, mixNoise: 0.9) == 0)
        #expect(SceneryRules.broadleafShare(altitude: 2000, treeline: line, mixNoise: 1) == 0)
        // Between them it falls, and the noise makes patches without changing the ends.
        var last = 1.0
        for altitude in stride(from: 600.0, through: 1500, by: 100) {
            let share = SceneryRules.broadleafShare(altitude: altitude, treeline: line, mixNoise: 0.5)
            #expect(share <= last + 1e-9)
            last = share
        }
        #expect(SceneryRules.broadleafShare(altitude: 1100, treeline: line, mixNoise: 0.95) > SceneryRules.broadleafShare(altitude: 1100, treeline: line, mixNoise: 0.05) + 0.2)
        #expect(SceneryRules.broadleafShare(altitude: 300, treeline: line, mixNoise: 0) <= 0.92)
        // The share follows the tree line: in the far north the leaves stop lower.
        #expect(SceneryRules.broadleafShare(altitude: 600, treeline: 900, mixNoise: 0.5) < SceneryRules.broadleafShare(altitude: 600, treeline: 1900, mixNoise: 0.5))
        // Larches appear near the tree line only; the crowns get narrower.
        #expect(SceneryRules.larchShare(altitude: 1000, treeline: line) == 0)
        #expect(SceneryRules.larchShare(altitude: 1900, treeline: line) > 0.3)
        #expect(SceneryRules.crownRadiusFactor(altitude: 1900, treeline: line) < SceneryRules.crownRadiusFactor(altitude: 500, treeline: line) - 0.04)
    }

    @Test func nearTreesHaveRaggedTiersAndSeveralCrowns() {
        var near = MeshData(), far = MeshData()
        PlantMesh.conifer(into: &near, base: .zero, height: 10, radius: 3, full: true, lower: 2, upper: 3, rotation: 0)
        PlantMesh.conifer(into: &far, base: .zero, height: 10, radius: 3, full: false, lower: 2, upper: 3, rotation: 0)
        #expect(near.triangleCount >= 70 && near.triangleCount < 140)
        #expect(far.triangleCount < 12)
        // Two greens alternate on the tiers.
        #expect(Set(near.uvs.map(\.x)).count >= 4)
        // The tier tips hang below the notches: some tier starts lower than its base height would give (droop), and nothing is below the foot.
        #expect((near.positions.map(\.y).min() ?? 0) >= -0.001)
        for triangle in 0..<near.triangleCount {
            let a = near.positions[triangle * 3]
            let normal = near.normals[triangle * 3]
            #expect(simd_length(normal) > 0.99)
            #expect(a.y.isFinite)
        }
        var crowns = MeshData(), single = MeshData()
        PlantMesh.broadleaf(into: &crowns, base: .zero, height: 10, season: .summer, birch: false, seed: 5, full: true)
        PlantMesh.broadleaf(into: &single, base: .zero, height: 10, season: .summer, birch: false, seed: 5, full: false)
        #expect(crowns.triangleCount > single.triangleCount + 80)
        #expect(Set(crowns.uvs.map(\.x)).count >= 3)
        var bare = MeshData()
        PlantMesh.broadleaf(into: &bare, base: .zero, height: 10, season: .winter, birch: false, seed: 5, full: true)
        #expect(!bare.isEmpty && bare.triangleCount < crowns.triangleCount)
        // The trees are bright: the greens of the palette are lively, not grey.
        let colours = ObjectPalette.colors(season: .summer)
        for index in [ObjectPalette.Index.coniferMid, ObjectPalette.Index.coniferLight, ObjectPalette.Index.leaf, ObjectPalette.Index.leafLight] {
            let c = colours[index]
            #expect(c.y > c.x + 0.15 && c.y > c.z + 0.15)
        }
    }

    @Test func plantsAreFlatShadedAndFaceOutwards() {
        var mesh = MeshData()
        PlantMesh.conifer(into: &mesh, base: .zero, height: 10, radius: 3, full: true, lower: 1, upper: 3, rotation: 0)
        #expect(mesh.triangleCount > 30)
        #expect(mesh.normals.count == mesh.positions.count && mesh.uvs.count == mesh.positions.count)
        // The tip of the tree is above its foot and the widest part is about the radius.
        #expect((mesh.positions.map(\.y).max() ?? 0) > 9.9)
        #expect((mesh.positions.map { hypot($0.x, $0.z) }.max() ?? 0) < 3.01)
        var rock = MeshData()
        rock.addRock(center: SIMD3(0, 1, 0), scale: SIMD3(2, 1, 2), seed: 3, paletteA: 6, paletteB: 7)
        #expect(rock.triangleCount == 20)
        for triangle in 0..<20 {
            let a = rock.positions[triangle * 3]
            #expect(simd_dot(rock.normals[triangle * 3], a - SIMD3(0, 1, 0)) > 0)
        }
    }
}

@Suite struct LiveSceneryTests {
    /// A 400 m route going east.
    private func eastRoute() -> (LocalRoute, LocalFrame) {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        let points = (0...8).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }
        return (LocalRoute(points: points, frame: frame), frame)
    }

    private let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 1000, surface: .asphalt)

    @Test func routeAndCamera() {
        let (route, _) = eastRoute()
        #expect(abs(route.totalMeters - 400) < 1)
        let p = route.point(at: 100)
        #expect(abs(p.x - 100) < 0.5 && abs(p.y) < 0.5)
        let t = route.tangent(at: 100)
        #expect(t.x > 0.99)
        let pose = ChaseCamera.pose(route: route, distance: 100, behind: 4, lookAhead: 20)
        #expect(abs(pose.position.x - 96) < 0.5)
        #expect(abs(pose.target.x - 120) < 0.5)
        #expect(abs(pose.heading - .pi / 2) < 0.05)        // east
        // Before the start the camera is extrapolated behind the first point.
        let start = ChaseCamera.pose(route: route, distance: 0, behind: 4, lookAhead: 20)
        #expect(start.position.x < -3.5)
        #expect(FollowSmoothing.factor(dt: 0.1, tau: 0.25) > 0 && FollowSmoothing.factor(dt: 100, tau: 0.25) > 0.99)
    }

    @Test func theRiderStaysInThePictureInAHairpin() {
        let camera = SIMD2(0.0, 0.0), rider = SIMD2(0.0, 4.0)
        // A gentle bend changes nothing.
        #expect(ChaseCamera.keepingInView(rider: rider, from: camera, target: SIMD2(2, 25)) == SIMD2(2, 25))
        for target in [SIMD2(20.0, 3.0), SIMD2(-20, 3), SIMD2(5, -15), SIMD2(-3, -10)] {
            let turned = ChaseCamera.keepingInView(rider: rider, from: camera, target: target)
            #expect(abs(abs(atan2(turned.x, turned.y)) - ChaseCamera.widestAngle) < 1e-9)
            #expect((turned.x > 0) == (target.x > 0))
            #expect(abs(hypot(turned.x, turned.y) - hypot(target.x, target.y)) < 1e-9)
        }
    }

    @Test func routeTilesAreFoundInOrder() {
        let (route, frame) = eastRoute()
        let tiles = route.tiles(from: 0, to: 400, frame: frame, zoom: 14)
        #expect(!tiles.isEmpty)
        #expect(Set(tiles).count == tiles.count)
    }

    @Test func onlyTheLastChunkGetsTheFinishGate() {
        let (route, _) = eastRoute()
        func highRedTriangles(_ mesh: MeshData) -> Int {
            let red = ObjectPalette.uv(ObjectPalette.Index.postRed)
            return (0..<mesh.triangleCount).filter { t in
                let i = Int(mesh.indices[t * 3])
                return simd_length(mesh.uvs[i] - red) < 1e-5 && mesh.positions[i].y > 5
            }.count
        }
        let first = SceneryChunk.build(route: route, from: 0, to: 250, params: params) { _, _ in 1000 }
        let last = SceneryChunk.build(route: route, from: 250, to: 500, params: params) { _, _ in 1000 }
        #expect(highRedTriangles(first?.objects ?? MeshData()) == 0)
        #expect(highRedTriangles(last?.objects ?? MeshData()) > 0)
        // Without heights beside the road the gate is left out, the chunk is still built.
        let narrow = SceneryChunk.build(route: route, from: 250, to: 500, params: params) { _, north in abs(north) < 4 ? 1000 : nil }
        #expect(narrow != nil)
    }

    @Test func nothingIsBuiltWithoutTerrain() {
        let (route, _) = eastRoute()
        let chunk = SceneryChunk.build(route: route, from: 0, to: 200, params: params) { _, _ in nil }
        #expect(chunk == nil)
    }

    @Test func flatTerrainGivesRoadAndPlantsButNoRails() {
        let (route, _) = eastRoute()
        let chunk = SceneryChunk.build(route: route, from: 0, to: 250, params: params) { _, _ in 1000 }
        #expect(chunk != nil)
        #expect((chunk?.road.triangleCount ?? 0) > 100)
        #expect(chunk?.rails.isEmpty == true)
        #expect((chunk?.objects.triangleCount ?? 0) > 100)
        // The road lies just above the ground (height 1000 - base 1000 + lift).
        #expect(abs((chunk?.road.positions.first?.y ?? 0) - SceneryChunk.roadLift) < 0.01)
    }

    @Test func aDropBesideTheRoadGetsAGuardRail() {
        let (route, _) = eastRoute()
        // The road runs east along north = 0; the ground falls away steeply to the south (the right-hand side).
        let chunk = SceneryChunk.build(route: route, from: 0, to: 200, params: params) { _, north in 1000 - max(0, -north - 3) * 1.2 }
        #expect((chunk?.rails.triangleCount ?? 0) > 20)
    }

    @Test func scenerySameInputSameOutput() {
        let (route, _) = eastRoute()
        let a = SceneryChunk.build(route: route, from: 0, to: 250, params: params) { _, _ in 1000 }
        let b = SceneryChunk.build(route: route, from: 0, to: 250, params: params) { _, _ in 1000 }
        #expect(a?.objects == b?.objects)
        #expect(a?.road == b?.road)
        let other = SceneryParams(season: .summer, latitude: 47, baseHeight: 1000, surface: .asphalt, seed: 99)
        let c = SceneryChunk.build(route: route, from: 0, to: 250, params: other) { _, _ in 1000 }
        #expect(a?.objects != c?.objects)
    }

    @Test func noTreesAboveTheTreeLine() {
        let (route, _) = eastRoute()
        let high = SceneryChunk.build(route: route, from: 0, to: 250, params: params) { _, _ in 2600 }
        let low = SceneryChunk.build(route: route, from: 0, to: 250, params: params) { _, _ in 1000 }
        // Trees are the tall things: above the tree line nothing grows higher than rocks and tufts.
        let highTop = (high?.objects.positions.map(\.y).max() ?? 0) - (2600 - 1000)
        let lowTop = (low?.objects.positions.map(\.y).max() ?? 0)
        #expect(highTop < 6)
        #expect(lowTop > 5)
    }

    @Test func nothingGrowsOnAnotherLegOfAHairpin() {
        // East for 200 m, a turn, and back west 20 m further north: the two legs of the road are only 20 m apart.
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
        let metersPerDegreeLongitude = 111_320.0 * cos(47.0 * .pi / 180)
        let metersPerDegreeLatitude = 111_320.0
        func geo(_ east: Double, _ north: Double) -> GeoPoint {
            GeoPoint(latitude: 47 + north / metersPerDegreeLatitude, longitude: 12 + east / metersPerDegreeLongitude)
        }
        var points = (0...4).map { geo(Double($0) * 50, 0) }
        points += [geo(210, 10), geo(200, 20)]
        points += (0...4).map { geo(200 - Double($0) * 50, 20) }
        let route = LocalRoute(points: points, frame: frame)
        #expect(abs(route.distanceToRoute(east: 100, north: 10) - 10) < 0.5)
        #expect(route.distanceToRoute(east: 100, north: 500, limit: 24) == 24)
        // Up to 10 m before the end of the route: the chequered finish line is drawn on the road itself.
        let chunk = SceneryChunk.build(route: route, from: 0, to: route.totalMeters - 10, params: params) { _, _ in 1000 }
        let objects = chunk?.objects
        #expect((objects?.triangleCount ?? 0) > 100)
        var closest = Double.infinity
        for p in objects?.positions ?? [] {
            closest = min(closest, route.distanceToRoute(east: Double(p.x), north: Double(-p.z)))
        }
        // The road is 6 m wide, so nothing may come nearer than 3 m to its middle.
        #expect(closest > 2.9)
    }

    @Test func theRiderIsABikeWithAPersonOnIt() {
        let mesh = RiderMesh.build()
        #expect(mesh.triangleCount > 3000 && mesh.triangleCount < 16000)
        #expect(mesh.normals.count == mesh.positions.count && mesh.uvs.count == mesh.positions.count)
        let ys = mesh.positions.map(\.y), zs = mesh.positions.map(\.z)
        #expect((ys.min() ?? 1) > -0.05 && (ys.min() ?? 1) < 0.05)       // the tyres touch the ground
        #expect((ys.max() ?? 0) > 1.5 && (ys.max() ?? 0) < 1.8)           // a person's height with a helmet
        #expect((zs.max() ?? 0) > 0.8 && (zs.min() ?? 0) < -0.8)          // wheelbase of about 1 m, looking along -z
        #expect(mesh.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
    }

    @Test func riderMotionMaths() {
        #expect(RiderMotion.frameIndex(phase: 0.0, frames: 12) == 0)
        #expect(RiderMotion.frameIndex(phase: 0.5, frames: 12) == 6)
        #expect(RiderMotion.frameIndex(phase: 7.999, frames: 12) == 11)
        #expect(RiderMotion.frameIndex(phase: 3.25, frames: 12) == 3)
        #expect(abs(RiderMotion.crankAngle(phase: 2.25) - Float.pi / 2) < 1e-4)
        #expect(RiderMotion.pitch(heightBehind: 0, heightAhead: 0.2, span: 2) > 0)
        #expect(RiderMotion.pitch(heightBehind: 5, heightAhead: 0, span: 2) == -0.35)
        #expect(RiderMotion.lean(speed: 10, turnRate: 0) == 0)
        #expect(RiderMotion.lean(speed: 10, turnRate: 0.3) > 0.25 && RiderMotion.lean(speed: 10, turnRate: 0.3) < 0.38)
        #expect(RiderMotion.lean(speed: 10, turnRate: -0.3) < 0)
        #expect(abs(RiderMotion.angleDifference(from: 6.2, to: 0.1) - (0.1 + 2 * .pi - 6.2)) < 1e-9)
        #expect(RiderMotion.angleDifference(from: 0.1, to: 6.2) < 0)
        #expect(CameraMode.handlebar.showsRider == false && CameraMode.chase.showsRider)
        #expect(CameraMode.far.behind > CameraMode.chase.behind)
    }

    @Test func wheelsAreSeparateParts() {
        let withWheels = RiderMesh.build()
        let without = RiderMesh.build(withWheels: false)
        let wheel = RiderMesh.wheel()
        #expect(without.triangleCount + 2 * wheel.triangleCount > withWheels.triangleCount - 100)
        #expect(without.triangleCount < withWheels.triangleCount)
        // A wheel is round around its axle.
        let radii = wheel.positions.map { hypot($0.y, $0.z) }
        #expect((radii.max() ?? 0) < RiderMesh.wheelRadius + 0.06)
        #expect(wheel.positions.allSatisfy { abs($0.x) < 0.07 })
    }

    @Test func rulesBehave() {
        #expect(SceneryRules.treeProbability(altitude: 800, slopeDegrees: 10, forestNoise: 0.8, treeline: 1900) > 0.5)
        #expect(SceneryRules.treeProbability(altitude: 2300, slopeDegrees: 10, forestNoise: 0.8, treeline: 1900) == 0)
        #expect(SceneryRules.treeProbability(altitude: 800, slopeDegrees: 50, forestNoise: 0.8, treeline: 1900) == 0)
        #expect(SceneryRules.meadowCover(altitude: 2000, slopeDegrees: 10, treeline: 1900, snowLine: 2900) > 0.9)
        #expect(SceneryRules.meadowCover(altitude: 2000, slopeDegrees: 10, treeline: 1900, snowLine: 900) < 0.1)
    }

    @Test func randomnessIsDeterministic() {
        var a = DeterministicRandom(seed: 42), b = DeterministicRandom(seed: 42), c = DeterministicRandom(seed: 43)
        let x = a.next(), y = b.next(), z = c.next()
        #expect(x == y)
        #expect(x != z)
        var r = DeterministicRandom(seed: 1)
        for _ in 0..<100 { let u = r.unit(); #expect(u >= 0 && u < 1) }
        for i in 0..<50 {
            let n = ValueNoise.fbm(Double(i) * 0.37, Double(i) * 0.91, octaves: 3)
            #expect(n >= 0 && n <= 1)
        }
    }
}

@Suite struct LiveOSMTests {
    private let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))

    /// A box 0.002 degrees high and 0.003 wide (about 220 x 230 m) from the origin, as Overpass `out geom` points.
    private func boxGeometry(_ s: Double = 47.000, _ n: Double = 47.002, _ w: Double = 12.000, _ e: Double = 12.003) -> String {
        let corners = [(s, w), (s, e), (n, e), (n, w), (s, w)]
        return "[" + corners.map { "{\"lat\":\($0.0),\"lon\":\($0.1)}" }.joined(separator: ",") + "]"
    }

    @Test func tagsBecomeLandClasses() {
        #expect(OverpassParser.classify(["natural": "water"]) == .water)
        #expect(OverpassParser.classify(["landuse": "reservoir"]) == .water)
        #expect(OverpassParser.classify(["landuse": "forest"]) == .forest)
        #expect(OverpassParser.classify(["natural": "wood"]) == .forest)
        #expect(OverpassParser.classify(["natural": "scree"]) == .scree)
        #expect(OverpassParser.classify(["landuse": "vineyard"]) == .farmland)
        #expect(OverpassParser.classify(["highway": "residential"]) == nil)
        #expect(LandClass.water.priority > LandClass.forest.priority)
        #expect(LandClass.water.allowsTrees == false && LandClass.forest.allowsTrees && LandClass.unknown.allowsGrass)
    }

    @Test func theQueryNamesTheBox() {
        let query = OverpassQuery.query(south: 47.1, west: 12.2, north: 47.3, east: 12.4)
        #expect(query.contains("47.10000,12.20000,47.30000,12.40000"))
        #expect(query.contains("out geom"))
    }

    @Test func theParserReadsWaysWaterwaysAndRelations() {
        let json = """
        {"elements":[
          {"type":"way","id":1,"tags":{"natural":"water"},"geometry":\(boxGeometry())},
          {"type":"way","id":2,"tags":{"waterway":"river"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.001,"lon":12.001}]},
          {"type":"way","id":3,"tags":{"highway":"path"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.001,"lon":12.001}]},
          {"type":"relation","id":4,"tags":{"landuse":"forest","type":"multipolygon"},"members":[
            {"type":"way","role":"outer","geometry":[{"lat":47.01,"lon":12.0},{"lat":47.01,"lon":12.003},{"lat":47.012,"lon":12.003}]},
            {"type":"way","role":"outer","geometry":[{"lat":47.012,"lon":12.003},{"lat":47.012,"lon":12.0},{"lat":47.01,"lon":12.0}]},
            {"type":"way","role":"inner","geometry":[{"lat":47.0105,"lon":12.001},{"lat":47.0105,"lon":12.002},{"lat":47.011,"lon":12.002},{"lat":47.0105,"lon":12.001}]}
          ]}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        #expect(data != nil)
        #expect(data?.polygons.count == 2)
        #expect(data?.polygons.first?.landClass == .water)
        #expect(data?.polygons.last?.landClass == .forest)
        #expect(data?.waterways.count == 1 && data?.waterways.first?.width == 8)
        #expect(OverpassParser.parse(Data("not json".utf8), frame: frame) == nil)
    }

    @Test func piecesAreJoinedIntoRings() {
        let a = SIMD2<Double>(0, 0), b = SIMD2<Double>(10, 0), c = SIMD2<Double>(10, 10), d = SIMD2<Double>(0, 10)
        let rings = OverpassParser.joinRings([[a, b, c], Array([a, d, c].reversed()), [SIMD2(50, 50), SIMD2(60, 60)]])
        #expect(rings.count == 1)
        #expect(rings.first?.first == rings.first?.last)
        #expect((rings.first?.count ?? 0) == 5)
    }

    @Test func paintingFillsTheInsideOnlyAndHigherPriorityStays() {
        var map = LandCoverMap(minEast: -100, minNorth: -100, maxEast: 400, maxNorth: 400, cell: 10)
        let data = OverpassParser.parse(Data("""
        {"elements":[{"type":"way","tags":{"natural":"water"},"geometry":\(boxGeometry())}]}
        """.utf8), frame: frame)
        map.paint(data ?? OSMData())
        #expect(map.landClass(east: 110, north: 110) == .water)
        #expect(map.landClass(east: 300, north: 300) == .unknown)
        #expect(map.landClass(east: -50, north: 110) == .unknown)
        #expect(map.landClass(east: 5000, north: 0) == .unknown)
        // A meadow painted over the lake does not replace it; over unknown ground it does.
        let meadow = OSMPolygon(landClass: .meadow, ring: [SIMD2(-100, -100), SIMD2(400, -100), SIMD2(400, 400), SIMD2(-100, 400), SIMD2(-100, -100)])
        map.paint(meadow)
        #expect(map.landClass(east: 110, north: 110) == .water)
        #expect(map.landClass(east: 300, north: 300) == .meadow)
    }

    @Test func nothingGrowsOnLandMarkedAsWater() {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        let points = (0...8).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }
        let route = LocalRoute(points: points, frame: frame)
        let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 1000, surface: .asphalt)
        var map = LandCoverMap(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300, cell: 10)
        map.paint(OSMPolygon(landClass: .water, ring: [SIMD2(-100, 25), SIMD2(600, 25), SIMD2(600, 250), SIMD2(-100, 250), SIMD2(-100, 25)]))
        let dry = SceneryChunk.build(route: route, from: 0, to: 250, params: params) { _, _ in 1000 }
        let wet = SceneryChunk.build(route: route, from: 0, to: 250, params: params, landCover: map) { _, _ in 1000 }
        #expect((wet?.objects.triangleCount ?? 0) < (dry?.objects.triangleCount ?? 0))
        for p in wet?.objects.positions ?? [] {
            let north = Double(-p.z)
            // Tree crowns may reach over the border a little.
            #expect(!(north > 32 && north < 240 && p.x > 0 && p.x < 250))
        }
    }

    @Test func noStreetLampsAreGuessedInATown() {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        let points = (0...8).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }
        let route = LocalRoute(points: points, frame: frame)
        let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 1000, surface: .asphalt)
        var town = LandCoverMap(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300, cell: 10)
        town.paint(OSMPolygon(landClass: .urban, ring: [SIMD2(-100, -300), SIMD2(600, -300), SIMD2(600, 300), SIMD2(-100, 300), SIMD2(-100, -300)]))
        let metal = ObjectPalette.uv(ObjectPalette.Index.metal)
        let built = SceneryChunk.build(route: route, from: 0, to: 300, params: params, landCover: town) { _, _ in 1000 }
        let metalCount = built?.objects.uvs.filter { $0 == metal }.count ?? -1
        #expect(metalCount == 0)                                           // the lamps come from the map only (FurnitureMesh)
    }

    @Test func aPostIsAClosedBoxWithoutABottom() {
        var mesh = MeshData()
        mesh.addPost(base: SIMD3(10, 2, 3), height: 4, halfWidth: 0.1, paletteIndex: ObjectPalette.Index.metal)
        #expect(mesh.triangleCount == 10)
        for normal in mesh.normals { #expect(normal.y > -0.01) }
        #expect(abs((mesh.positions.map { $0.y }.max() ?? 0) - 6) < 1e-5)
        #expect(abs((mesh.positions.map { $0.y }.min() ?? 0) - 2) < 1e-5)
    }

    @Test func groundColourFollowsTheLandCover() {
        let water = GroundClassifier.sample(altitude: 800, slopeDegrees: 2, noiseLarge: 0.5, noiseMedium: 0.5, noiseFine: 0.5, season: .summer, latitude: 47, land: .water)
        #expect(water.albedo.z > water.albedo.x && water.albedo.z > water.albedo.y * 0.9)
        let forest = GroundClassifier.sample(altitude: 800, slopeDegrees: 2, noiseLarge: 0.1, noiseMedium: 0.5, noiseFine: 0.5, season: .summer, latitude: 47, land: .forest)
        let meadow = GroundClassifier.sample(altitude: 800, slopeDegrees: 2, noiseLarge: 0.1, noiseMedium: 0.5, noiseFine: 0.5, season: .summer, latitude: 47, land: .meadow)
        #expect(forest.albedo.y < meadow.albedo.y)
        let winterLake = GroundClassifier.sample(altitude: 800, slopeDegrees: 2, noiseLarge: 0.5, noiseMedium: 0.5, noiseFine: 0.5, season: .winter, latitude: 47, land: .water)
        #expect(winterLake.albedo.x > water.albedo.x)
    }
}

@Suite struct LiveWaterTests {
    private func area(_ ring: [SIMD2<Double>], _ triangles: [Int]) -> Double {
        var sum = 0.0
        var i = 0
        while i + 2 < triangles.count {
            let a = ring[triangles[i]], b = ring[triangles[i + 1]], c = ring[triangles[i + 2]]
            sum += abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) / 2
            i += 3
        }
        return sum
    }

    @Test func aSquareBecomesTwoTriangles() {
        let ring: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(10, 0), SIMD2(10, 10), SIMD2(0, 10), SIMD2(0, 0)]
        let triangles = PolygonTriangulator.triangulate(ring)
        #expect(triangles.count == 6)
        #expect(abs(area(ring, triangles) - 100) < 1e-9)
    }

    @Test func aConcaveShapeKeepsItsArea() {
        // An L shape (clockwise): 10 x 10 with a 5 x 5 corner cut out = 75.
        let ring: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(0, 10), SIMD2(5, 10), SIMD2(5, 5), SIMD2(10, 5), SIMD2(10, 0)]
        let triangles = PolygonTriangulator.triangulate(ring)
        #expect(triangles.count == 12)
        #expect(abs(area(ring, triangles) - 75) < 1e-9)
    }

    @Test func aRoundLakeIsFilledAndSimplified() {
        let ring = (0..<1000).map { SIMD2<Double>(cos(Double($0) / 1000 * 2 * .pi) * 100, sin(Double($0) / 1000 * 2 * .pi) * 100) }
        let simple = PolygonTriangulator.simplify(ring, maxPoints: 100)
        #expect(simple.count == 100)
        let triangles = PolygonTriangulator.triangulate(simple)
        #expect(triangles.count == 98 * 3)
        #expect(abs(area(simple, triangles) - Double.pi * 100 * 100) < 600)
    }

    @Test func lakesAndRiversBecomeFlatMeshes() {
        var data = OSMData()
        data.polygons = [OSMPolygon(landClass: .water, ring: [SIMD2(0, 0), SIMD2(100, 0), SIMD2(100, 100), SIMD2(0, 100), SIMD2(0, 0)]),
                         OSMPolygon(landClass: .forest, ring: [SIMD2(200, 0), SIMD2(300, 0), SIMD2(300, 100), SIMD2(200, 100), SIMD2(200, 0)])]
        data.waterways = [OSMWaterway(width: 8, points: [SIMD2(-100, 50), SIMD2(-50, 50), SIMD2(-50, 100)])]
        let result = WaterMesh.build(data) { _, _ in 800 }
        #expect(result.skipped == 0)
        // Two triangles for the lake and four for the two river pieces; the forest is not water.
        #expect(result.mesh.triangleCount == 2 && result.streams.triangleCount == 4)
        let lakeHeights = result.mesh.positions.filter { $0.x >= 0 && $0.x <= 100 }.map(\.y)
        #expect(lakeHeights.allSatisfy { abs($0 - 800.25) < 0.01 })
        for triangle in 0..<result.mesh.triangleCount {
            let a = result.mesh.positions[Int(result.mesh.indices[triangle * 3])]
            let b = result.mesh.positions[Int(result.mesh.indices[triangle * 3 + 1])]
            let c = result.mesh.positions[Int(result.mesh.indices[triangle * 3 + 2])]
            #expect(simd_cross(b - a, c - a).y > 0)         // facing up
        }
        let unknownTerrain = WaterMesh.build(data) { _, _ in nil }
        #expect(unknownTerrain.mesh.isEmpty && unknownTerrain.streams.isEmpty && unknownTerrain.skipped == 2)
    }
}

@Suite struct BridgeTests {
    let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))

    /// A route 400 m east from the origin.
    private func eastRoute() -> LocalRoute {
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        let points = (0...8).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }
        return LocalRoute(points: points, frame: frame)
    }

    @Test func theParserKeepsBridgesAndLeavesTunnelsAndLayersOut() {
        let json = """
        {"elements":[
          {"type":"way","tags":{"highway":"secondary","bridge":"yes"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.001}]},
          {"type":"way","tags":{"highway":"secondary","bridge":"viaduct","layer":"2"},"geometry":[{"lat":47.001,"lon":12.0},{"lat":47.001,"lon":12.001}]},
          {"type":"way","tags":{"highway":"secondary","tunnel":"yes","layer":"-1"},"geometry":[{"lat":47.002,"lon":12.0},{"lat":47.002,"lon":12.001}]},
          {"type":"way","tags":{"highway":"secondary","bridge":"no"},"geometry":[{"lat":47.003,"lon":12.0},{"lat":47.003,"lon":12.001}]},
          {"type":"way","tags":{"highway":"secondary","layer":"1"},"geometry":[{"lat":47.004,"lon":12.0},{"lat":47.004,"lon":12.001}]}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        #expect(data?.bridges.count == 2)
        // Only the plain way (bridge=no) is a street; bridges are not drawn as ribbons on the ground, nor are tunnels or layered ways.
        #expect(data?.streets.count == 1)
    }

    @Test func theLandCoverMapKeepsEachBridgeOnce() {
        var data = OSMData()
        data.bridges = [OSMBridge(kind: .secondary, points: [SIMD2(0, 0), SIMD2(50, 0)])]
        var map = LandCoverMap(minEast: -100, minNorth: -100, maxEast: 400, maxNorth: 400, cell: 10)
        map.paint(data)
        map.paint(data)
        #expect(map.bridges.count == 1)
    }

    @Test func theRouteStretchOnABridgeIsFoundAndACrossingIsNot() {
        let route = eastRoute()
        let along = OSMBridge(kind: .secondary, points: [SIMD2(100, 2), SIMD2(200, 2)])
        let across = OSMBridge(kind: .secondary, points: [SIMD2(300, -20), SIMD2(300, 20)])
        let found = BridgeMesh.routeIntervals(route: route, bridges: [along, across], from: 0, to: 400)
        #expect(found.count == 1)
        #expect(abs((found.first?.lowerBound ?? 0) - 97) < 8)
        #expect(abs((found.first?.upperBound ?? 0) - 203) < 8)
        // A bridge that is cut by the end of the searched range is left out.
        #expect(BridgeMesh.routeIntervals(route: route, bridges: [along], from: 150, to: 400).isEmpty)
    }

    @Test func theRoadIsLevelOverABridgeAndGetsASlab() {
        let route = eastRoute()
        let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 1000, surface: .asphalt)
        var data = OSMData()
        data.bridges = [OSMBridge(kind: .secondary, points: [SIMD2(100, 0), SIMD2(200, 0)])]
        var map = LandCoverMap(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300, cell: 10)
        map.paint(data)
        let valley: (Double, Double) -> Double? = { east, _ in east > 100 && east < 200 ? 960 : 1000 }
        let without = SceneryChunk.build(route: route, from: 0, to: 300, params: params, heightAt: valley)
        let with = SceneryChunk.build(route: route, from: 0, to: 300, params: params, landCover: map, heightAt: valley)
        let dipped = without?.road.positions.filter { $0.x > 120 && $0.x < 180 }.map(\.y) ?? []
        let level = with?.road.positions.filter { $0.x > 120 && $0.x < 180 }.map(\.y) ?? []
        #expect(!dipped.isEmpty && !level.isEmpty)
        #expect(dipped.allSatisfy { $0 < -30 })
        #expect(level.allSatisfy { abs($0 - 0.45) < 0.05 })
        // A slab under the deck and piers down to the valley floor (about 40 m below).
        #expect((with?.objects.positions.map(\.y).min() ?? 0) < -38)
        #expect((with?.objects.triangleCount ?? 0) > (without?.objects.triangleCount ?? 0))
    }

    @Test func aBridgeBesideTheRouteGetsADeckWithParapetsAndPiers() {
        let route = eastRoute()
        let valley: (Double, Double) -> Double? = { east, north in abs(north - 100) < 30 && east > 100 && east < 200 ? 960 : 1000 }
        let bridge = OSMBridge(kind: .secondary, points: [SIMD2(100, 100), SIMD2(200, 100)])
        let result = StreetMesh.build(streets: [], railways: [], heightAt: valley, avoiding: route, bridges: [bridge])
        #expect(result.skipped == 0)
        let ys = result.mesh.positions.map(\.y)
        #expect(!ys.isEmpty)
        // The surface lies at the street lift above the ground at the ends (1000); parapets reach about 0.85 m above it.
        #expect((ys.max() ?? 0) < Float(1000 + StreetMesh.streetLift + 1.0))
        #expect((ys.max() ?? 0) > Float(1000 + StreetMesh.streetLift + 0.7))
        // Piers reach down to the valley floor.
        #expect((ys.min() ?? 1000) < 962)
        // The route's own bridge is left to the road chunks.
        let own = OSMBridge(kind: .secondary, points: [SIMD2(100, 1), SIMD2(200, 1)])
        #expect(StreetMesh.build(streets: [], railways: [], heightAt: valley, avoiding: route, bridges: [own]).mesh.isEmpty)
    }
}

@Suite struct TunnelTests {
    private let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
    private let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 1000, surface: .asphalt)

    private func eastRoute() -> LocalRoute {
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        return LocalRoute(points: (0...8).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }, frame: frame)
    }

    @Test func theParserReadsTunnelsAndOnlyThoseMarkedYes() {
        let json = """
        {"elements":[
          {"type":"way","tags":{"highway":"secondary","tunnel":"yes","layer":"-1"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.001}]},
          {"type":"way","tags":{"highway":"secondary","tunnel":"no"},"geometry":[{"lat":47.001,"lon":12.0},{"lat":47.001,"lon":12.001}]},
          {"type":"way","tags":{"highway":"secondary","tunnel":"culvert"},"geometry":[{"lat":47.002,"lon":12.0},{"lat":47.002,"lon":12.001}]},
          {"type":"way","tags":{"highway":"secondary","bridge":"yes"},"geometry":[{"lat":47.003,"lon":12.0},{"lat":47.003,"lon":12.001}]}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        #expect(data?.tunnels.count == 1)
        #expect(data?.bridges.count == 1)
        #expect(data?.streets.count == 1)                                  // only the plain way is drawn as a street on the ground
    }

    @Test func theLandCoverMapKeepsEachTunnelOnce() {
        var data = OSMData()
        data.tunnels = [OSMTunnel(kind: .secondary, points: [SIMD2(100, 0), SIMD2(200, 0)])]
        var map = LandCoverMap(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300, cell: 10)
        map.paint(data)
        map.paint(data)
        #expect(map.tunnels.count == 1)
    }

    @Test func theRoadHeightInsideATunnelIsTheLineBetweenThePortalsButNeverAboveTheGround() {
        #expect(TunnelMesh.level(share: 0.5, startGround: 1000, endGround: 1100, ground: 2000) == 1050)
        #expect(TunnelMesh.level(share: 0.5, startGround: 1000, endGround: 1000, ground: 980) == 980)
        #expect(TunnelMesh.level(share: 0, startGround: 1000, endGround: 1100, ground: 1000) == 1000)
        #expect(TunnelMesh.level(share: 2, startGround: 1000, endGround: 1100, ground: 2000) == 1100)
    }

    @Test func onlyATunnelThatTheRouteFollowsIsFound() {
        let route = eastRoute()
        let along = OSMTunnel(kind: .secondary, points: [SIMD2(100, 1), SIMD2(300, 1)])
        let across = OSMTunnel(kind: .secondary, points: [SIMD2(200, -30), SIMD2(200, 30)])
        #expect(TunnelMesh.routeIntervals(route: route, tunnels: [along], from: 0, to: 400).count == 1)
        #expect(TunnelMesh.routeIntervals(route: route, tunnels: [across], from: 0, to: 400).isEmpty)
    }

    @Test func theRiderStandsOnTheLevelledRoadOfABridgeAndATunnel() {
        let route = eastRoute()
        var data = OSMData()
        data.tunnels = [OSMTunnel(kind: .secondary, points: [SIMD2(100, 0), SIMD2(200, 0)])]
        data.bridges = [OSMBridge(kind: .secondary, points: [SIMD2(300, 0), SIMD2(350, 0)])]
        var map = LandCoverMap(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300, cell: 10)
        map.paint(data)
        let terrain: (Double, Double) -> Double? = { east, _ in
            if east > 100 && east < 200 { return 1060 }                    // a hill over the tunnel
            if east > 300 && east < 350 { return 960 }                     // a valley under the bridge
            return 1000
        }
        let levels = RoadLevels.make(route: route, landCover: map, from: 0, to: 400, heightAt: terrain)
        #expect(levels.spans.count == 2)
        let inTunnel = levels.resolve(at: 150, ground: 1060)
        #expect(inTunnel.mode == .tunnel && inTunnel.height == 1000)
        let onBridge = levels.resolve(at: 325, ground: 960)
        #expect(onBridge.mode == .bridge && onBridge.height == 1000)
        let outside = levels.resolve(at: 20, ground: 1003)
        #expect(outside.mode == .ground && outside.height == 1003)
        // No spans without a map.
        #expect(RoadLevels.make(route: route, landCover: nil, from: 0, to: 400, heightAt: terrain).spans.isEmpty)
    }

    @Test func theLightFadesOutBeforeATunnelAndStaysDarkInside() {
        let route = eastRoute()
        var data = OSMData()
        data.tunnels = [OSMTunnel(kind: .secondary, points: [SIMD2(100, 0), SIMD2(300, 0)])]
        var map = LandCoverMap(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300, cell: 10)
        map.paint(data)
        let levels = RoadLevels.make(route: route, landCover: map, from: 0, to: 400) { _, _ in 1000 }
        guard let span = levels.spans.first else { Issue.record("no tunnel found"); return }
        let entry = span.range.lowerBound, exit = span.range.upperBound
        #expect(levels.darkness(at: (entry + exit) / 2) == 1)
        #expect(levels.darkness(at: entry) == 1)
        #expect(levels.darkness(at: 20) == 0)
        let approaching = levels.darkness(at: entry - 7)
        #expect(approaching > 0 && approaching < 1)
        #expect(levels.darkness(at: entry - 3) > levels.darkness(at: entry - 10))      // darker the closer it is
        let leaving = levels.darkness(at: exit + 5)                                      // and it brightens again after the far portal
        #expect(leaving > 0 && leaving < 1)
        #expect(levels.darkness(at: exit + RoadLevels.fade + 1) == 0)
    }

    @Test func theRoadRunsThroughTheHillInATunnelWithWallsARoofAndPortals() {
        let route = eastRoute()
        var data = OSMData()
        data.tunnels = [OSMTunnel(kind: .secondary, points: [SIMD2(100, 0), SIMD2(300, 0)])]
        var map = LandCoverMap(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300, cell: 10)
        map.paint(data)
        let hill: (Double, Double) -> Double? = { east, _ in east > 100 && east < 300 ? 1060 : 1000 }
        let without = SceneryChunk.build(route: route, from: 0, to: 400, params: params, heightAt: hill)
        let with = SceneryChunk.build(route: route, from: 0, to: 400, params: params, landCover: map, heightAt: hill)
        let over = without?.road.positions.filter { $0.x > 120 && $0.x < 280 }.map(\.y) ?? []
        let through = with?.road.positions.filter { $0.x > 120 && $0.x < 280 }.map(\.y) ?? []
        #expect(!over.isEmpty && !through.isEmpty)
        #expect(over.allSatisfy { $0 > 50 })                               // without the map the road climbs over the hill
        #expect(through.allSatisfy { abs($0 - 0.45) < 0.05 })              // with it the road stays level, 60 m under the top
        let roof = ObjectPalette.uv(ObjectPalette.Index.tunnelRoof)
        let roofParts = with?.objects.uvs.filter { $0 == roof }.count ?? 0
        let roofPartsWithout = without?.objects.uvs.filter { $0 == roof }.count ?? 0
        #expect(roofParts > 0)
        #expect(roofPartsWithout == 0)
        let concrete = ObjectPalette.uv(ObjectPalette.Index.wallConcrete)
        let portalParts = with?.objects.uvs.filter { $0 == concrete }.count ?? 0
        #expect(portalParts >= 2 * 3 * 30)                                  // three blocks (30 vertices each) at each of the two portals
        let roofHeights: [Float] = zip(with?.objects.positions ?? [], with?.objects.uvs ?? []).filter { $0.1 == roof }.map { $0.0.y }
        let roofTop = roofHeights.max() ?? 0
        #expect(abs(roofTop - (0.45 + TunnelMesh.clearHeight + TunnelMesh.thickness)) < 0.05)   // the roof is 5.2 m above the road, 0.8 m thick
    }
}

@Suite struct SidewalkTests {
    private let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
    private let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 1000, surface: .asphalt)

    private func eastRoute() -> LocalRoute {
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        return LocalRoute(points: (0...8).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }, frame: frame)
    }

    @Test func theTagsSayWhichSidesHaveAPavement() {
        #expect(SidewalkSides.parse(["sidewalk": "both"]) == SidewalkSides(left: true, right: true))
        #expect(SidewalkSides.parse(["sidewalk": "yes"]) == SidewalkSides(left: true, right: true))
        #expect(SidewalkSides.parse(["sidewalk": "left"]) == SidewalkSides(left: true, right: false))
        #expect(SidewalkSides.parse(["sidewalk": "right"]) == SidewalkSides(left: false, right: true))
        #expect(SidewalkSides.parse(["sidewalk:left": "yes"]) == SidewalkSides(left: true, right: false))
        #expect(SidewalkSides.parse(["sidewalk:both": "yes"]) == SidewalkSides(left: true, right: true))
        #expect(!SidewalkSides.parse(["sidewalk": "separate"]).any)
        #expect(!SidewalkSides.parse(["sidewalk": "no"]).any)
        #expect(!SidewalkSides.parse([:]).any)
    }

    @Test func theParserKeepsThePavementsOfStreetsButNotOfMotorways() {
        let json = """
        {"elements":[
          {"type":"way","tags":{"highway":"secondary","sidewalk":"left"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.001}]},
          {"type":"way","tags":{"highway":"motorway","sidewalk":"both"},"geometry":[{"lat":47.001,"lon":12.0},{"lat":47.001,"lon":12.001}]},
          {"type":"way","tags":{"highway":"residential"},"geometry":[{"lat":47.002,"lon":12.0},{"lat":47.002,"lon":12.001}]}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        let sides: [SidewalkSides] = data?.streets.map { $0.sidewalks } ?? []
        #expect(sides == [SidewalkSides(left: true, right: false), SidewalkSides.none, SidewalkSides.none])
        var map = LandCoverMap(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300, cell: 10)
        map.paint(data ?? OSMData())
        map.paint(data ?? OSMData())
        #expect(map.sidewalkStreets.count == 1)                            // only the street with a pavement, once
    }

    @Test func theSideIsSeenFromTheDirectionOfTheRoute() {
        let leftOnly = SidewalkSides(left: true, right: false)
        let along = OSMStreet(kind: .secondary, points: [SIMD2(0, 1), SIMD2(400, 1)], sidewalks: leftOnly)
        let back = OSMStreet(kind: .secondary, points: [SIMD2(400, 1), SIMD2(0, 1)], sidewalks: leftOnly)
        let across = OSMStreet(kind: .secondary, points: [SIMD2(100, -50), SIMD2(100, 50)], sidewalks: leftOnly)
        let east = SIMD2<Double>(1, 0)
        #expect(SidewalkMesh.sides(at: SIMD2(100, 0), direction: east, streets: [along]) == leftOnly)
        #expect(SidewalkMesh.sides(at: SIMD2(100, 0), direction: east, streets: [back]) == SidewalkSides(left: false, right: true))
        #expect(!SidewalkMesh.sides(at: SIMD2(100, 0), direction: east, streets: [across]).any)
        #expect(!SidewalkMesh.sides(at: SIMD2(100, 30), direction: east, streets: [along]).any)   // too far from the street
    }

    @Test func theRoadGetsAPavementOnTheSidesTheStreetHas() {
        let route = eastRoute()
        func footpathVertices(_ sides: SidewalkSides?) -> [SIMD3<Float>] {
            var map = LandCoverMap(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300, cell: 10)
            if let sides {
                var data = OSMData()
                data.streets = [OSMStreet(kind: .secondary, points: [SIMD2(-10, 0), SIMD2(410, 0)], sidewalks: sides)]
                map.paint(data)
            }
            let built = SceneryChunk.build(route: route, from: 0, to: 400, params: params, landCover: map) { _, _ in 1000 }
            let footpath = ObjectPalette.uv(ObjectPalette.Index.footpath)
            return zip(built?.objects.positions ?? [], built?.objects.uvs ?? []).filter { $0.1 == footpath }.map { $0.0 }
        }
        #expect(footpathVertices(nil).isEmpty)
        #expect(footpathVertices(SidewalkSides.none).isEmpty)
        let left = footpathVertices(SidewalkSides(left: true, right: false))
        #expect(!left.isEmpty)
        #expect(left.allSatisfy { $0.z < 0 })                              // north is the left of an eastward ride (z = -north)
        let right = footpathVertices(SidewalkSides(left: false, right: true))
        #expect(!right.isEmpty && right.allSatisfy { $0.z > 0 })
        let both = footpathVertices(SidewalkSides(left: true, right: true))
        #expect(both.count == left.count + right.count)
        // Raised by the kerb above the road's edge.
        #expect(abs((left.map { $0.y }.max() ?? 0) - (0.45 + SidewalkMesh.kerb)) < 0.05)
    }
}

@Suite struct KilometreSignTests {
    private func normal(_ mesh: MeshData, _ triangle: Int) -> SIMD3<Float> {
        let a = mesh.positions[Int(mesh.indices[triangle * 3])], b = mesh.positions[Int(mesh.indices[triangle * 3 + 1])]
        let c = mesh.positions[Int(mesh.indices[triangle * 3 + 2])]
        return simd_normalize(simd_cross(b - a, c - a))
    }

    @Test func theDigitsOfAKilometreNumber() {
        #expect(KilometreSign.digits(of: 7) == [7])
        #expect(KilometreSign.digits(of: 120) == [1, 2, 0])
        #expect(KilometreSign.digits(of: 1042) == [0, 4, 2])
    }

    @Test func aSignHasPostsABoardAFrameKmAndOneQuadPerLitSegment() {
        // An 8 lights all 7 segments, a 1 only two; a quad is two triangles.
        var eight = MeshData()
        KilometreSign.build(into: &eight, base: .zero, facing: SIMD2(0, 1), number: 8)
        #expect(eight.triangleCount == KilometreSign.fixedTriangles + 14)
        var one = MeshData()
        KilometreSign.build(into: &one, base: .zero, facing: SIMD2(0, 1), number: 1)
        #expect(one.triangleCount == KilometreSign.fixedTriangles + 4)
        // It is big: 2.4 m wide, over 3 m high, and its depth stays small.
        #expect(eight.positions.allSatisfy { abs($0.x) <= 1.21 && abs($0.z) < 0.2 && $0.y >= 0 && $0.y <= 3.101 })
        #expect((eight.positions.map { $0.y }.max() ?? 0) > 3.0)
        #expect((eight.positions.map { abs($0.x) }.max() ?? 0) > 1.19)
    }

    @Test func theNumberFacesTheRiderAndIsNotMirrored() {
        // The board looks towards +z (the rider stands at +z and looks along -z); his right is +x.
        var mesh = MeshData()
        KilometreSign.build(into: &mesh, base: .zero, facing: SIMD2(0, 1), number: 1)
        for triangle in KilometreSign.fixedTriangles..<mesh.triangleCount {
            #expect(normal(mesh, triangle).z > 0.99)
            for corner in 0..<3 { #expect(mesh.positions[Int(mesh.indices[triangle * 3 + corner])].x > 0) }   // a 1 is drawn on the right of its cell
        }
        // The number is tall (0.7 m) and sits above the "km".
        let heights = (KilometreSign.fixedTriangles..<mesh.triangleCount).flatMap { t in (0..<3).map { mesh.positions[Int(mesh.indices[t * 3 + $0])].y } }
        #expect(abs((heights.max() ?? 0) - (1.6 + 0.6 + 0.7)) < 0.01)
        #expect(abs((heights.min() ?? 0) - (1.6 + 0.6)) < 0.01)
    }

    @Test func aTurnedSignKeepsItsFaceInOnePlane() {
        var mesh = MeshData()
        let facing = simd_normalize(SIMD2<Float>(1, 1))
        KilometreSign.build(into: &mesh, base: SIMD3(10, 5, -3), facing: facing, number: 125)
        let forward = SIMD3<Float>(facing.x, 0, facing.y)
        // After the posts and the board (30 triangles) everything lies 4 mm in front of the board.
        for triangle in 30..<mesh.triangleCount {
            for corner in 0..<3 {
                let p = mesh.positions[Int(mesh.indices[triangle * 3 + corner])] - SIMD3(10, 5, -3)
                #expect(abs(simd_dot(p, forward) - (KilometreSign.boardHalfDepth + 0.004)) < 1e-4)
            }
        }
    }
}

@Suite struct LongLakeOutlineTests {
    /// A lake of 1000 m x 1000 m with a bay (a notch 200 m wide and 600 m deep) cut into the top, every edge cut into 5 m pieces (more than 300 points).
    private func lakeWithABay() -> OSMPolygon {
        let corners: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(1000, 0), SIMD2(1000, 1000), SIMD2(600, 1000), SIMD2(600, 400), SIMD2(400, 400),
                                        SIMD2(400, 1000), SIMD2(0, 1000)]
        var ring: [SIMD2<Double>] = []
        for i in 0..<corners.count {
            let a = corners[i], b = corners[(i + 1) % corners.count]
            let pieces = max(Int((simd_distance(a, b) / 5).rounded(.up)), 1)
            for k in 0..<pieces { ring.append(a + (b - a) * (Double(k) / Double(pieces))) }
        }
        ring.append(ring[0])
        return OSMPolygon(landClass: .water, ring: ring)
    }

    private func area(_ mesh: MeshData) -> Double {
        var sum = 0.0
        for t in 0..<mesh.triangleCount {
            let a = mesh.positions[Int(mesh.indices[t * 3])], b = mesh.positions[Int(mesh.indices[t * 3 + 1])], c = mesh.positions[Int(mesh.indices[t * 3 + 2])]
            sum += Double(abs((b.x - a.x) * (c.z - a.z) - (b.z - a.z) * (c.x - a.x))) / 2
        }
        return sum
    }

    @Test func aLongOutlineKeepsItsBayInsteadOfCuttingAcrossIt() {
        var data = OSMData()
        let lake = lakeWithABay()
        #expect(lake.ring.count > 300)
        data.polygons = [lake]
        let result = WaterMesh.build(data) { _, _ in 439 }
        #expect(result.skipped == 0)
        // 1,000,000 m2 minus the bay (200 x 600 = 120,000 m2), within the 3 m steps of the rows.
        #expect(abs(area(result.mesh) - 880_000) < 12_000)
        // Nothing in the bay.
        for i in 0..<result.mesh.positions.count {
            let p = result.mesh.positions[i]
            #expect(!(p.x > 401 && p.x < 599 && -p.z > 402))
        }
        #expect(result.mesh.positions.allSatisfy { abs($0.y - 439.25) < 0.01 })
    }

    @Test func aLongOutlineIsBuiltOnlyInsideTheClipBox() {
        var data = OSMData()
        data.polygons = [lakeWithABay()]
        let result = WaterMesh.build(data, clip: (minEast: 100, minNorth: 0, maxEast: 300, maxNorth: 200)) { _, _ in 439 }
        #expect(abs(area(result.mesh) - 200 * 200) < 800)
        #expect(result.mesh.positions.allSatisfy { $0.x >= 99.9 && $0.x <= 300.1 && -$0.z >= -0.1 && -$0.z <= 200.1 })
    }

    @Test func anIslandStaysOutOfALongOutline() {
        var data = OSMData()
        var lake = lakeWithABay()
        lake.holes = [[SIMD2(100, 100), SIMD2(200, 100), SIMD2(200, 200), SIMD2(100, 200), SIMD2(100, 100)]]
        data.polygons = [lake]
        let result = WaterMesh.build(data) { _, _ in 439 }
        #expect(abs(area(result.mesh) - (880_000 - 10_000)) < 12_000)
    }
}

@Suite struct LiveSlopedWaterTests {
    @Test func aWaterAreaOnASlopeFollowsTheTerrain() {
        // A river bank 1.5 km long on ground that falls 0.2 m per metre: a flat level would float 300 m over the valley.
        var data = OSMData()
        data.polygons = [OSMPolygon(landClass: .water, ring: [SIMD2(0, 0), SIMD2(1500, 0), SIMD2(1500, 40), SIMD2(0, 40), SIMD2(0, 0)])]
        let result = WaterMesh.build(data) { east, _ in 1000 - east * 0.2 }
        #expect(result.skipped == 0)
        #expect(result.mesh.triangleCount == 2)          // (one plane)
        for position in result.mesh.positions {
            let ground = 1000 - Double(position.x) * 0.2
            #expect(abs(Double(position.y) - (ground + 0.35)) < 0.01)
        }
        for normal in result.mesh.normals { #expect(normal.y > 0.9) }
    }

    @Test func aLakeWithAFlatShoreStaysOneLevel() {
        var data = OSMData()
        data.polygons = [OSMPolygon(landClass: .water, ring: [SIMD2(0, 0), SIMD2(300, 0), SIMD2(300, 200), SIMD2(0, 200), SIMD2(0, 0)])]
        let result = WaterMesh.build(data) { east, _ in 600 + (east.truncatingRemainder(dividingBy: 2)) * 0.5 }   // 0.5 m of noise
        #expect(result.mesh.triangleCount == 2)
        #expect(result.mesh.positions.allSatisfy { abs($0.y - 600.25) < 0.01 })
    }

    @Test func aLakeWithSteepBanksIsFlatWhenTheTerrainInsideIsFlat() {
        // The outline's corners lie on the banks (570 to 630 m), the water in the middle is flat at 600 m: one level, not a sheet draped
        // over the slopes (seen on the Gaisberg lakes as pale surfaces climbing the hills).
        var data = OSMData()
        data.polygons = [OSMPolygon(landClass: .water, ring: [SIMD2(0, 0), SIMD2(1000, 0), SIMD2(1000, 600), SIMD2(0, 600), SIMD2(0, 0)])]
        let result = WaterMesh.build(data) { east, north in
            (east > 100 && east < 900 && north > 50 && north < 550) ? 600 : 600 + 30 * (north - 300) / 300
        }
        #expect(result.skipped == 0)
        #expect(result.mesh.triangleCount == 2)
        #expect(result.mesh.positions.allSatisfy { abs($0.y - 600.25) < 0.01 })
    }

    @Test func aSlopeInsideTheOutlineStillMakesItASheetOnTheTerrain() {
        var data = OSMData()
        data.polygons = [OSMPolygon(landClass: .water, ring: [SIMD2(0, 0), SIMD2(1000, 0), SIMD2(1000, 600), SIMD2(0, 600), SIMD2(0, 0)])]
        let result = WaterMesh.build(data) { east, north in 600 + east * 0.1 + north * 0.05 }
        // (All of it in one plane: no more triangles than the outline needs.)
        #expect(result.mesh.triangleCount == 2)
        #expect(result.mesh.positions.allSatisfy { abs(Double($0.y) - (600.35 + Double($0.x) * 0.1 - Double($0.z) * 0.05)) < 0.001 })
        #expect(WaterMesh.interiorLevel([SIMD2(0, 0), SIMD2(1000, 0), SIMD2(1000, 600), SIMD2(0, 600)]) { e, n in 600 + e * 0.1 + n * 0.05 } == nil)
        #expect(WaterMesh.interiorLevel([SIMD2(0, 0), SIMD2(1000, 0), SIMD2(1000, 600), SIMD2(0, 600)]) { _, _ in 640 } == 640)
        #expect(WaterMesh.interiorLevel([SIMD2(0, 0), SIMD2(1000, 0), SIMD2(1000, 600), SIMD2(0, 600)]) { _, _ in nil } == nil)
    }

    @Test func aSheetOfWaterHasFewTrianglesWhereItIsLevelAndLiesOnTheGroundEverywhere() {
        // A river that falls slowly, with a step in the middle and a bump: small triangles there, large ones elsewhere.
        func ground(_ e: Double, _ n: Double) -> Double { 500 - e * 0.004 - 3 / (1 + exp(-(e - 1000) / 40)) + 0.8 * exp(-((e - 300) * (e - 300) + (n - 50) * (n - 50)) / 1500) }
        var data = OSMData()
        data.polygons = [OSMPolygon(landClass: .water, ring: [SIMD2(0, 0), SIMD2(2000, 0), SIMD2(2000, 100), SIMD2(0, 100), SIMD2(0, 0)])]
        let mesh = WaterMesh.build(data, heightAt: ground).mesh
        // (Rough ground everywhere: nothing can be put together, all the small triangles are there.)
        let all = WaterMesh.build(data) { e, n in ground(e, n) + 0.5 * sin(e * 1.7 + n * 2.3) }.mesh.triangleCount
        #expect(all > 1000 && mesh.triangleCount < all / 2, "\(mesh.triangleCount) of \(all)")
        var area: Float = 0, worst = 0.0
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let (a, b, c) = (mesh.positions[Int(mesh.indices[t])], mesh.positions[Int(mesh.indices[t + 1])], mesh.positions[Int(mesh.indices[t + 2])])
            area += abs((b.x - a.x) * (c.z - a.z) - (c.x - a.x) * (b.z - a.z)) / 2
            for i in 0...6 { for j in 0...(6 - i) {
                let p = a + (b - a) * (Float(i) / 6) + (c - a) * (Float(j) / 6)
                // (3 cm of its own, and what the smallest triangles of 25 m cannot follow.)
                worst = max(worst, abs(Double(p.y) - 0.35 - ground(Double(p.x), Double(-p.z))))
            } }
        }
        #expect(worst < 0.03 + 0.12)
        #expect(abs(area - 200_000) < 200)          // (no holes and nothing twice)
        // No joint between a large triangle and small ones: no corner lies in the middle of an edge.
        let corners = Set(mesh.positions.map { SIMD2($0.x, $0.z) })
        let open = mesh.indices.indices.filter { n in
            let a = mesh.positions[Int(mesh.indices[n])], b = mesh.positions[Int(mesh.indices[n % 3 == 2 ? n - 2 : n + 1])]
            return corners.contains(SIMD2(a.x + b.x, a.z + b.z) / 2)
        }
        #expect(open.isEmpty)
    }

    @Test func waterDoesNotLieOnAHillside() {
        // An outline that reaches up a slope of 0.8 m per metre (39 degrees): nothing is drawn there (a pale sheet over the hill, seen on
        // the first kilometre of the Grossglockner road), and the left out triangles are counted.
        var data = OSMData()
        data.polygons = [OSMPolygon(landClass: .water, ring: [SIMD2(0, 0), SIMD2(400, 0), SIMD2(400, 300), SIMD2(0, 300), SIMD2(0, 0)])]
        let steep = WaterMesh.build(data) { east, _ in 1000 + east * 0.8 }
        #expect(steep.mesh.isEmpty)
        #expect(steep.steepLeftOut > 0)
        // The same outline on gentle ground (0.1) is a sheet on the terrain as before.
        let gentle = WaterMesh.build(data) { east, _ in 1000 + east * 0.1 }
        #expect(!gentle.mesh.isEmpty)
        #expect(gentle.steepLeftOut == 0)
    }

    @Test func aShoreAtOneHeightAroundAHillIsNoLake() {
        // The outline lies at 100 m all around, but a hill of 150 m stands inside: not one flat level, and the steep part has no water.
        var data = OSMData()
        data.polygons = [OSMPolygon(landClass: .water, ring: [SIMD2(-200, -200), SIMD2(200, -200), SIMD2(200, 200), SIMD2(-200, 200), SIMD2(-200, -200)])]
        let result = WaterMesh.build(data) { east, north in 100 + 150 * max(0, 1 - (east * east + north * north).squareRoot() / 150) }
        #expect(!result.mesh.positions.contains { abs($0.y - 100.25) < 0.01 })
        #expect(result.steepLeftOut > 0)
        // Nothing of it stands on the hill.
        #expect(!result.mesh.positions.contains { $0.y > 150 })
    }

    @Test func missingHeightsLeaveTheDrapedAreaOutAndCountIt() {
        var data = OSMData()
        data.polygons = [OSMPolygon(landClass: .water, ring: [SIMD2(0, 0), SIMD2(1500, 0), SIMD2(1500, 40), SIMD2(0, 40), SIMD2(0, 0)])]
        let result = WaterMesh.build(data) { east, _ in (east > 1000 && east < 1400) ? nil : 1000 - east * 0.2 }
        #expect(result.skipped == 1)
        #expect(!result.mesh.isEmpty)
    }
}

@Suite struct LiveRoadSurfaceTests {
    private let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))

    private func eastRoute() -> LocalRoute {
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        return LocalRoute(points: (0...8).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }, frame: frame)
    }

    @Test func surfaceTagsMapToTheTwoKinds() {
        #expect(OverpassParser.roadSurface(for: "asphalt") == .asphalt)
        #expect(OverpassParser.roadSurface(for: "cobblestone") == .asphalt)
        #expect(OverpassParser.roadSurface(for: "gravel") == .gravel)
        #expect(OverpassParser.roadSurface(for: "compacted") == .gravel)
        #expect(OverpassParser.roadSurface(for: "dirt") == .gravel)
        #expect(OverpassParser.roadSurface(for: "something") == nil)
    }

    @Test func theParserKeepsRoadsWithASurface() {
        let json = """
        {"elements":[
          {"type":"way","tags":{"highway":"track","surface":"gravel"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.001}]},
          {"type":"way","tags":{"highway":"track"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.001}]},
          {"type":"way","tags":{"highway":"service","surface":"unknownstuff"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.001}]}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        #expect(data?.roads.count == 1)
        // As a way for the route all three count.
        #expect(data?.rideWays.map(\.surface) == [.track, .track, nil])
        #expect(data?.roads.first?.surface == .gravel)
        #expect(OverpassQuery.query(south: 1, west: 2, north: 3, east: 4).contains("\"highway\"][\"surface\""))
    }

    private func follow(_ ways: [RideWay], penalty: Double = 1.5, forest: Bool = false) -> RouteSurfaces {
        let samples = RideWayMatcher.samples(route: eastRoute(), indices: 0..<80, ways: ways, pathPenalty: penalty) { _ in forest ? .forest : .unknown }
        return RouteSurfaces(samples: samples, fallback: .asphalt)
    }

    @Test func theRouteTakesTheSurfaceOfTheRoadItFollows() {
        let gravel = RideWay(surface: .gravel, isPath: false, points: [SIMD2(-10, 3), SIMD2(410, 3)])
        let far = RideWay(surface: .rocky, isPath: true, points: [SIMD2(-10, 300), SIMD2(410, 300)])
        let across = RideWay(surface: .rocky, isPath: true, points: [SIMD2(200, -100), SIMD2(200, 100)])
        #expect(follow([far, gravel, across]).runs == [.init(start: 0, end: 400, surface: .gravel, width: 4.5)])
        #expect(follow([far, across]).runs.isEmpty)
        #expect(follow([]).surface(at: 100) == .asphalt)
        // The nearer road wins where two lie close together.
        let paved = RideWay(surface: .asphalt, isPath: false, points: [SIMD2(-10, 1), SIMD2(410, 1)])
        #expect(follow([gravel, paved]).surface(at: 100) == .asphalt)
        // A road without a mapped surface takes the fallback and still wins against the cycleway beside it, for cyclists also when the
        // route lies between them; on the cycleway itself the cycleway counts.
        let bare = RideWay(surface: nil, isPath: false, points: [SIMD2(-10, 2), SIMD2(410, 2)])
        let beside = RideWay(surface: .pavedPath, isPath: true, points: [SIMD2(-10, -1), SIMD2(410, -1)])
        #expect(follow([bare, beside], penalty: 4).surface(at: 100) == .asphalt)
        let distant = RideWay(surface: nil, isPath: false, points: [SIMD2(-10, 6), SIMD2(410, 6)])
        #expect(follow([distant, beside], penalty: 4).surface(at: 100) == .pavedPath)
    }

    @Test func pathsAreReadFromMoreThanTheSurfaceTag() {
        func look(_ tags: [String: String]) -> RoadSurface? { RideWay.make(tags: tags, points: [SIMD2(0, 0), SIMD2(10, 0)])?.surface }
        #expect(look(["highway": "track", "tracktype": "grade4"]) == .track)
        #expect(look(["highway": "track", "tracktype": "grade1"]) == .pavedPath)
        #expect(look(["highway": "track", "surface": "asphalt"]) == .pavedPath)
        #expect(look(["highway": "path"]) == .trail)
        #expect(look(["highway": "path", "sac_scale": "hiking"]) == .trail)
        #expect(look(["highway": "path", "sac_scale": "mountain_hiking"]) == .rocky)
        #expect(look(["highway": "path", "sac_scale": "mountain_hiking", "surface": "dirt"]) == .trail)
        #expect(look(["highway": "path", "surface": "rock"]) == .rocky)
        #expect(look(["highway": "path", "surface": "fine_gravel"]) == .gravelPath)
        #expect(look(["highway": "footway", "surface": "wood"]) == .boardwalk)
        #expect(look(["highway": "cycleway"]) == .pavedPath)
        // Roads stay roads.
        #expect(look(["highway": "tertiary", "surface": "asphalt"]) == .asphalt)
        #expect(look(["highway": "unclassified", "surface": "dirt"]) == .gravel)
        #expect(look(["highway": "tertiary"]) == nil)
        #expect(RideWay.make(tags: ["highway": "tertiary"], points: [SIMD2(0, 0), SIMD2(10, 0)])?.isPath == false)
        #expect(RideWay.make(tags: ["highway": "steps"], points: [SIMD2(0, 0), SIMD2(10, 0)]) == nil)
        #expect(RideWay.make(tags: ["highway": "path", "width": "0.5 m"], points: [SIMD2(0, 0), SIMD2(10, 0)])?.width == 0.8)
    }

    @Test func anEarthPathInAForestIsForestFloor() {
        let path = RideWay(surface: .trail, isPath: true, points: [SIMD2(-10, 0), SIMD2(410, 0)])
        #expect(follow([path], forest: true).surface(at: 100) == .forestTrail)
        #expect(follow([path]).surface(at: 100) == .trail)
        let rocky = RideWay(surface: .rocky, isPath: true, points: [SIMD2(-10, 0), SIMD2(410, 0)])
        #expect(follow([rocky], forest: true).surface(at: 100) == .rocky)
    }

    @Test func shortRunsAndGapsAreSwallowed() {
        typealias Sample = RouteSurfaces.Sample
        let road = Sample(surface: .asphalt, isPath: false), trail = Sample(surface: .trail, isPath: true, width: 1)
        func runs(_ parts: [(Sample?, Int)]) -> [RouteSurfaces.Run] {
            RouteSurfaces(samples: parts.flatMap { Array(repeating: $0.0, count: $0.1) }, fallback: .asphalt).runs
        }
        // 20 m of a crossing road, 50 m that match nothing.
        let one = runs([(trail, 30), (road, 4), (trail, 30), (nil, 10), (trail, 30)])
        #expect(one == [.init(start: 0, end: 520, surface: .trail, width: 1)])
        #expect(runs([(road, 40), (trail, 40)]).map(\.surface) == [.asphalt, .trail])
        // A long gap stays open (the fallback counts there).
        let open = runs([(trail, 40), (nil, 60), (trail, 40)])
        #expect(open.count == 2 && open[0].end == 200 && open[1].start == 500)
        #expect(runs([(nil, 50)]).isEmpty)
    }

    private var mixed: RouteSurfaces {
        RouteSurfaces(fallback: .asphalt, runs: [.init(start: 0, end: 200, surface: .asphalt, width: 6), .init(start: 200, end: 400, surface: .rocky, width: 1.4)])
    }

    @Test func aPathLiesCloseToTheGround() {
        let way = mixed
        #expect(way.cut(at: 100) == 0.8 && way.cut(at: 199) == 0.8)
        #expect(abs(way.lift(at: 100) - Double(SceneryChunk.roadLift)) < 1e-6)
        #expect(way.cut(at: 300) < 0.2 && way.lift(at: 300) < 0.25)
        #expect(way.width(at: 100) == 6 && way.width(at: 300) == 1.4)
        // Everything goes over smoothly.
        var d = 180.0
        while d < 260 {
            #expect(abs(way.lift(at: d + 1) - way.lift(at: d)) < 0.025)
            // Not in steps: they would shake the camera.
            #expect(abs(way.lift(at: d + 0.05) - way.lift(at: d)) < 0.002)
            #expect(abs(way.width(at: d + 1) - way.width(at: d)) < 0.8)
            d += 1
        }
        // Up to the ends of the course, across a change from one path to another, and where the fallback is the path.
        #expect(way.pathShare(at: 400) == 1 && way.pathShare(at: 1000) == 1)
        let two = RouteSurfaces(fallback: .trail, runs: [.init(start: 0, end: 100, surface: .rocky, width: 1), .init(start: 100, end: 200, surface: .track, width: 3),
                                                         .init(start: 300, end: 400, surface: .asphalt, width: 6)])
        #expect(two.pathShare(at: 0) == 1 && two.pathShare(at: 100) == 1 && two.pathShare(at: 205) == 1)
        #expect(two.pathShare(at: 295) < 0.2 && two.pathShare(at: 350) == 0)
        let route = eastRoute()
        #expect(abs(way.trench(route: route, east: 100, north: 2) - 0.8) < 1e-9)
        #expect(way.trench(route: route, east: 300, north: 2) < 0.2)
        #expect(way.trench(route: route, east: 300, north: 30) == 0)
        // Without paths nothing changes.
        #expect(RouteSurfaces(fallback: .asphalt).trench(route: route, east: 100, north: 15) == SceneryRules.roadTrench(distance: route.distanceToRoute(east: 100, north: 15)))
        let changes = way.changes(from: RouteSurfaces(fallback: .asphalt), length: 400)
        #expect(changes.count == 1 && changes[0].lowerBound >= 200)
        #expect(!way.differs(from: RouteSurfaces(fallback: .asphalt), from: 0, to: 150))
        #expect(way.differs(from: RouteSurfaces(fallback: .asphalt), from: 100, to: 300))
    }

    @Test func aChunkHasOneMeshPerSurfaceAndFitsItsNeighbour() throws {
        let route = eastRoute()
        let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 0, surface: .asphalt, surfaces: mixed)
        let a = try #require(SceneryChunk.build(route: route, from: 0, to: 250, params: params) { _, _ in 500 })
        let b = try #require(SceneryChunk.build(route: route, from: 250, to: 500, params: params) { _, _ in 500 })
        #expect(a.roads.map(\.surface) == [.asphalt, .rocky])
        #expect(b.roads.map(\.surface) == [.rocky])
        // The path ends 0.04 m under the raw ground at its sides (the terrain there is 0.12 m lower), its middle 0.12 m above.
        let heights = b.road.positions.map(\.y)
        #expect(abs((heights.max() ?? 0) - 500.12) < 0.01 && abs((heights.min() ?? 0) - 499.96) < 0.01)
        // Where the chunks meet both have the same cross-section.
        func section(_ mesh: MeshData, _ x: Float) -> [SIMD3<Float>] { mesh.positions.filter { abs($0.x - x) < 0.2 }.sorted { $0.z < $1.z } }
        let x = b.road.positions.map(\.x).min() ?? 0
        let left = section(a.road, x), right = section(b.road, x)
        #expect(!left.isEmpty && left.first == right.first && left.last == right.last)
    }

    @Test func aPathHasNoRailsPostsOrPavements() throws {
        let route = eastRoute()
        func build(_ surface: RoadSurface, _ height: @escaping (Double, Double) -> Double) throws -> SceneryChunkData {
            try #require(SceneryChunk.build(route: route, from: 0, to: 250, params: SceneryParams(season: .summer, latitude: 47, baseHeight: 0, surface: surface), heightAt: height))
        }
        let slope: (Double, Double) -> Double = { _, north in 500 - max(0, -north - 3) * 1.2 }
        #expect(try !build(.asphalt, slope).rails.isEmpty)
        #expect(try build(.rocky, slope).rails.isEmpty)
        // Of the roadside posts (white, 0.75 m) none is left; the marks of the path are smaller.
        func whitePosts(_ mesh: MeshData) -> Int {
            let white = ObjectPalette.uv(ObjectPalette.Index.postWhite)
            return mesh.positions.indices.filter { simd_length(mesh.uvs[$0] - white) < 1e-5 && abs(mesh.positions[$0].z) < 5 }.count
        }
        #expect(whitePosts(try build(.asphalt) { _, _ in 500 }.objects) > 5 * max(whitePosts(try build(.rocky) { _, _ in 500 }.objects), 1))
    }

    @Test func naturalPathsHaveRaggedEdgesAndRepeat() {
        for surface in RoadSurface.allCases {
            let pixels = RoadTextureBaker.bake(surface: surface, width: 64, height: 128)
            let alphas = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
            #expect(alphas.contains(0) == surface.isNatural)
            // The middle is always solid.
            #expect((0..<128).allSatisfy { alphas[$0 * 64 + 32] == 255 })
        }
        // The edge at the end of the texture meets the one at its start.
        let trail = RoadTextureBaker.bake(surface: .trail)
        func edge(_ row: Int) -> Int { (0..<128).first { trail[(row * 128 + $0) * 4 + 3] > 127 } ?? 0 }
        #expect(abs(edge(0) - edge(255)) <= 3)
        #expect(RoadTextureBaker.bake(surface: .trail, snowy: true) != trail)
        #expect(RoadTextureBaker.bake(surface: .asphalt, snowy: true) == RoadTextureBaker.bake(surface: .asphalt))
    }

    @Test func aStreetRunsOnAcrossAPath() {
        let route = eastRoute()
        let street = OSMStreet(kind: .minor, surface: .asphalt, points: [SIMD2(200, -60), SIMD2(200, 60)])
        func gap(_ surface: RoadSurface) -> Bool {
            let mesh = StreetMesh.build(streets: [street], railways: [], heightAt: { _, _ in 500 }, avoiding: route, surfaces: RouteSurfaces(fallback: surface)).mesh
            // Without a patch or a gap the street is a plain ribbon: 5.5 m wide everywhere.
            return mesh.positions.contains { abs($0.x - 200) > 2.9 }
        }
        #expect(gap(.asphalt))
        #expect(!gap(.trail))
    }

    @Test func aChunkRemembersItsSurface() {
        let route = eastRoute()
        let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 0, surface: .gravel)
        let chunk = SceneryChunk.build(route: route, from: 0, to: 100, params: params) { _, _ in 500 }
        #expect(chunk?.surface == .gravel)
    }
}


@Suite("Live view: buildings")
struct LiveBuildingTests {
    private func rectangle(x: Double, y: Double, width: Double, depth: Double) -> [SIMD2<Double>] {
        [SIMD2(x, y), SIMD2(x + width, y), SIMD2(x + width, y + depth), SIMD2(x, y + depth), SIMD2(x, y)]
    }

    private func maxY(_ mesh: MeshData) -> Float { mesh.positions.map { $0.y }.max() ?? 0 }
    private func minY(_ mesh: MeshData) -> Float { mesh.positions.map { $0.y }.min() ?? 0 }

    @Test func buildingsAreAskedForOnlyAlongTheRouteWhenACorridorIsGiven() {
        let corridor = [GeoPoint(latitude: 47.1, longitude: 12.8), GeoPoint(latitude: 47.2, longitude: 12.9)]
        let query = OverpassQuery.query(south: 1, west: 2, north: 3, east: 4, corridor: corridor, buildingRadius: 250)
        #expect(query.contains("way[\"building\"](around:250,47.10000,12.80000,47.20000,12.90000)"))
        #expect(!query.contains("way[\"building\"](1.00000"))
        #expect(query.contains("way[\"waterway\"~"))                       // everything else is still asked for the whole box
        let light = OverpassQuery.query(south: 1, west: 2, north: 3, east: 4, corridor: corridor, withBuildings: false)
        #expect(!light.contains("building"))
        #expect(light.contains("relation[\"natural\""))
    }

    @Test func theCorridorFollowsTheWindowOfTheRoute() {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
        let route = LocalRoute(points: (0...90).map { GeoPoint(latitude: 47 + Double($0) * 100 / 111_195, longitude: 12) }, frame: frame)
        let first = OSMWindows.corridor(route: route, index: 0, frame: frame)
        #expect(first.count == 28)                                       // 4 km every 150 m, both ends included
        #expect(abs(first.first!.latitude - 47) < 1e-6)
        #expect(abs(first.last!.latitude - (47 + 4000 / 111_195)) < 1e-4)
        let last = OSMWindows.corridor(route: route, index: 2, frame: frame)
        #expect(abs(last.last!.latitude - (47 + 9000 / 111_195)) < 1e-4)
    }

    @Test func theQueryAsksForBuildings() {
        #expect(OverpassQuery.query(south: 1, west: 2, north: 3, east: 4).contains("way[\"building\"]"))
    }

    @Test func tagsDecideHeightAndRoof() throws {
        let ring = rectangle(x: 0, y: 0, width: 10, depth: 8)
        let house = try #require(OverpassParser.building(tags: ["building": "house"], ring: ring))
        #expect(house.roof == .gabled && [3.4, 6.3, 9.2].contains { abs($0 - house.wallHeight) < 1e-9 } && house.totalHeight == nil)
        let tall = try #require(OverpassParser.building(tags: ["building": "yes", "building:levels": "3"], ring: ring))
        #expect(abs(tall.wallHeight - 9.2) < 1e-9)
        let flat = try #require(OverpassParser.building(tags: ["building": "yes", "roof:shape": "flat"], ring: ring))
        #expect(flat.roof == .flat)
        let measured = try #require(OverpassParser.building(tags: ["building": "yes", "height": "12 m"], ring: ring))
        #expect(measured.totalHeight == 12)
        let shed = try #require(OverpassParser.building(tags: ["building": "shed"], ring: ring))
        #expect(shed.wallHeight < house.wallHeight)
        let block = try #require(OverpassParser.building(tags: ["building": "commercial"], ring: ring))
        #expect(block.roof == .flat)
        let huge = try #require(OverpassParser.building(tags: ["building": "yes"], ring: rectangle(x: 0, y: 0, width: 50, depth: 40)))
        #expect(huge.roof == .flat)
    }

    @Test func tinyOrUnclosedOrNegatedBuildingsAreIgnored() {
        #expect(OverpassParser.building(tags: ["building": "yes"], ring: rectangle(x: 0, y: 0, width: 2, depth: 2)) == nil)
        #expect(OverpassParser.building(tags: ["building": "no"], ring: rectangle(x: 0, y: 0, width: 10, depth: 10)) == nil)
        #expect(OverpassParser.building(tags: ["building": "yes"], ring: Array(rectangle(x: 0, y: 0, width: 10, depth: 10).dropLast())) == nil)
    }

    @Test func theParserFindsBuildingsInAnAnswer() throws {
        let json = """
        {"elements":[{"type":"way","id":1,"tags":{"building":"house"},"geometry":[
          {"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.0001},{"lat":47.0001,"lon":12.0001},{"lat":47.0001,"lon":12.0},{"lat":47.0,"lon":12.0}]}]}
        """
        let frame = LocalFrame(origin: GeoPoint(latitude: 47.0, longitude: 12.0))
        let data = try #require(OverpassParser.parse(Data(json.utf8), frame: frame))
        #expect(data.buildings.count == 1)
        #expect(data.polygons.isEmpty)
    }

    @Test func aGabledHouseHasWallsAndTwoRoofSlopes() throws {
        let building = OSMBuilding(ring: rectangle(x: -6, y: -4, width: 12, depth: 8), wallHeight: 5.5, roof: .gabled)
        let result = BuildingMesh.build([building], heightAt: { _, _ in 100 }, chimneys: false)
        #expect(result.skipped == 0)
        let mesh = result.mesh
        #expect(!mesh.isEmpty)
        #expect(abs(maxY(mesh) - (100 + 5.5 + 4 * 0.55)) < 0.01)      // ridge: half width 4 m
        #expect(minY(mesh) < 100)
        for normal in mesh.normals { #expect(abs(simd_length(normal) - 1) < 1e-3) }
        var slopes = 0
        for normal in mesh.normals where normal.y > 0.3 { slopes += 1 }
        #expect(slopes >= 6)                                             // at least two quads' worth of vertices on each side
    }

    @Test func noFaceLooksDownAndWallsLookOutwards() throws {
        let building = OSMBuilding(ring: rectangle(x: -6, y: -4, width: 12, depth: 8), wallHeight: 5.5, roof: .gabled)
        let mesh = BuildingMesh.build([building], heightAt: { _, _ in 0 }, chimneys: false).mesh
        var wallTriangles = 0
        for t in 0..<mesh.triangleCount {
            let a = mesh.positions[Int(mesh.indices[t * 3])], b = mesh.positions[Int(mesh.indices[t * 3 + 1])], c = mesh.positions[Int(mesh.indices[t * 3 + 2])]
            let normal = mesh.normals[Int(mesh.indices[t * 3])]
            #expect(normal.y > -0.01 || mesh.uvs[Int(mesh.indices[t * 3])] == ObjectPalette.uv(ObjectPalette.Index.wallWood))      // only the underside of the eaves looks down
            if abs(normal.y) < 0.01 {
                wallTriangles += 1
                let centroid = (a + b + c) / 3
                #expect(simd_dot(normal, SIMD3<Float>(centroid.x, 0, centroid.z)) > 0)   // the house is centred on the origin
            }
        }
        #expect(wallTriangles >= 8)
    }

    @Test func aGabledRoofReachesPastTheWallsWithItsSlopeContinued() {
        let building = OSMBuilding(ring: rectangle(x: -6, y: -4, width: 12, depth: 8), wallHeight: 5.5, roof: .gabled)
        let mesh = BuildingMesh.build([building], heightAt: { _, _ in 0 }, chimneys: false).mesh
        // The ridge runs along x. The eaves reach about 0.37 m past the long walls and the verge past the gable ends.
        let farZ = mesh.positions.map { abs($0.z) }.max() ?? 0
        let farX = mesh.positions.map { abs($0.x) }.max() ?? 0
        #expect(farZ > 4.25 && farZ < 4.6)
        #expect(farX > 6.25 && farX < 6.6)
        // The roof plane goes on down: at the rim of the eaves it is lower than the wall top (5.5 m), by the slope 0.55 x 0.37 m.
        let rim = mesh.positions.enumerated().filter { abs($0.element.z) > 4.3 && mesh.uvs[$0.offset] == ObjectPalette.uv(ObjectPalette.Index.trimLight) }
        #expect(!rim.isEmpty)
        #expect(rim.allSatisfy { $0.element.y < 5.5 && $0.element.y > 4.9 })
        // Six strips (two long sides and two gable ends cut at the ridge) have an underside: twelve triangles that look down (a slope of 29 degrees tilts the normal by that much).
        var down = 0
        for t in 0..<mesh.triangleCount where mesh.normals[Int(mesh.indices[t * 3])].y < -0.5 { down += 1 }
        #expect(down == 12)
        // The ridge is not raised by it.
        #expect(abs(maxY(mesh) - (5.5 + 4 * 0.55)) < 0.01)
    }

    @Test func aFlatRoofHasNoOverhang() {
        let building = OSMBuilding(ring: rectangle(x: -6, y: -4, width: 12, depth: 8), wallHeight: 5.5, roof: .flat)
        let mesh = BuildingMesh.build([building], heightAt: { _, _ in 0 }, chimneys: false).mesh
        #expect((mesh.positions.map { abs($0.x) }.max() ?? 0) < 6.2)
        for t in 0..<mesh.triangleCount { #expect(mesh.normals[Int(mesh.indices[t * 3])].y > -0.01) }
    }

    @Test func aFlatRoofHasNoRidge() {
        let building = OSMBuilding(ring: rectangle(x: 0, y: 0, width: 20, depth: 15), wallHeight: 10, roof: .flat)
        let mesh = BuildingMesh.build([building]) { _, _ in 50 }.mesh
        #expect(abs(maxY(mesh) - 60) < 0.01)
    }

    @Test func aMappedTotalHeightIncludesTheRoof() {
        let building = OSMBuilding(ring: rectangle(x: -6, y: -4, width: 12, depth: 8), wallHeight: 5.5, totalHeight: 11, roof: .gabled)
        let mesh = BuildingMesh.build([building], heightAt: { _, _ in 0 }, chimneys: false).mesh
        #expect(abs(maxY(mesh) - 11) < 0.01)
    }

    @Test func missingTerrainHeightsSkipTheBuilding() {
        let building = OSMBuilding(ring: rectangle(x: 0, y: 0, width: 10, depth: 8), wallHeight: 5.5, roof: .gabled)
        let result = BuildingMesh.build([building]) { _, _ in nil }
        #expect(result.skipped == 1 && result.mesh.isEmpty)
    }

    @Test func wallsFollowASlopeAndStayAboveTheGroundLine() {
        let building = OSMBuilding(ring: rectangle(x: 0, y: 0, width: 12, depth: 8), wallHeight: 5, roof: .flat)
        let mesh = BuildingMesh.build([building]) { east, _ in 100 + east * 0.2 }.mesh
        #expect(minY(mesh) < 100)                                        // goes down to the low corner
        #expect(abs(maxY(mesh) - 105) < 0.01)                            // the eaves are level, measured from the lowest ground
    }

    @Test func anLShapedHouseGetsMoreTriangles() {
        let ring: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(12, 0), SIMD2(12, 5), SIMD2(5, 5), SIMD2(5, 12), SIMD2(0, 12), SIMD2(0, 0)]
        let l = BuildingMesh.build([OSMBuilding(ring: ring, wallHeight: 5, roof: .gabled)]) { _, _ in 0 }.mesh
        let box = BuildingMesh.build([OSMBuilding(ring: rectangle(x: 0, y: 0, width: 12, depth: 12), wallHeight: 5, roof: .gabled)]) { _, _ in 0 }.mesh
        #expect(l.triangleCount > box.triangleCount)
        for (index, normal) in l.normals.enumerated() { #expect(normal.y > -0.01 || l.uvs[index] == ObjectPalette.uv(ObjectPalette.Index.wallWood)) }
    }

    @Test func buildingsOnTheRouteAreLeftOut() {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
        let route = LocalRoute(points: (0...20).map { GeoPoint(latitude: 47 + Double($0) * 10 / 111_195, longitude: 12) }, frame: frame)   // 200 m north along x = 0
        let onRoad = OSMBuilding(ring: rectangle(x: -4, y: 90, width: 8, depth: 8), wallHeight: 5, roof: .gabled)
        let beside = OSMBuilding(ring: rectangle(x: 12, y: 90, width: 8, depth: 8), wallHeight: 5, roof: .gabled)
        #expect(BuildingMesh.build([onRoad], heightAt: { _, _ in 0 }, avoiding: route).mesh.isEmpty)
        #expect(!BuildingMesh.build([beside], heightAt: { _, _ in 0 }, avoiding: route).mesh.isEmpty)
        #expect(!BuildingMesh.build([onRoad], heightAt: { _, _ in 0 }).mesh.isEmpty)       // without a route nothing is left out
    }

    @Test func buildingsClearTheGroundAroundThem() {
        var map = LandCoverMap(minEast: 0, minNorth: 0, maxEast: 1000, maxNorth: 1000)
        map.paintDisc(east: 800, north: 800, radius: 30, landClass: .rock, overwriteUpTo: 99)
        map.paintDisc(east: 500, north: 500, radius: 10, landClass: .forest, overwriteUpTo: 99)
        var data = OSMData()
        data.buildings = [OSMBuilding(ring: rectangle(x: 495, y: 495, width: 10, depth: 8), wallHeight: 5, roof: .gabled),
                          OSMBuilding(ring: rectangle(x: 795, y: 795, width: 10, depth: 8), wallHeight: 5, roof: .gabled)]
        map.paint(data)
        #expect(map.landClass(east: 500, north: 499) == .urban)          // forest makes way for the house
        #expect(map.landClass(east: 800, north: 800) == .rock)           // rock stays
        #expect(map.landClass(east: 100, north: 100) == .unknown)
        #expect(!LandClass.urban.allowsTrees)
    }

    @Test func theBuildingColoursExistInEverySeason() {
        for season in [LiveSeason.spring, .summer, .autumn, .winter] {
            #expect(ObjectPalette.colors(season: season).count == ObjectPalette.count)
        }
        let winter = ObjectPalette.colors(season: .winter), summer = ObjectPalette.colors(season: .summer)
        #expect(winter[ObjectPalette.Index.roofRed] != summer[ObjectPalette.Index.roofRed])
        #expect(winter[ObjectPalette.Index.wallWood] == summer[ObjectPalette.Index.wallWood])
    }

    private func windowVertices(_ mesh: MeshData) -> Int {
        // (Some have light behind them after sunset.)
        let uvs = [ObjectPalette.uv(ObjectPalette.Index.window), ObjectPalette.uv(ObjectPalette.Index.windowLit)]
        return mesh.uvs.filter { uvs.contains($0) }.count
    }

    @Test func housesGetWindowsOnEachStorey() {
        let low = OSMBuilding(ring: rectangle(x: -6, y: -4, width: 12, depth: 8), wallHeight: 3, roof: .flat)
        let high = OSMBuilding(ring: rectangle(x: -6, y: -4, width: 12, depth: 8), wallHeight: 12, roof: .flat)
        let oneStorey = windowVertices(BuildingMesh.build([low]) { _, _ in 0 }.mesh)
        let threeStoreys = windowVertices(BuildingMesh.build([high]) { _, _ in 0 }.mesh)
        #expect(oneStorey > 0)
        #expect(threeStoreys > oneStorey * 2)
        #expect(threeStoreys <= 40 * 6)                                  // at most 40 windows of two triangles
    }

    @Test func windowsLookOutwardsAndStayBelowTheRoof() {
        let building = OSMBuilding(ring: rectangle(x: -6, y: -4, width: 12, depth: 8), wallHeight: 5.5, roof: .gabled)
        let mesh = BuildingMesh.build([building]) { _, _ in 0 }.mesh
        let uvs = [ObjectPalette.uv(ObjectPalette.Index.window), ObjectPalette.uv(ObjectPalette.Index.windowLit)]
        for (index, position) in mesh.positions.enumerated() where uvs.contains(mesh.uvs[index]) {
            #expect(position.y < 5.5 + 2.2)
            #expect(simd_dot(mesh.normals[index], SIMD3<Float>(position.x, 0, position.z)) > 0)
        }
    }

    @Test func gabledHousesGetAChimneyAndEveryHouseADoor() {
        // The position decides (seed % 3 != 0 means a chimney); try a few places and look at both outcomes.
        var withChimney = 0, without = 0
        for offset in stride(from: 0.0, to: 40.0, by: 1.0) {
            let building = OSMBuilding(ring: rectangle(x: offset - 6, y: -4, width: 12, depth: 8), wallHeight: 5.5, roof: .gabled)
            let plain = BuildingMesh.build([building], heightAt: { _, _ in 0 }, chimneys: false).mesh
            let full = BuildingMesh.build([building], heightAt: { _, _ in 0 }).mesh
            if full.triangleCount > plain.triangleCount {
                withChimney += 1
                #expect(full.triangleCount - plain.triangleCount == 10)                    // four sides and a lid, two triangles each
                #expect(abs(maxY(full) - maxY(plain) - 1.1) < 0.01)                         // it rises 1.1 m above the ridge
                for (index, normal) in full.normals.enumerated() { #expect(normal.y > -0.01 || full.uvs[index] == ObjectPalette.uv(ObjectPalette.Index.wallWood)) }
            } else {
                without += 1
            }
        }
        #expect(withChimney > 0 && without > 0)
        let flat = OSMBuilding(ring: rectangle(x: -6, y: -4, width: 12, depth: 8), wallHeight: 5.5, roof: .flat)
        #expect(BuildingMesh.build([flat], heightAt: { _, _ in 0 }).mesh.triangleCount
                == BuildingMesh.build([flat], heightAt: { _, _ in 0 }, chimneys: false).mesh.triangleCount)   // no chimney on a flat roof
    }

    @Test func theDoorSitsAtTheFootOfTheLongestWallAndLooksOutwards() {
        let building = OSMBuilding(ring: rectangle(x: -6, y: -4, width: 12, depth: 8), wallHeight: 5.5, roof: .flat)
        let mesh = BuildingMesh.build([building], heightAt: { _, _ in 0 }).mesh
        let door = ObjectPalette.uv(ObjectPalette.Index.trunk)
        let corners = mesh.positions.enumerated().filter { mesh.uvs[$0.offset] == door }
        #expect(corners.count == 6)                                                          // one quad: two triangles of three corners
        for (index, position) in corners {
            #expect(position.y > -0.01 && position.y < 2.01)
            #expect(simd_dot(mesh.normals[index], SIMD3<Float>(position.x, 0, position.z)) > 0)
            #expect(abs(abs(position.z) - 4.07) < 0.01)                                      // on a long wall (12 m), 7 cm in front
        }
    }

    @Test func pointInPolygon() {
        let square = rectangle(x: 0, y: 0, width: 10, depth: 10)
        #expect(PolygonTriangulator.contains(square, SIMD2(5, 5)))
        #expect(!PolygonTriangulator.contains(square, SIMD2(11, 5)))
        #expect(!PolygonTriangulator.contains(square, SIMD2(5, -1)))
    }

    @Test func churchesGetATowerWithASpire() throws {
        let ring = rectangle(x: -9, y: -4, width: 18, depth: 8)
        let church = try #require(OverpassParser.building(tags: ["building": "church"], ring: ring))
        #expect(church.hasTower)
        let house = try #require(OverpassParser.building(tags: ["building": "house"], ring: ring))
        #expect(!house.hasTower)
        let withTower = BuildingMesh.build([church]) { _, _ in 0 }.mesh
        let without = BuildingMesh.build([house]) { _, _ in 0 }.mesh
        #expect(maxY(withTower) > maxY(without) + 10)
        #expect(withTower.triangleCount > without.triangleCount)
        for (index, normal) in withTower.normals.enumerated() { #expect(normal.y > -0.01 || withTower.uvs[index] == ObjectPalette.uv(ObjectPalette.Index.wallWood)) }
    }
}

@Suite("Live view: runner")
struct LiveRunnerTests {
    private func yRange(_ mesh: MeshData) -> (low: Float, high: Float) {
        (mesh.positions.map { $0.y }.min() ?? 0, mesh.positions.map { $0.y }.max() ?? 0)
    }

    @Test func theRunnerStandsOnTheGroundAndIsHumanSized() {
        for index in 0..<12 {
            let mesh = RunnerMesh.build(phase: Double(index) / 12)
            #expect(!mesh.isEmpty)
            let range = yRange(mesh)
            #expect(range.low > -0.05 && range.low < 0.12)               // the lower foot is on the ground in every pose
            #expect(range.high > 1.55 && range.high < 2.0)
            for normal in mesh.normals { #expect(abs(simd_length(normal) - 1) < 1e-3) }
        }
    }

    @Test func theStrideChangesThePoseAndRepeats() {
        let a = RunnerMesh.build(phase: 0), b = RunnerMesh.build(phase: 0.25), c = RunnerMesh.build(phase: 1)
        #expect(a != b)
        #expect(a == c)                                                  // one full stride later: the same pose
        #expect(a.triangleCount == b.triangleCount)
    }

    @Test func theLegsReachForwardAndBack() {
        // At a quarter stride the right leg is far forward (towards -z) and the left far back.
        let mesh = RunnerMesh.build(phase: 0.25)
        let forward = mesh.positions.map { $0.z }.min() ?? 0
        let back = mesh.positions.map { $0.z }.max() ?? 0
        #expect(forward < -0.3 && back > 0.15)
    }

    @Test func theRunnerIsLeftRightSymmetricOverAHalfStride() {
        let a = RunnerMesh.build(phase: 0), b = RunnerMesh.build(phase: 0.5)
        let hipA = a.positions.map { $0.y }.max() ?? 0, hipB = b.positions.map { $0.y }.max() ?? 0
        #expect(abs(hipA - hipB) < 0.02)                                 // same bob height half a stride later
    }

    @Test func sportsChangeCadenceAndCamera() {
        #expect(LiveSport.cycling.cyclesPerSecond(cadence: 90) == 1.5)
        #expect(LiveSport.running.cyclesPerSecond(cadence: 180) == 1.5)  // 180 steps a minute = 1.5 strides a second
        #expect(LiveSport.running.cadenceRange.contains(LiveSport.running.defaultCadence))
        #expect(LiveSport.cycling.speedRange.contains(LiveSport.cycling.defaultSpeed))
        #expect(LiveSport.running.speedRange.contains(LiveSport.running.defaultSpeed))
        #expect(CameraMode.chase.behindDistance(for: .running) < CameraMode.chase.behindDistance(for: .cycling))
        #expect(CameraMode.chase.cameraHeight(for: .cycling) == CameraMode.chase.height)
        #expect(CameraMode.handlebar.cameraHeight(for: .running) > CameraMode.handlebar.cameraHeight(for: .cycling))
    }
}


@Suite("Live view: first-person view")
struct LiveCockpitTests {
    private func bounds(_ mesh: MeshData) -> (min: SIMD3<Float>, max: SIMD3<Float>) {
        var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
        for p in mesh.positions { low = simd_min(low, p); high = simd_max(high, p) }
        return (low, high)
    }

    @Test func theHandlebarIsInTheLowerMiddleOfTheView() {
        let mesh = CockpitMesh.cycling()
        #expect(!mesh.isEmpty)
        #expect(mesh.normals.count == mesh.positions.count)
        let box = bounds(mesh)
        #expect(box.max.z < -0.2)                                        // always in front of the camera (the near plane is 0.3 m)
        #expect(box.max.y < 0)                                           // below the eyes
        #expect(box.min.x < -0.15 && box.max.x > 0.15)                   // a bar as wide as shoulders
        // The bar tops are about 24 degrees below the line of sight: inside a field of view of 60 degrees.
        let tops = mesh.positions.filter { abs($0.y + 0.28) < 0.03 && abs($0.z + 0.78) < 0.03 }
        #expect(!tops.isEmpty)
        for p in tops { #expect(atan2(-p.y, -p.z) * 180 / .pi < 28) }
    }

    @Test func theRunnersArmsSwingAndStayBelowTheEyes() {
        let a = CockpitMesh.running(phase: 0), b = CockpitMesh.running(phase: 0.25)
        #expect(a != b)
        #expect(a == CockpitMesh.running(phase: 1))
        #expect(a.triangleCount == b.triangleCount)
        for mesh in [a, b] {
            let box = bounds(mesh)
            #expect(box.max.y < -0.05)
            #expect(box.max.z < 0.2)
            #expect(box.min.x < -0.15 && box.max.x > 0.15)
        }
    }
}

@Suite("Live view: sky weather")
struct LiveSkyWeatherTests {
    private func sky(_ weather: WeatherChoice, elevation: Double = 40) -> (pixels: [UInt8], env: LiveEnvironment) {
        // Midday in midsummer so that the sun is high; the elevation is read from the environment.
        let env = LiveEnvironment(setting: .summer, time: .noon, customHour: 12, latitude: 47, weather: weather)
        return (SkyBaker.bake(width: 256, height: 96, environment: env), env)
    }

    private func spread(_ c: SIMD3<Float>) -> Float { max(c.x, c.y, c.z) - min(c.x, c.y, c.z) }

    private func layers(_ weather: WeatherChoice) -> (all: [UInt8], base: [UInt8], clouds: [UInt8]) {
        let env = LiveEnvironment(setting: .summer, time: .noon, customHour: 12, latitude: 47, weather: weather)
        return (SkyBaker.bake(width: 256, height: 96, environment: env), SkyBaker.bake(width: 256, height: 96, environment: env, layer: .base),
                SkyBaker.bake(width: 256, height: 96, environment: env, layer: .clouds))
    }

    private func alphas(_ pixels: [UInt8], row: Int? = nil) -> [UInt8] {
        let start = (row ?? 0) * 256 * 4, end = row == nil ? pixels.count : start + 256 * 4
        return stride(from: start + 3, to: end, by: 4).map { pixels[$0] }
    }

    @Test func theBaseLayerIsOpaqueAndTheCloudLayerIsEmptyOnAClearDay() {
        let clear = layers(.clear)
        #expect(alphas(clear.base).allSatisfy { $0 == 255 })
        #expect(alphas(clear.clouds).allSatisfy { $0 == 0 })
        #expect(clear.all == clear.base)
    }

    @Test func overcastSkyIsMostlyCloudInTheCloudLayer() {
        let overcast = layers(.overcast)
        let row = alphas(overcast.clouds, row: 30)        // about 60 degrees up: no horizon fade
        #expect(Double(row.reduce(0) { $0 + Int($1) }) / Double(row.count) > 100)
        let partly = alphas(layers(.partlyCloudy).clouds, row: 66)         // about 20 degrees up: clouds are small and patchy
        #expect(partly.contains { $0 < 20 } && partly.contains { $0 > 150 })
    }

    @Test func theBaseHasNoCloudsAndTheTwoLayersAddUpToTheWholeSky() {
        let partly = layers(.partlyCloudy)
        #expect(alphas(partly.base).allSatisfy { $0 == 255 })
        // all = base mixed with the clouds by their alpha, in every colour channel (within rounding).
        var checked = 0
        for pixel in stride(from: 0, to: 256 * 96, by: 37) {
            let index = pixel * 4
            let alpha = Float(partly.clouds[index + 3]) / 255
            for channel in 0..<3 {
                let expected = Float(partly.base[index + channel]) * (1 - alpha) + Float(partly.clouds[index + channel]) * alpha
                #expect(abs(expected - Float(partly.all[index + channel])) <= 4)
            }
            checked += 1
        }
        #expect(checked > 100)
    }


    @Test func eachWeatherHasItsConditions() {
        #expect(WeatherChoice.clear.conditions.cloudCover == 0)
        #expect(WeatherChoice.clear.conditions.sunVisibility == 1)
        #expect(WeatherChoice.overcast.conditions.cloudCover == 1)
        #expect(WeatherChoice.foggy.conditions.fog > 0.5)
        let visibilities = [WeatherChoice.clear, .fewClouds, .partlyCloudy, .overcast].map { $0.conditions.sunVisibility }
        for (a, b) in zip(visibilities, visibilities.dropFirst()) { #expect(a >= b) }
        #expect(WeatherChoice.overcast.conditions.sunVisibility < 0.3)
        #expect(WeatherChoice.foggy.conditions.sunVisibility < 0.3)
        #expect(SkyConditions(cloudCover: 7, fog: -3) == SkyConditions(cloudCover: 1, fog: 0))
    }

    @Test func fogThickensTheHazeOfFarRingsMost() {
        let none = SkyConditions(cloudCover: 0, fog: 0), thick = SkyConditions(cloudCover: 0, fog: 1)
        for base in [Float(0), 0.3, 0.62] { #expect(none.haze(base: base) == base) }
        let near = thick.haze(base: 0), middle = thick.haze(base: 0.3), far = thick.haze(base: 0.62)
        #expect(near > 0.05 && near < 0.3)
        #expect(near < middle && middle < far)
        #expect(far > 0.9 && far <= 0.98)
    }

    @Test func cloudsFollowTheCover() {
        func average(_ cover: Double) -> Float {
            var sum: Float = 0, count: Float = 0
            for i in 0..<40 {
                for j in 0..<20 {
                    let azimuth = Float(i) / 40 * 2 * .pi, elevation = (10 + Float(j) * 4) * .pi / 180
                    let direction = SIMD3<Float>(sin(azimuth) * cos(elevation), sin(elevation), -cos(azimuth) * cos(elevation))
                    let density = SkyBaker.cloudDensity(direction: direction, cover: cover)
                    #expect(density >= 0 && density <= 1)
                    sum += density; count += 1
                }
            }
            return sum / count
        }
        let none = average(0), few = average(0.25), half = average(0.5), full = average(1)
        #expect(none == 0)
        #expect(few > 0 && few < half && half < full)
        #expect(full > 0.8)
        #expect(half > 0.1 && half < 0.85)
        #expect(SkyBaker.cloudDensity(direction: SIMD3(0, -1, 0), cover: 1) == 0)               // nothing below the horizon
    }

    @Test func cloudsAreDeterministicAndPatchy() {
        let a = sky(.partlyCloudy).pixels, b = sky(.partlyCloudy).pixels
        #expect(a == b)
        #expect(a.count == 256 * 96 * 4)
        // At 20 degrees (well away from the sun) the sky is blue where there is no cloud and white or grey where there is.
        func spreadOfRow(_ pixels: [UInt8]) -> Int {
            let row = Int((90 - 20.0) / 100 * 95)
            var values: [Int] = []
            for column in 0..<256 { values.append(Int(pixels[(row * 256 + column) * 4]) + Int(pixels[(row * 256 + column) * 4 + 1])) }
            return (values.max() ?? 0) - (values.min() ?? 0)
        }
        let cloudy = spreadOfRow(a), clearSpread = spreadOfRow(sky(.clear).pixels)
        #expect(cloudy > 150)
        #expect(clearSpread * 2 < cloudy)
    }

    @Test func overcastAndFogMakeTheSkyGrey() {
        func zenith(_ weather: WeatherChoice) -> SIMD3<Float> {
            let pixels = sky(weather).pixels
            // Average of the top rows (straight up), where an overcast layer has no sun glow.
            var sum = SIMD3<Float>(repeating: 0)
            for column in 0..<256 { sum += SIMD3(Float(pixels[column * 4]), Float(pixels[column * 4 + 1]), Float(pixels[column * 4 + 2])) }
            return sum / 256
        }
        #expect(spread(zenith(.overcast)) < spread(zenith(.clear)))
        #expect(spread(zenith(.foggy)) < spread(zenith(.clear)))
        // Low sun: the horizon is orange when it is clear and nearly grey in fog (at a high sun it is nearly grey anyway).
        #expect(spread(SkyBaker.horizonColor(sunElevation: 10, sky: WeatherChoice.foggy.conditions)) < spread(SkyBaker.horizonColor(sunElevation: 10)))
    }

    @Test func theSunDiscIsWhiteInAClearSkyAndHiddenInThickCloud() {
        let clear = sky(.clear), overcast = sky(.overcast)
        func pixel(_ result: (pixels: [UInt8], env: LiveEnvironment)) -> Int {
            let column = Int(result.env.sunAzimuth.truncatingRemainder(dividingBy: 360) / 360 * 255)
            let row = Int((90 - result.env.sunElevation) / 100 * 95)
            var best = 0
            for dc in -1...1 {
                for dr in -1...1 {
                    let i = ((row + dr) * 256 + column + dc) * 4
                    best = max(best, Int(result.pixels[i]) + Int(result.pixels[i + 1]) + Int(result.pixels[i + 2]))
                }
            }
            return best
        }
        #expect(pixel(clear) > 3 * 235)
        #expect(pixel(overcast) < pixel(clear))
    }

    @Test func fogHidesTheFarGroundBehindTheHazeColour() {
        func bake(_ weather: WeatherChoice, haze: Float) -> [UInt8] {
            let env = LiveEnvironment(setting: .summer, time: .noon, customHour: 12, latitude: 47, weather: weather)
            let settings = GroundBakeSettings(environment: env, metersPerPixel: 10, noiseOriginX: 0, noiseOriginY: 0, noiseStep: 10, haze: haze, stride: 1)
            return GroundBaker.bake(heights: [Float](repeating: 800, count: 32 * 32), size: 32, settings: settings)
        }
        let centre = (16 * 32 + 16) * 4
        func sum(_ pixels: [UInt8]) -> Int { Int(pixels[centre]) + Int(pixels[centre + 1]) + Int(pixels[centre + 2]) }
        func spread(_ pixels: [UInt8]) -> Int {
            let values = [Int(pixels[centre]), Int(pixels[centre + 1]), Int(pixels[centre + 2])]
            return (values.max() ?? 0) - (values.min() ?? 0)
        }
        let clearFar = bake(.clear, haze: 0.62), foggyFar = bake(.foggy, haze: 0.62)
        #expect(spread(foggyFar) < spread(clearFar))                       // closer to the grey haze colour
        #expect(spread(bake(.foggy, haze: 0)) < spread(bake(.clear, haze: 0)))
        // Under thick cloud the direct sun is mostly gone, so level ground is darker than in full sun.
        #expect(sum(bake(.overcast, haze: 0)) < sum(bake(.clear, haze: 0)))
    }
}

@Suite("Live view: fog on scenery")
struct LiveSceneryFogTests {
    @Test func noFogMeansNoObjectHaze() {
        let clear = SkyConditions(cloudCover: 1, fog: 0)
        #expect(!clear.hasObjectHaze)
        #expect(clear.objectHazeAmounts().allSatisfy { $0 == 0 })
        #expect(clear.objectHaze(distance: 5_000) == 0)
    }

    @Test func fogGrowsWithDistanceAndStaysBelowOne() {
        let foggy = SkyConditions(cloudCover: 0, fog: 1)
        let amounts = foggy.objectHazeAmounts()
        #expect(amounts.count == SkyConditions.hazeBandCount)
        #expect(zip(amounts, amounts.dropFirst()).allSatisfy { $0 < $1 })
        #expect(amounts.first! > 0.05)
        #expect(amounts.last! > 0.8)
        #expect(foggy.objectHaze(distance: 100_000) <= 0.95)
    }

    @Test func thinnerFogHazesLess() {
        let thin = SkyConditions(cloudCover: 0, fog: 0.3), thick = SkyConditions(cloudCover: 0, fog: 0.9)
        for distance in [100.0, 300, 900] {
            #expect(thin.objectHaze(distance: distance) < thick.objectHaze(distance: distance))
        }
    }

    @Test func distancesFallIntoTheBandsInOrder() {
        #expect(SkyConditions.hazeBand(distance: 0) == 0)
        #expect(SkyConditions.hazeBand(distance: 119) == 0)
        #expect(SkyConditions.hazeBand(distance: 120) == 1)
        #expect(SkyConditions.hazeBand(distance: 449) == 2)
        #expect(SkyConditions.hazeBand(distance: 799) == 3)
        #expect(SkyConditions.hazeBand(distance: 5_000) == SkyConditions.hazeBandCount - 1)
        #expect(SkyConditions.hazeBandEdges.count + 1 == SkyConditions.hazeBandCount)
        for (band, distance) in SkyConditions.hazeBandDistances.enumerated() {
            #expect(SkyConditions.hazeBand(distance: distance) == band)
        }
    }

    @Test func tintMixesColoursAndKeepsAlpha() {
        let pixels: [UInt8] = [0, 100, 200, 255, 255, 0, 0, 128]
        let half = HazeTint.apply(rgba: pixels, colour: SIMD3<Float>(1, 1, 1), amount: 0.5)
        #expect(half[3] == 255 && half[7] == 128)
        #expect(half[0] == 128 && half[1] == 178 && half[2] == 228)
        #expect(half[4] == 255 && half[5] == 128)
        #expect(HazeTint.apply(rgba: pixels, colour: SIMD3<Float>(1, 1, 1), amount: 0) == pixels)
        let full = HazeTint.apply(rgba: pixels, colour: SIMD3<Float>(0.2, 0.4, 0.6), amount: 1)
        #expect(full[0] == 51 && full[1] == 102 && full[2] == 153)
    }

    @Test func tintedPaletteStaysTheSizeOfThePalette() {
        let palette = ObjectPalette.rgba(season: .summer)
        let tinted = HazeTint.apply(rgba: palette, colour: SIMD3<Float>(0.8, 0.82, 0.85), amount: 0.6)
        #expect(tinted.count == palette.count)
        #expect(tinted != palette)
    }
}

@Suite("Live view: rain and snow")
struct LivePrecipitationTests {
    @Test func noPrecipitationHasNoMesh() {
        #expect(PrecipitationMesh.build(kind: .none).isEmpty)
        #expect(PrecipitationKind.none.particleCount == 0)
        #expect(PrecipitationKind.none.roadTint.amount == 0)
    }

    @Test func everyParticleIsTwoCrossedQuadsInsideTheTile() {
        for kind in [PrecipitationKind.rain, .snow] {
            let mesh = PrecipitationMesh.build(kind: kind)
            #expect(mesh.triangleCount == kind.particleCount * 4)
            #expect(mesh.positions.count == mesh.uvs.count)
            let slack = kind.particleSize.x
            let tile = PrecipitationMesh.tileSize, height = PrecipitationMesh.tileHeight
            #expect(mesh.positions.allSatisfy { $0.x >= -slack && $0.x <= tile + slack && $0.z >= -slack && $0.z <= tile + slack
                                                 && $0.y >= 0 && $0.y <= height })
            #expect(mesh.indices.allSatisfy { Int($0) < mesh.positions.count })
        }
    }

    @Test func theTileIsTheSameEveryTime() {
        #expect(PrecipitationMesh.build(kind: .rain) == PrecipitationMesh.build(kind: .rain))
        #expect(PrecipitationMesh.build(kind: .rain, seed: 1) != PrecipitationMesh.build(kind: .rain, seed: 2))
    }

    @Test func rainStreaksAreLongAndSnowFlakesAreSmall() {
        #expect(PrecipitationKind.rain.particleSize.y > 0.3)
        #expect(PrecipitationKind.snow.particleSize.y < 0.05)
        #expect(PrecipitationKind.rain.fallSpeed > PrecipitationKind.snow.fallSpeed * 4)
        #expect(PrecipitationKind.snow.sway > 0 && PrecipitationKind.rain.sway == 0)
    }

    @Test func theBlockOfTilesAlwaysSurroundsTheRider() {
        let tile = PrecipitationMesh.tileSize, height = PrecipitationMesh.tileHeight
        for camera in [SIMD3<Float>(0, 0, 0), SIMD3(1234.5, 1650.2, -980.7), SIMD3(-77.7, 20, 15.9), SIMD3(8, 5, 8)] {
            for time in [0.0, 0.3, 4.9, 123.456] {
                let origins = PrecipitationMesh.tileOrigins(camera: camera, time: time, fallSpeed: 9)
                #expect(origins.count == 12)
                #expect(Set(origins.map { "\($0.x),\($0.y),\($0.z)" }).count == 12)
                let minX = origins.map(\.x).min()!, maxX = origins.map(\.x).max()! + tile
                let minY = origins.map(\.y).min()!, maxY = origins.map(\.y).max()! + height
                let minZ = origins.map(\.z).min()!, maxZ = origins.map(\.z).max()! + tile
                #expect(camera.x - minX >= tile / 2 - 0.01 && maxX - camera.x >= tile / 2 - 0.01)
                #expect(camera.y - minY >= height / 2 - 0.01 && maxY - camera.y >= height / 2 - 0.01)
                #expect(camera.z - minZ >= tile / 2 - 0.01 && maxZ - camera.z >= tile / 2 - 0.01)
            }
        }
    }

    @Test func tilesStandStillWhileTheRiderMovesAndFallWithTime() {
        let a = PrecipitationMesh.tileOrigins(camera: SIMD3(100, 50, 100), time: 1, fallSpeed: 9)
        let b = PrecipitationMesh.tileOrigins(camera: SIMD3(101, 50, 100), time: 1, fallSpeed: 9)
        #expect(a == b)        // the same world grid, as long as the rider stays inside the same cell
        let later = PrecipitationMesh.tileOrigins(camera: SIMD3(100, 50, 100), time: 1.1, fallSpeed: 9)
        for (before, after) in zip(a, later) { #expect(abs((before.y - after.y) - 0.9) < 0.001) }
    }

    @Test func rainAndSnowComeFromTheWeatherChoices() {
        #expect(WeatherChoice.rain.precipitation == .rain)
        #expect(WeatherChoice.snowfall.precipitation == .snow)
        #expect(WeatherChoice.thunderstorm.precipitation == .rain)
        for weather in WeatherChoice.allCases where ![.rain, .showers, .snowfall, .thunderstorm].contains(weather) { #expect(weather.precipitation == .none) }
        #expect(WeatherChoice.rain.conditions.cloudCover == 1 && WeatherChoice.rain.conditions.sunVisibility < 0.3)
        #expect(PrecipitationKind.rain.roadTint.amount > 0 && PrecipitationKind.snow.roadTint.amount > 0)
        #expect(PrecipitationKind.rain.roadTint.colour.x < 0.3)       // wet: darker
        #expect(PrecipitationKind.snow.roadTint.colour.x > 0.8)       // snow: lighter
    }
}

@Suite("Live view: thunderstorm")
struct LiveThunderstormTests {
    @Test func strikesFollowEachOtherWithAtLeastSixSeconds() {
        let strikes = (0..<300).map { Thunderstorm.strike(index: $0) }
        #expect(zip(strikes, strikes.dropFirst()).allSatisfy { $1.time - $0.time >= 6 })
        #expect(strikes.allSatisfy { $0.time >= 0 && $0.distance >= 600 && $0.distance <= 6000 })
        #expect(strikes.allSatisfy { (2...4).contains($0.pulses.count) })
        #expect(Thunderstorm.strike(index: 3) == Thunderstorm.strike(index: 3))
        #expect(Thunderstorm.strike(index: 3, seed: 1) != Thunderstorm.strike(index: 3, seed: 2))
    }

    @Test func theThunderArrivesAtTheSpeedOfSound() {
        let strike = LightningStrike(time: 10, distance: 3430, pulses: [])
        #expect(abs(strike.thunderDelay - 10) < 0.001)
        #expect(LightningStrike(time: 0, distance: 500, pulses: []).brightness == 1)
        #expect(LightningStrike(time: 0, distance: 6000, pulses: []).brightness < 0.4)
    }

    @Test func theSkyFlashesAtAStrikeAndIsDarkInBetween() {
        for index in [0, 1, 5, 40] {
            let strike = Thunderstorm.strike(index: index)
            #expect(Thunderstorm.flash(at: strike.time + 0.015) > 0.3)
            #expect(Thunderstorm.flash(at: strike.time + 3) == 0)
            #expect(Thunderstorm.flash(at: strike.time - 1) == 0)
        }
        var peak: Float = 0
        for step in 0..<6000 {
            let value = Thunderstorm.flash(at: Double(step) * 0.01)
            #expect(value >= 0 && value <= 1)
            peak = max(peak, value)
        }
        #expect(peak > 0.15)
        #expect(Thunderstorm.flash(at: -5) == 0)
    }

    @Test func aFlashFlickers() {
        // Between the pulses of one strike the light drops and then rises again.
        let strike = Thunderstorm.strike(index: 2)
        let second = strike.pulses[1]
        let before = Thunderstorm.flash(at: strike.time + second.offset - 0.005)
        let during = Thunderstorm.flash(at: strike.time + second.offset + 0.015)
        #expect(during > before)
    }

    @Test func thunderIsQuietAtTheStartAndLongerWhenFarAway() {
        let near = Thunderstorm.thunder(distance: 800), far = Thunderstorm.thunder(distance: 5500)
        #expect(far.count > near.count)
        #expect(near.count > 44_100 * 2)
        #expect(abs(near[0]) < 0.01 && abs(far[0]) < 0.01)
        #expect(near.map { abs($0) }.max()! <= 0.9 && far.map { abs($0) }.max()! <= 0.9)
        #expect(near.map { abs($0) }.max()! > far.map { abs($0) }.max()!)
        #expect(Thunderstorm.thunder(distance: 800) == near)
        #expect(near.contains { $0 != 0 })
    }

    @Test func aCloseStrikeStartsWithACrack() {
        // The first 0.1 s of a close strike hold more energy than the first 0.1 s of a far one (relative to the whole).
        func share(_ samples: [Float]) -> Float {
            let head = samples.prefix(4410).reduce(0) { $0 + $1 * $1 }
            let all = samples.reduce(0) { $0 + $1 * $1 }
            return head / all
        }
        #expect(share(Thunderstorm.thunder(distance: 700)) > share(Thunderstorm.thunder(distance: 5000)))
    }

    @Test func onlyTheThunderstormHasLightning() {
        #expect(WeatherChoice.thunderstorm.hasLightning)
        for weather in WeatherChoice.allCases where weather != .thunderstorm { #expect(!weather.hasLightning) }
        #expect(WeatherChoice.thunderstorm.precipitation == .rain)
        #expect(WeatherChoice.thunderstorm.conditions.sunVisibility < 0.3)
    }
}

@Suite("Live view: lightning bolt and rain sound")
struct LiveBoltAndRainSoundTests {
    @Test func aBoltRunsFromTheCloudToTheGround() {
        let bolt = LightningBolt.build(seed: 4, height: 1800, width: 12)
        #expect(!bolt.isEmpty && bolt.triangleCount >= 32 + 2 * 4 * 2)
        #expect(bolt.positions.allSatisfy { $0.y >= 0 && $0.y <= 1800.001 && $0.z == 0 })
        #expect(bolt.positions.map(\.y).max()! == 1800)
        #expect(bolt.positions.map(\.y).min()! <= 1800 * 0.05 + 0.001)
        #expect(bolt.positions.allSatisfy { abs($0.x) < 1800 * 0.5 })
        #expect(bolt.indices.allSatisfy { Int($0) < bolt.positions.count })
        #expect(bolt.positions.count == bolt.uvs.count)
    }

    @Test func aBoltIsTheSameForTheSameSeedAndNotForAnother() {
        #expect(LightningBolt.build(seed: 4, height: 1000, width: 8) == LightningBolt.build(seed: 4, height: 1000, width: 8))
        #expect(LightningBolt.build(seed: 4, height: 1000, width: 8) != LightningBolt.build(seed: 5, height: 1000, width: 8))
    }

    @Test func aStrikeComesFromAnAngleInFrontOfTheRider() {
        let strikes = (0..<200).map { Thunderstorm.strike(index: $0) }
        #expect(strikes.allSatisfy { abs($0.bearing) <= 0.8 })
        #expect(Set(strikes.map(\.bearing)).count > 150)
    }

    @Test func theRainLoopIsQuietSteadyAndBounded() {
        let loop = RainSound.loop(seconds: 3)
        #expect(loop.count == 3 * 44_100)
        #expect(loop.allSatisfy { abs($0) < 0.6 })
        let rms = (loop.reduce(0) { $0 + $1 * $1 } / Float(loop.count)).squareRoot()
        #expect(rms > 0.02 && rms < 0.2)
        let mean = loop.reduce(0, +) / Float(loop.count)
        #expect(abs(mean) < 0.01)
        #expect(RainSound.loop(seconds: 3) == loop)
    }
}

@Suite("Live view: the world as the map says")
struct LiveMappedWorldTests {
    private let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
    private let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)

    private func eastRoute() -> LocalRoute {
        LocalRoute(points: (0...8).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }, frame: frame)
    }

    @Test func moreTagsBecomeLandClasses() {
        #expect(OverpassParser.classify(["landuse": "retail"]) == .urban)
        #expect(OverpassParser.classify(["landuse": "industrial"]) == .urban)
        #expect(OverpassParser.classify(["amenity": "parking"]) == .urban)
        #expect(OverpassParser.classify(["leisure": "park"]) == .meadow)
        #expect(OverpassParser.classify(["landuse": "cemetery"]) == .meadow)
        #expect(OverpassParser.classify(["landuse": "allotments"]) == .farmland)
        #expect(OverpassParser.classify(["shop": "yes"]) == nil)
    }

    @Test func theQueryAsksForTreesStreetsAndRailsAlongTheRoute() {
        let corridor = [GeoPoint(latitude: 47, longitude: 12), GeoPoint(latitude: 47, longitude: 12.002)]
        let query = OverpassQuery.query(south: 46.99, west: 11.99, north: 47.01, east: 12.01, corridor: corridor)
        #expect(query.contains("\"natural\"=\"tree\""))
        #expect(query.contains("tree_row"))
        #expect(query.contains("\"railway\""))
        #expect(query.contains("residential"))
        #expect(query.contains("around:300"))
        let light = OverpassQuery.query(south: 46.99, west: 11.99, north: 47.01, east: 12.01, withBuildings: false)
        #expect(!light.contains("tree_row"))
    }

    @Test func theLandQueryIsLightAndTheDetailQueryHoldsTheTownDetails() {
        let land = OverpassQuery.query(south: 46.99, west: 11.99, north: 47.01, east: 12.01, withBuildings: false)
        #expect(land.contains("waterway") && land.contains("\"surface\""))
        #expect(!land.contains("\"building\"") && !land.contains("tree_row") && !land.contains("parking") && !land.contains("\"railway\""))

        let corridor = [GeoPoint(latitude: 47, longitude: 12), GeoPoint(latitude: 47, longitude: 12.001)]
        let detail = OverpassQuery.detailQuery(corridor: corridor)
        #expect(detail.contains("way[\"building\"](around:250,"))
        #expect(detail.contains("\"natural\"=\"tree\"") && detail.contains("tree_row") && detail.contains("\"railway\""))
        #expect(detail.contains("retail") && detail.contains("parking") && detail.contains("\"leisure\""))
        #expect(!detail.contains("waterway") && !detail.contains("relation"))
        #expect(detail.contains("around:300,"))
        #expect(OverpassQuery.detailQuery(corridor: []) == "[out:json];out;")
    }

    @Test func iceIsTakenOffTheCellsAlongARoad() {
        var map = LandCoverMap(minEast: -100, minNorth: -100, maxEast: 400, maxNorth: 400, cell: 10)
        map.paint(OSMPolygon(landClass: .glacier, ring: [SIMD2(-100, -100), SIMD2(400, -100), SIMD2(400, 400), SIMD2(-100, 400), SIMD2(-100, -100)]))
        map.paint(OSMPolygon(landClass: .water, ring: [SIMD2(300, 300), SIMD2(400, 300), SIMD2(400, 400), SIMD2(300, 400), SIMD2(300, 300)]))
        #expect(map.landClass(east: 100, north: 100) == .glacier)
        map.clear(.glacier, near: [SIMD2(0, 100), SIMD2(200, 100)], radius: 8)
        #expect(map.landClass(east: 5, north: 100) == .unknown)
        #expect(map.landClass(east: 100, north: 100) == .unknown)
        #expect(map.landClass(east: 195, north: 104) == .unknown)
        #expect(map.landClass(east: 100, north: 160) == .glacier)
        #expect(map.landClass(east: 100, north: 40) == .glacier)
        map.clear(.glacier, near: [SIMD2(300, 350), SIMD2(400, 350)], radius: 8)
        #expect(map.landClass(east: 350, north: 350) == .water)
        map.clear(.glacier, near: [], radius: 8)
    }

    @Test func iceIsTakenOffTheCellsAlongTheRoute() {
        let route = eastRoute()
        var map = LandCoverMap(minEast: -100, minNorth: -100, maxEast: 600, maxNorth: 100, cell: 10)
        map.paint(OSMPolygon(landClass: .glacier, ring: [SIMD2(-100, -100), SIMD2(600, -100), SIMD2(600, 100), SIMD2(-100, 100), SIMD2(-100, -100)]))
        map.clear(.glacier, alongRoute: route, radius: 12)
        #expect(map.landClass(east: 200, north: 0) == .unknown)
        #expect(map.landClass(east: 200, north: 60) == .glacier)
    }

    @Test func detailPiecesAreOneKilometreLong() {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        let points = (0...50).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }
        let route = LocalRoute(points: points, frame: frame)
        #expect(OSMDetails.count(route: route) == 3)
        #expect(OSMDetails.index(atDistance: 1200, route: route) == 1 && OSMDetails.index(atDistance: 99_999, route: route) == 2)
        #expect(OSMDetails.indices(route: route, from: 900, to: 2100) == [0, 1, 2])
        // While the map of a piece is missing, the nearer neighbour tells what is there.
        #expect(OSMDetails.source(atDistance: 1200, route: route) { _ in true } == 1)
        #expect(OSMDetails.source(atDistance: 1200, route: route) { $0 != 1 } == 0 && OSMDetails.source(atDistance: 1700, route: route) { $0 != 1 } == 2)
        #expect(OSMDetails.source(atDistance: 1200, route: route) { $0 == 2 } == 2 && OSMDetails.source(atDistance: 100, route: route) { $0 == 2 } == nil)
        let corridor = OSMDetails.corridor(route: route, index: 1, frame: frame)
        #expect(corridor.count == 11)
        #expect(abs(frame.local(latitude: corridor[0].latitude, longitude: corridor[0].longitude).x - 1000) < 2 && abs(frame.local(latitude: corridor[10].latitude, longitude: corridor[10].longitude).x - 2000) < 2)
        let b = OSMDetails.bounds(route: route, index: 1)
        #expect(abs(b.minEast - 700) < 2 && abs(b.maxEast - 2300) < 2 && abs(b.maxNorth - 300) < 2)
    }

    @Test func theParserReadsTreesStreetsAndRailways() {
        let json = """
        {"elements":[
          {"type":"node","id":1,"lat":47.0005,"lon":12.0005,"tags":{"natural":"tree","leaf_type":"needleleaved","height":"12 m"}},
          {"type":"node","id":2,"lat":47.0006,"lon":12.0006,"tags":{"amenity":"bench"}},
          {"type":"way","id":3,"tags":{"natural":"tree_row"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.0003}]},
          {"type":"way","id":4,"tags":{"highway":"residential"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.001,"lon":12.0}]},
          {"type":"way","id":5,"tags":{"highway":"footway","bridge":"yes"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.001,"lon":12.0}]},
          {"type":"way","id":6,"tags":{"highway":"steps"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.001,"lon":12.0}]},
          {"type":"way","id":7,"tags":{"railway":"rail"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.002}]},
          {"type":"way","id":8,"tags":{"railway":"platform"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.0004}]},
          {"type":"way","id":9,"tags":{"railway":"abandoned"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.002}]}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        #expect(data != nil)
        let trees = data?.trees ?? []
        #expect(trees.count >= 4 && trees.count <= 6)                  // one node and a row of about 23 m
        #expect(trees.first?.needleLeaved == true && trees.first?.height == 12)
        #expect(data?.streets.count == 1 && data?.streets.first?.kind == .minor)
        #expect(data?.railways.count == 2)
        #expect(data?.railways.filter { $0.isPlatform }.count == 1)
    }

    @Test func streetKindsHaveWidthsAndRaisedWaysAreRecognised() {
        #expect(StreetKind.kind(highway: "tertiary") == .secondary)
        #expect(StreetKind.kind(highway: "cycleway") == .path)
        #expect(StreetKind.kind(highway: "steps") == nil)
        #expect(StreetKind.primary.width > StreetKind.minor.width && StreetKind.minor.width > StreetKind.path.width)
        #expect(OverpassParser.isRaised(["bridge": "yes"]) && OverpassParser.isRaised(["tunnel": "culvert"]) && OverpassParser.isRaised(["layer": "-1"]))
        #expect(!OverpassParser.isRaised(["bridge": "no", "layer": "0"]))
    }

    @Test func theMapPaintsTreesOnceAndKnowsWhereItWasAsked() {
        var map = LandCoverMap(minEast: -100, minNorth: -100, maxEast: 400, maxNorth: 400, cell: 10)
        var data = OSMData()
        data.trees = [OSMTree(position: SIMD2(50, 20)), OSMTree(position: SIMD2(80, 20))]
        map.paint(data)
        map.paint(data)
        #expect(map.trees.count == 2)

        #expect(map.allowsGuessedTrees(east: 200, north: 200))                     // nobody asked: guess from altitude
        map.markSurveyed(minEast: 0, minNorth: 0, maxEast: 300, maxNorth: 300)
        #expect(!map.allowsGuessedTrees(east: 200, north: 200))                    // asked, nothing mapped: no guessed trees
        #expect(map.allowsGuessedTrees(east: 350, north: 350))                     // outside the asked box
        map.paint(OSMPolygon(landClass: .forest, ring: [SIMD2(100, 100), SIMD2(150, 100), SIMD2(150, 150), SIMD2(100, 150), SIMD2(100, 100)]))
        #expect(map.allowsGuessedTrees(east: 125, north: 125))                     // a mapped forest
        map.paint(OSMPolygon(landClass: .urban, ring: [SIMD2(200, 100), SIMD2(250, 100), SIMD2(250, 150), SIMD2(200, 150), SIMD2(200, 100)]))
        #expect(!map.allowsGuessedTrees(east: 225, north: 125))
    }

    @Test func theNearestPartOfTheRouteKnowsItsDistanceAlong() {
        let route = eastRoute()
        let hit = route.nearest(east: 100, north: 10, limit: 50)
        #expect(hit != nil)
        #expect(abs((hit?.distance ?? 0) - 10) < 0.5)
        #expect(abs((hit?.along ?? 0) - 100) < 1)
        #expect(route.nearest(east: 100, north: 200, limit: 50) == nil)
    }

    @Test func mappedTreesAreBuiltAndGuessedOnesStopWhereTheMapWasAsked() {
        let route = eastRoute()
        let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 1000, surface: .asphalt)
        func objects(_ map: LandCoverMap?) -> Int {
            SceneryChunk.build(route: route, from: 0, to: 250, params: params, landCover: map) { _, _ in 1000 }?.objects.triangleCount ?? -1
        }
        var asked = LandCoverMap(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300, cell: 10)
        asked.markSurveyed(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300)
        let notAsked = LandCoverMap(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300, cell: 10)
        let bare = objects(asked)
        #expect(bare > 0)
        #expect(objects(notAsked) >= bare)

        var data = OSMData()
        data.trees = [OSMTree(position: SIMD2(100, 25), needleLeaved: true, height: 12), OSMTree(position: SIMD2(120, -25), needleLeaved: false)]
        asked.paint(data)
        #expect(objects(asked) > bare)

        // A tree whose nearest part of the route lies in another chunk is not built here.
        var far = LandCoverMap(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300, cell: 10)
        far.markSurveyed(minEast: -100, minNorth: -300, maxEast: 600, maxNorth: 300)
        var farData = OSMData()
        farData.trees = [OSMTree(position: SIMD2(350, 25), needleLeaved: true)]
        far.paint(farData)
        #expect(objects(far) == bare)
    }

    @Test func streetsLieFlatAndFacingUpOnTheGround() {
        let street = OSMStreet(kind: .minor, points: [SIMD2(0, 50), SIMD2(60, 50)])
        let result = StreetMesh.build(streets: [street], railways: [], heightAt: { _, _ in 500 })
        #expect(result.skipped == 0)
        #expect(result.mesh.triangleCount >= 20)                                     // 60 m in pieces of 6 m, two triangles each
        #expect(result.mesh.normals.allSatisfy { $0.y > 0.99 })
        #expect(result.mesh.positions.allSatisfy { abs($0.y - 500.35) < 0.01 })
        let colour = ObjectPalette.uv(ObjectPalette.Index.asphalt)
        #expect(result.mesh.uvs.allSatisfy { $0 == colour })
        #expect(abs((result.mesh.positions.map { $0.z }.max() ?? 0) - (result.mesh.positions.map { $0.z }.min() ?? 0) - 5.5) < 0.01)
    }

    @Test func aStreetWithoutTerrainIsSkippedAndOneAlongTheRouteIsLeftOut() {
        let street = OSMStreet(kind: .minor, points: [SIMD2(0, 50), SIMD2(60, 50)])
        #expect(StreetMesh.build(streets: [street], railways: [], heightAt: { _, _ in nil }).skipped == 1)

        let route = eastRoute()
        let along = OSMStreet(kind: .minor, points: [SIMD2(10, 1), SIMD2(300, 1)])
        #expect(StreetMesh.build(streets: [along], railways: [], heightAt: { _, _ in 500 }, avoiding: route).mesh.isEmpty)
        let crossing = OSMStreet(kind: .minor, points: [SIMD2(100, -60), SIMD2(100, 60)])
        let cut = StreetMesh.build(streets: [crossing], railways: [], heightAt: { _, _ in 500 }, avoiding: route).mesh
        #expect(!cut.isEmpty)
        // The street runs up to the ride's road (it ends under it) instead of stopping 9 m before it.
        #expect(cut.positions.contains { abs($0.z) < 4 })
    }

    @Test func railwaysHaveBallastAndTwoRailsAndPlatformsHaveWalls() {
        let line = OSMRailway(isPlatform: false, points: [SIMD2(0, 80), SIMD2(60, 80)])
        let rail = StreetMesh.build(streets: [], railways: [line], heightAt: { _, _ in 500 })
        let street = StreetMesh.build(streets: [OSMStreet(kind: .minor, points: [SIMD2(0, 80), SIMD2(60, 80)])], railways: [], heightAt: { _, _ in 500 })
        #expect(rail.mesh.triangleCount > street.mesh.triangleCount * 2)               // ballast plus two rails
        let platform = StreetMesh.build(streets: [], railways: [OSMRailway(isPlatform: true, points: [SIMD2(0, 90), SIMD2(30, 90)])], heightAt: { _, _ in 500 })
        #expect(platform.mesh.positions.contains { abs($0.y - 500.9) < 0.01 })
        #expect(platform.mesh.positions.contains { $0.y < 500.2 })
        #expect(platform.mesh.normals.contains { abs($0.y) < 0.1 })                    // the side walls
    }

    @Test func theParserReadsPriorityRoadAndTownSigns() {
        let json = """
        {"elements":[
          {"type":"node","id":1,"lat":47.00003,"lon":12.0005,"tags":{"traffic_sign":"priority_road"}},
          {"type":"node","id":2,"lat":47.00003,"lon":12.0006,"tags":{"traffic_sign":"DE:306"}},
          {"type":"node","id":3,"lat":47.00003,"lon":12.0007,"tags":{"traffic_sign":"city_limit","name":"Heiligenblut"}},
          {"type":"node","id":4,"lat":47.00003,"lon":12.0008,"tags":{"traffic_sign":"DE:311"}},
          {"type":"node","id":5,"lat":47.00003,"lon":12.0009,"tags":{"traffic_sign":"DE:274[50]"}},
          {"type":"node","id":6,"lat":47.00003,"lon":12.0010,"tags":{"traffic_sign":"DE:3060"}},
          {"type":"node","id":7,"lat":47.00003,"lon":12.0011,"tags":{"traffic_sign":"AT:53.17a;AT:52.10a[30]"}},
          {"type":"node","id":8,"lat":47.00003,"lon":12.0012,"tags":{"traffic_sign":"AT:§ 53:17a"}},
          {"type":"node","id":9,"lat":47.00003,"lon":12.0013,"tags":{"traffic_sign":"AT:52.10a[70]"}}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        let kinds: [SignKind] = data?.signs.map { $0.kind } ?? []
        #expect(kinds == [SignKind.priorityRoad, SignKind.priorityRoad, SignKind.cityLimit, SignKind.cityLimit, SignKind.speedLimit(50),
                         SignKind.cityLimit, SignKind.cityLimit, SignKind.speedLimit(70)])
    }

    @Test func aPriorityRoadSignIsAYellowDiamondAndATownSignAYellowBoard() {
        let route = eastRoute()
        let yellow = ObjectPalette.uv(ObjectPalette.Index.flowerYellow)
        for kind in [SignKind.priorityRoad, SignKind.cityLimit] {
            let built = TrafficSignMesh.build(signs: [OSMSign(position: SIMD2(100, 5), kind: kind)], route: route) { _, _ in 1000 }
            #expect(built.count == 1)
            #expect(built.mesh.triangleCount > 12)
            let hasYellow = built.mesh.uvs.contains { abs($0.x - yellow.x) < 0.001 && abs($0.y - yellow.y) < 0.001 }
            #expect(hasYellow)
        }
    }

    @Test func streetsWithSidewalkTagsGetPavementsOnThoseSides() {
        // A street that runs north from (100, 60) to (100, 160), away from the route; sidewalk on the left only (west, for a northward way).
        let plain = OSMStreet(kind: .minor, points: [SIMD2(100, 60), SIMD2(100, 160)])
        let walked = OSMStreet(kind: .minor, points: [SIMD2(100, 60), SIMD2(100, 160)], sidewalks: SidewalkSides(left: true, right: false))
        let both = OSMStreet(kind: .minor, points: [SIMD2(100, 60), SIMD2(100, 160)], sidewalks: SidewalkSides(left: true, right: true))
        let a = StreetMesh.build(streets: [plain], railways: [], heightAt: { _, _ in 500 })
        let b = StreetMesh.build(streets: [walked], railways: [], heightAt: { _, _ in 500 })
        let c = StreetMesh.build(streets: [both], railways: [], heightAt: { _, _ in 500 })
        #expect(b.mesh.triangleCount > a.mesh.triangleCount)
        #expect(c.mesh.triangleCount > b.mesh.triangleCount)
        // The pavement of the left side lies west of the street's edge (x < 100 - width / 2), the right one east of it.
        let half = Float(StreetKind.minor.width / 2)
        let west = b.mesh.positions.contains { $0.x < 100 - half - 0.5 }
        let east = b.mesh.positions.contains { $0.x > 100 + half + 0.5 }
        #expect(west)
        #expect(!east)
        let eastBoth = c.mesh.positions.contains { $0.x > 100 + half + 0.5 }
        #expect(eastBoth)
    }

    @Test func theParserReadsPiers() {
        let json = """
        {"elements":[
          {"type":"way","id":1,"tags":{"man_made":"pier","width":"2.5"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0003,"lon":12.0}]},
          {"type":"way","id":2,"tags":{"man_made":"pier"},"geometry":[{"lat":47.001,"lon":12.0},{"lat":47.0013,"lon":12.0}]},
          {"type":"way","id":3,"tags":{"man_made":"breakwater"},"geometry":[{"lat":47.002,"lon":12.0},{"lat":47.0023,"lon":12.0}]}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        #expect(data?.piers.count == 2)
        #expect(data?.piers.first?.width == 2.5)
        #expect(data?.piers.last?.width == nil)
        let corridor = [GeoPoint(latitude: 47, longitude: 12), GeoPoint(latitude: 47, longitude: 12.001)]
        let asks = OverpassQuery.detailQuery(corridor: corridor).contains("\"man_made\"=\"pier\"")
        #expect(asks)
    }

    @Test func aPierIsALevelDeckOnPostsOverTheWater() {
        // Land (500 m) up to north 40, then water (498 m).
        let ground: (Double, Double) -> Double? = { _, north in north < 40 ? 500 : 498 }
        let pier = OSMPier(points: [SIMD2(100, 30), SIMD2(100, 70)], width: 2)
        let built = PierMesh.build(piers: [pier], heightAt: ground)
        #expect(built.count == 1 && built.skipped == 0)
        // The posts end 0.9 m over the deck (500.4); out over the water they reach down to 0.3 m under the lake ground (497.7).
        let top = built.mesh.positions.map { $0.y }.max() ?? 0
        let bottom = built.mesh.positions.map { $0.y }.min() ?? 0
        #expect(abs(top - 501.3) < 0.02)
        #expect(bottom < 498 && bottom > 497)
        // The deck is level out over the water: some vertex lies at the deck's top (500.4) with north beyond 50.
        let deckOverWater = built.mesh.positions.contains { abs($0.y - 500.4) < 0.01 && -$0.z > 50 }
        #expect(deckOverWater)
        // A closed way is an area; no terrain means skipped.
        let ring = OSMPier(points: [SIMD2(0, 0), SIMD2(10, 0), SIMD2(10, 10), SIMD2(0, 0)])
        #expect(PierMesh.build(piers: [ring], heightAt: ground).count == 0)
        let blind = PierMesh.build(piers: [pier], heightAt: { _, _ in nil })
        #expect(blind.count == 0 && blind.skipped == 1 && blind.mesh.isEmpty)
    }

    @Test func theParserReadsRailwayBridgesAndTunnels() {
        let json = """
        {"elements":[
          {"type":"way","id":1,"tags":{"railway":"rail","bridge":"yes"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.001}]},
          {"type":"way","id":2,"tags":{"railway":"rail","tunnel":"yes","layer":"-1"},"geometry":[{"lat":47.001,"lon":12.0},{"lat":47.001,"lon":12.001}]},
          {"type":"way","id":3,"tags":{"railway":"rail","layer":"1"},"geometry":[{"lat":47.002,"lon":12.0},{"lat":47.002,"lon":12.001}]},
          {"type":"way","id":4,"tags":{"railway":"rail"},"geometry":[{"lat":47.003,"lon":12.0},{"lat":47.003,"lon":12.001}]},
          {"type":"way","id":5,"tags":{"railway":"rail","bridge":"no"},"geometry":[{"lat":47.004,"lon":12.0},{"lat":47.004,"lon":12.001}]}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        let lines = data?.railways ?? []
        // The way with only a layer tag (no bridge, no tunnel) is still left out.
        #expect(lines.count == 4)
        #expect(lines.map { $0.isBridge } == [true, false, false, false])
        #expect(lines.map { $0.isTunnel } == [false, true, false, false])
    }

    @Test func aRailwayTunnelIsTwoPortalsAndABridgeALevelDeck() {
        let tunnel = OSMRailway(isPlatform: false, points: [SIMD2(0, 80), SIMD2(120, 80)], isBridge: false, isTunnel: true)
        let hill = StreetMesh.build(streets: [], railways: [tunnel], heightAt: { x, _ in 500 + x }, spacing: 6)
        // No ballast over the hill: only the two portals, which stand at the ends (x about 0 and 120).
        #expect(!hill.mesh.isEmpty)
        let middle = hill.mesh.positions.contains { $0.x > 10 && $0.x < 110 }
        #expect(!middle)
        let atStart = hill.mesh.positions.contains { $0.x < 3 }
        let atEnd = hill.mesh.positions.contains { $0.x > 117 }
        #expect(atStart && atEnd)
        // A bridge over a valley: ground 500 at both ends and 440 between; the deck keeps the level of the ends.
        let bridgeLine = OSMRailway(isPlatform: false, points: [SIMD2(0, 80), SIMD2(100, 80)], isBridge: true, isTunnel: false)
        let valley: (Double, Double) -> Double? = { x, _ in (x > 20 && x < 80) ? 440 : 500 }
        let bridge = StreetMesh.build(streets: [], railways: [bridgeLine], heightAt: valley)
        let top = bridge.mesh.positions.map { $0.y }.max() ?? 0
        #expect(top > 500.3 && top < 501.5)
        let inTheValley = bridge.mesh.positions.filter { $0.x > 30 && $0.x < 70 }
        let lowest = inTheValley.map { $0.y }.min() ?? 0
        #expect(lowest > 495 || lowest < 450)                                         // slab at deck level or piers down to the ground, no ballast in the valley
        let railsAtDeck = inTheValley.contains { abs($0.y - 500.37) < 0.01 }
        #expect(railsAtDeck)
    }

    @Test func theFigureAndMapPalettesHaveTheNewColours() {
        for season in [LiveSeason.spring, .summer, .autumn, .winter] {
            #expect(ObjectPalette.colors(season: season).count == ObjectPalette.count)
        }
        #expect(ObjectPalette.Index.platform == 41 && ObjectPalette.Index.roofOrange == 50 && ObjectPalette.Index.blossomRose == ObjectPalette.count - 1)
    }
}

@Suite("Live view: building colours from the map")
struct LiveBuildingColourTests {
    typealias Index = ObjectPalette.Index

    @Test func coloursComeFromNamesAndHexCodes() {
        #expect(BuildingColours.colour("white") != nil)
        #expect(BuildingColours.colour("light_grey") == BuildingColours.colour("grey"))
        #expect(BuildingColours.colour("#ff0000") == SIMD3<Float>(1, 0, 0))
        #expect(BuildingColours.colour("#f00") == SIMD3<Float>(1, 0, 0))
        #expect(BuildingColours.colour("#xyz") == nil)
        #expect(BuildingColours.colour("") == nil && BuildingColours.colour(nil) == nil)
    }

    @Test func tagsPickTheNearestWallAndRoofColour() {
        #expect(BuildingColours.wall(["building:colour": "#c0603a"]) == Index.wallBrick)
        #expect(BuildingColours.wall(["building:colour": "yellow"]) == Index.wallYellow)
        #expect(BuildingColours.wall(["building:colour": "white"]) == Index.wallWhite)
        #expect(BuildingColours.wall(["building:material": "brick"]) == Index.wallBrick)
        #expect(BuildingColours.wall(["building:material": "glass"]) == Index.wallGlass)
        #expect(BuildingColours.wall(["building": "yes"]) == nil)
        #expect(BuildingColours.roof(["roof:colour": "black"]) == Index.roofDark)
        #expect(BuildingColours.roof(["roof:colour": "red"]) == Index.roofRed)
        #expect(BuildingColours.roof(["roof:material": "copper"]) == Index.roofGreen)
        #expect(BuildingColours.roof(["roof:material": "slate"]) == Index.roofDark)
        #expect(BuildingColours.roof([:]) == nil)
    }

    @Test func theParserKeepsTheColoursAndTheMeshUsesThem() {
        let ring: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(12, 0), SIMD2(12, 9), SIMD2(0, 9), SIMD2(0, 0)]
        let building = OverpassParser.building(tags: ["building": "house", "building:colour": "yellow", "roof:colour": "black"], ring: ring)
        #expect(building?.wallPalette == Index.wallYellow && building?.roofPalette == Index.roofDark)
        guard let building, let mesh = BuildingMesh.mesh(building, heightAt: { _, _ in 100 }) else { Issue.record("no mesh"); return }
        #expect(mesh.uvs.contains(ObjectPalette.uv(Index.wallYellow)))
        #expect(mesh.uvs.contains(ObjectPalette.uv(Index.roofDark)))
        #expect(!mesh.uvs.contains(ObjectPalette.uv(Index.roofRed)))
    }

    @Test func winterRoofsAreSnowCoveredAlsoInTheNewColours() {
        let winter = ObjectPalette.colors(season: .winter), summer = ObjectPalette.colors(season: .summer)
        for roof in [Index.roofDark, Index.roofGreen, Index.roofOrange] { #expect(winter[roof] != summer[roof]) }
        #expect(ObjectPalette.colors(season: .summer).count == ObjectPalette.count)
    }
}

@Suite struct CoursePrefetchTests {
    private let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))

    /// A 20 km route going east, a point every kilometre.
    private func longRoute() -> LocalRoute {
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        return LocalRoute(points: (0...20).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 1000 / metersPerDegree) }, frame: frame)
    }

    @Test func aCourseNeedsEveryTileTheSceneCanAskFor() {
        let route = longRoute()
        let tiles = CoursePrefetch.terrainTiles(route: route, frame: frame)
        #expect(Set(tiles).count == tiles.count)
        // The coarse tiles come first, the fine ones after them.
        #expect(tiles.first?.zoom == 10)
        #expect(tiles.last?.zoom == 14)
        // Every spot of the route: the tile under it, its eight neighbours and the east, south and south-east neighbours of those.
        let wanted = Set(tiles)
        for distance in stride(from: 0.0, through: route.totalMeters, by: 250) {
            let p = route.point(at: distance)
            let g = frame.geo(east: p.x, north: p.y)
            for zoom in [10, 12, 14] {
                let centre = TileMath.tile(latitude: g.latitude, longitude: g.longitude, zoom: zoom)
                for dy in -1...1 {
                    for dx in -1...1 {
                        let id = TileID(zoom: zoom, x: centre.x + dx, y: centre.y + dy)
                        #expect(wanted.contains(id))
                        #expect(wanted.contains(id.east) && wanted.contains(id.south) && wanted.contains(id.southEast))
                    }
                }
            }
        }
        // 20 km is about twelve fine tiles long, four rows high (three rows and the one to the south): not hundreds.
        let fine = tiles.filter { $0.zoom == 14 }.count
        #expect(fine > 40 && fine < 110)
    }

    @Test func aRouteOfOnePointNeedsNothing() {
        #expect(CoursePrefetch.terrainTiles(route: LocalRoute(points: [], frame: frame), frame: frame).isEmpty)
    }
}

@Suite struct SceneryDistanceTests {
    private func route(_ points: [SIMD2<Double>]) -> LocalRoute {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
        return LocalRoute(points: points.map { let g = frame.geo(east: $0.x, north: $0.y); return GeoPoint(latitude: g.latitude, longitude: g.longitude) }, frame: frame)
    }

    @Test func aChunkIsNearByTheDistanceOverTheGroundNotAlongTheRoute() {
        let straight = route([SIMD2(0, 0), SIMD2(3000, 0)])
        #expect(SceneryDetail.isNear(route: straight, from: 250, to: 500, rider: SIMD2(100, 0), wasNear: false))
        #expect(!SceneryDetail.isNear(route: straight, from: 250, to: 500, rider: SIMD2(0, 0), wasNear: false))
        // It stays near a little longer than it takes to become near.
        #expect(SceneryDetail.isNear(route: straight, from: 250, to: 500, rider: SIMD2(715, 0), wasNear: true))
        #expect(!SceneryDetail.isNear(route: straight, from: 250, to: 500, rider: SIMD2(715, 0), wasNear: false))
        #expect(!SceneryDetail.isNear(route: straight, from: 250, to: 500, rider: SIMD2(740, 0), wasNear: true))
        // A hairpin: the road comes back 40 m beside the rider 1,900 m later.
        let hairpin = route([SIMD2(0, 0), SIMD2(1000, 0), SIMD2(1000, 40), SIMD2(0, 40)])
        #expect(SceneryDetail.isNear(route: hairpin, from: 1750, to: 2000, rider: SIMD2(100, 0), wasNear: false))
    }

    @Test func piecesFarBehindAreLeftAndNearLegsOfTheRoadAreKept() {
        let straight = route([SIMD2(0, 0), SIMD2(9000, 0)])
        func keeps(_ route: LocalRoute, _ from: Double, _ rider: SIMD2<Double>) -> Bool {
            SceneryDetail.passes(route: route, from: from, to: from + 1000, within: SceneryDetail.mapObjectReach, of: rider)
        }
        #expect(keeps(straight, 0, SIMD2(2000, 0)))
        #expect(!keeps(straight, 0, SIMD2(3000, 0)))
        #expect(!keeps(straight, 7000, SIMD2(3000, 0)))
        // The start of a road that comes back beside itself is still beside the rider after 7 km.
        let hairpin = route([SIMD2(0, 0), SIMD2(4000, 0), SIMD2(4000, 100), SIMD2(0, 100)])
        #expect(keeps(hairpin, 0, SIMD2(1000, 100)))
    }

    @Test(arguments: [(LiveSeason.summer, 800.0), (.summer, 1700.0), (.winter, 1200.0)])
    func theDistantMeshShowsTheSameSceneWithFarFewerTriangles(season: LiveSeason, altitude: Double) throws {
        let straight = route([SIMD2(0, 0), SIMD2(3000, 0)])
        let params = SceneryParams(season: season, latitude: 47, baseHeight: altitude, surface: .asphalt)
        let chunk = try #require(SceneryChunk.build(route: straight, from: 1000, to: 1250, params: params) { _, _ in altitude })
        let near = chunk.objects, far = chunk.distant
        print("chunk triangles, \(season) \(altitude) m: near \(near.triangleCount), distant \(far.triangleCount)")
        // In winter the bare trees keep their branches in both meshes (they are few triangles anyway).
        #expect(Double(far.triangleCount) < Double(near.triangleCount) * (season == .winter ? 0.65 : 0.45))
        #expect(far.positions.count == far.normals.count && far.positions.count == far.uvs.count)
        #expect(far.indices.allSatisfy { Int($0) < far.positions.count })
        // The same extent: nothing is missing at the edges and the trees are as high.
        func extent(_ m: MeshData) -> (SIMD3<Float>, SIMD3<Float>) {
            m.positions.reduce((SIMD3(repeating: .infinity), SIMD3(repeating: -.infinity))) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
        }
        let a = extent(near), b = extent(far)
        #expect(simd_length(a.0 - b.0) < 3 && simd_length(a.1 - b.1) < 3)
        // Posts and signs are the same in both.
        for index in [ObjectPalette.Index.postWhite, ObjectPalette.Index.postRed] {
            let uv = ObjectPalette.uv(index)
            let count = near.uvs.filter { $0 == uv }.count
            #expect(count > 0 && count == far.uvs.filter { $0 == uv }.count)
        }
    }

    @Test func reducedTreesKeepTheOutlineOfTheFullOnes() {
        func size(_ m: MeshData) -> (width: Float, top: Float) {
            ((m.positions.map { abs($0.x) }.max() ?? 0), m.positions.map(\.y).max() ?? 0)
        }
        for seed in UInt64(1)...12 {
            var full = MeshData(), reduced = MeshData()
            PlantMesh.broadleaf(into: &full, base: .zero, height: 10, season: .summer, birch: false, seed: seed, full: true)
            PlantMesh.reducedBroadleaf(into: &reduced, base: .zero, height: 10, season: .summer, birch: false, seed: seed)
            #expect(reduced.triangleCount * 3 < full.triangleCount)
            #expect(abs(size(full).width - size(reduced).width) < 0.9 && abs(size(full).top - size(reduced).top) < 0.9)
            var fullCone = MeshData(), reducedCone = MeshData()
            let turn = Float(seed) * 0.5
            PlantMesh.conifer(into: &fullCone, base: .zero, height: 15, radius: 3, full: true, lower: ObjectPalette.Index.coniferDark, upper: ObjectPalette.Index.coniferLight, rotation: turn)
            PlantMesh.reducedConifer(into: &reducedCone, base: .zero, height: 15, radius: 3, lower: ObjectPalette.Index.coniferDark, upper: ObjectPalette.Index.coniferLight, rotation: turn)
            #expect(reducedCone.triangleCount * 2 < fullCone.triangleCount)
            #expect(abs(size(fullCone).top - size(reducedCone).top) < 0.1)
        }
    }
}

@Suite struct TerrainDetailTests {
    private let tile = TileMath.tile(latitude: 47.1265, longitude: 12.825, zoom: 14)
    private var frame: LocalFrame {
        let centre = TileMath.coordinate(pixelX: Double(tile.x * 256 + 128), pixelY: Double(tile.y * 256 + 128), zoom: 14)
        return LocalFrame(origin: GeoPoint(latitude: centre.latitude, longitude: centre.longitude))
    }
    /// A straight road through the middle of the tile, a little oblique, so that every kind of block border occurs.
    private func route(offsetNorth: Double = 0) -> LocalRoute {
        let ends = [(-3000.0, offsetNorth - 700), (3000.0, offsetNorth + 700)].map { frame.geo(east: $0.0, north: $0.1) }
        return LocalRoute(points: ends.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }, frame: frame)
    }
    /// Rough ground: neighbouring pixels differ by metres.
    private func rough(_ gx: Int, _ gy: Int) -> Float {
        let x = Float(gx & 1023), y = Float(gy & 1023)
        return 1000 + 8 * sin(x * 0.9) + 6 * cos(y * 1.3) + 40 * sin(x * 0.05 + y * 0.03)
    }

    @Test func theGridIsFineNearTheRouteAndCoarserAway() {
        let route = route(), detail = TerrainDetail(route: route, frame: frame, nearStep: 1)
        var seen: Set<Int> = []
        for north in stride(from: -800.0, through: 800, by: 20) {
            for east in stride(from: -800.0, through: 800, by: 20) {
                let geo = frame.geo(east: east, north: north)
                let p = TileMath.pixel(latitude: geo.latitude, longitude: geo.longitude, zoom: 14)
                let step = detail.step(blockX: Int(p.x) / 16, blockY: Int(p.y) / 16)
                let distance = route.distanceToRoute(east: east, north: north, limit: 2000)
                if distance < TerrainDetail.nearReach { #expect(step == 1) }
                else if distance < TerrainDetail.middleReach { #expect(step <= 2) }
                if distance > TerrainDetail.middleReach + 250 { #expect(step == TerrainDetail.farStep) }
                seen.insert(step)
            }
        }
        #expect(seen == [1, 2, 4])
        let coarser = TerrainDetail(route: route, frame: frame, nearStep: 2)
        #expect(coarser.step(blockX: tile.x * 16 + 8, blockY: tile.y * 16 + 8) == 2)
    }

    @Test func theMeshWithSeveralStepsHasNoGapsAndFacesUp() {
        let detail = TerrainDetail(route: route(), frame: frame, nearStep: 1)
        let mesh = TerrainMesh.build(tile: tile, detail: detail, frame: frame, skirt: 0, flipV: true, heightAt: rough)
        // Every edge is used once in each direction by two triangles, except the outline of the tile.
        var edges: [SIMD2<UInt32>: Int] = [:]
        var area: Float = 0
        for t in 0..<mesh.triangleCount {
            let v = (0..<3).map { mesh.indices[3 * t + $0] }
            for k in 0..<3 { edges[SIMD2(v[k], v[(k + 1) % 3]), default: 0] += 1 }
            let a = mesh.positions[Int(v[0])], b = mesh.positions[Int(v[1])], c = mesh.positions[Int(v[2])]
            let flat = ((b.z - a.z) * (c.x - a.x) - (b.x - a.x) * (c.z - a.z)) / 2
            #expect(flat > 0)
            area += flat
        }
        func onOutline(_ i: UInt32, _ j: UInt32) -> Bool {
            let a = mesh.uvs[Int(i)], b = mesh.uvs[Int(j)]
            return (a.x == b.x && (a.x == 0 || a.x == 1)) || (a.y == b.y && (a.y == 0 || a.y == 1))
        }
        var open = 0
        for (edge, count) in edges {
            #expect(count == 1)
            if edges[SIMD2(edge.y, edge.x)] == nil && !onOutline(edge.x, edge.y) { open += 1 }
        }
        #expect(open == 0)
        let full = TerrainMesh.build(tile: tile, step: 256, frame: frame, baseHeight: 0, skirt: 0, flipV: true, heightAt: rough)
        let xs = full.positions.map(\.x), zs = full.positions.map(\.z)
        let expected = ((xs.max() ?? 0) - (xs.min() ?? 0)) * ((zs.max() ?? 0) - (zs.min() ?? 0))
        #expect(abs(area / expected - 1) < 0.001)
    }

    @Test func theSamplerFollowsTheDrawnSurfaceAlsoWhereTheStepChanges() {
        let detail = TerrainDetail(route: route(), frame: frame, nearStep: 1)
        var sampler = TerrainSampler(frame: frame)
        sampler.detail = detail
        for dx in 0...1 { for dy in 0...1 {
            let id = TileID(zoom: 14, x: tile.x + dx, y: tile.y + dy)
            sampler.tiles[id] = HeightTile(id: id, heights: (0..<65_536).map { rough(id.x * 256 + $0 % 256, id.y * 256 + $0 / 256) })
        } }
        let mesh = TerrainMesh.build(tile: tile, detail: detail, frame: frame, skirt: 0, flipV: true, heightAt: rough)
        var worst = 0.0
        for t in 0..<mesh.triangleCount {
            let v = (0..<3).map { mesh.positions[Int(mesh.indices[3 * t + $0])] }
            for weights: SIMD3<Float> in [SIMD3(0.34, 0.33, 0.33), SIMD3(0.9, 0.05, 0.05), SIMD3(0.05, 0.9, 0.05), SIMD3(0.05, 0.05, 0.9)] {
                let p = v[0] * weights.x + v[1] * weights.y + v[2] * weights.z
                guard let h = sampler.nearHeight(east: Double(p.x), north: Double(-p.z)) else { Issue.record("no height"); return }
                worst = max(worst, abs(h - Double(p.y)))
            }
        }
        #expect(worst < 0.05, "the sampler is \(worst) m off the drawn surface")
    }

    @Test func neighbouringTilesMeetAtTheSameHeights() {
        let detail = TerrainDetail(route: route(), frame: frame, nearStep: 1)
        let west = TerrainMesh.build(tile: tile, detail: detail, frame: frame, skirt: 0, flipV: false, heightAt: rough)
        let east = TerrainMesh.build(tile: tile.east, detail: detail, frame: frame, skirt: 0, flipV: false, heightAt: rough)
        func border(_ mesh: MeshData, u: Float) -> [Float: Float] {
            var out: [Float: Float] = [:]
            for i in mesh.positions.indices where mesh.uvs[i].x == u { out[mesh.uvs[i].y] = mesh.positions[i].y }
            return out
        }
        let a = border(west, u: 1), b = border(east, u: 0)
        #expect(a.count > 64 && a == b)
    }

    @Test func theTrianglesAreAFractionOfTheFullGrid() {
        let full = TerrainMesh.build(tile: tile, step: 1, frame: frame, baseHeight: 0, skirt: 25, flipV: true, heightAt: rough).triangleCount
        func count(_ route: LocalRoute) -> Int {
            TerrainMesh.build(tile: tile, detail: TerrainDetail(route: route, frame: frame, nearStep: 1), frame: frame, skirt: 25, flipV: true,
                              heightAt: rough).triangleCount
        }
        let crossed = count(route()), away = count(route(offsetNorth: 5000))
        print("terrain triangles: full \(full), tile with the road \(crossed), tile away from it \(away)")
        #expect(full == 135_168)
        #expect(crossed < full / 2)
        #expect(away == 2 * 64 * 64 + 4 * 256)
    }
}

@Suite struct SunShadowTests {
    private func share(_ time: TimeOfDayChoice, _ weather: WeatherChoice, hour: Double = 12) -> Float {
        SunLight.shadowShare(environment: LiveEnvironment(setting: .summer, time: time, customHour: hour, latitude: 47, weather: weather))
    }

    @Test func shadowsAreStrongAtNoonWeakerInTheEveningAndGoneWithoutSun() {
        let noon = share(.noon, .clear), evening = share(.goldenHour, .clear)
        #expect(noon > 0.5 && noon <= 0.6)
        #expect(evening > 0.2 && evening < noon)
        #expect(share(.custom, .clear, hour: 0) == 0)
        for weather in [WeatherChoice.overcast, .foggy, .rain, .thunderstorm] { #expect(share(.noon, weather) == 0) }
    }

    @Test(arguments: [SIMD3<Float>(0.3, 0.12, 0.95), SIMD3<Float>(0.1, 0.98, 0.2)])
    func facesTowardsTheSunAreSunnyAndFacesAwayAreInTheShade(direction: SIMD3<Float>) {
        let sun = simd_normalize(direction)
        func light(_ normal: SIMD3<Float>) -> Float { max(simd_dot(SunLight.facing(normal: normal, sun: sun), sun), 0) }
        #expect(abs(light(sun) - 1) < 0.001)
        #expect(light(simd_normalize(SIMD3(-sun.x, 0, -sun.z))) == 0)                   // a wall on the far side
        #expect(abs(light(SIMD3(0, 1, 0)) - 1) < 0.001)                                   // a street, also under a low sun
        for step in 0..<24 {
            let angle = Float(step) * .pi / 12, normal = SIMD3<Float>(cos(angle), 0.2, sin(angle))
            #expect(abs(simd_length(SunLight.facing(normal: normal, sun: sun)) - 1) < 0.001)
            #expect(light(normal) <= 1.001)
        }
    }

    @Test func glowAndSunlightOfASunnySurfaceAddUpToItsColour() {
        let colours = ObjectPalette.shadedRGBA(season: .summer, factor: 1), share: Float = 0.4
        let table = ObjectPalette.shadowTable(colours, share: share), row = ObjectPalette.count * 4
        #expect(table.glow.count == 2 * row && table.sunlit.count == 2 * row)
        #expect(Array(table.glow.prefix(row)) == Array(colours.prefix(row)))
        for i in 0..<row where i % 4 != 3 {
            #expect(table.sunlit[i] == 0)
            func light(_ value: UInt8) -> Float { SunLight.linear(Float(value) / 255) }
            #expect(abs(light(table.glow[row + i]) + share * light(table.sunlit[row + i]) - light(colours[i])) < 0.006)
        }
    }

    @Test func aGreyTintBecomesTheSameAmountOfLight() {
        for value in stride(from: Float(0), through: 1, by: 0.05) { #expect(abs(SunLight.tint(SunLight.linear(value)) - value) < 0.0001) }
        #expect(SunLight.linear(0) == 0)
        #expect(abs(SunLight.linear(1) - 1) < 0.0001)
        #expect(abs(SunLight.linear(0.5) - 0.214) < 0.001)
    }
}

@Suite struct CoarseTerrainTests {
    private let tile = TileID(zoom: 12, x: 2000, y: 1350)
    private var frame: LocalFrame {
        let geo = TileMath.coordinate(pixelX: Double(tile.x * 256), pixelY: Double(tile.y * 256), zoom: 12)
        return LocalFrame(origin: GeoPoint(latitude: geo.latitude, longitude: geo.longitude))
    }
    private func hills(_ gx: Int, _ gy: Int) -> Float { 1500 + 300 * sin(Float(gx) * 0.07) * cos(Float(gy) * 0.05) }

    /// The surface triangles over each of the 4 x 4 blocks (skirts are upright and have no area seen from above).
    private func trianglesPerBlock(_ mesh: MeshData) -> [Int] {
        var count = [Int](repeating: 0, count: 16)
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let c = (0..<3).map { mesh.uvs[Int(mesh.indices[t + $0])] }
            let area = (c[1].x - c[0].x) * (c[2].y - c[0].y) - (c[2].x - c[0].x) * (c[1].y - c[0].y)
            guard abs(area) > 1e-9 else { continue }
            let middle = (c[0] + c[1] + c[2]) / 3
            count[Int(middle.y * 4) * 4 + Int(middle.x * 4)] += 1
        }
        return count
    }

    /// The cover of the coarse tile when finer tiles are drawn at these blocks (counted from its north-west corner).
    private func cover(_ blocks: [(Int, Int)]) -> CoarseTerrain.Cover {
        let fine = Set(blocks.map { TileID(zoom: 14, x: tile.x * 4 + $0.0, y: tile.y * 4 + $0.1) })
        return CoarseTerrain.Cover(of: tile) { fine.contains($0) }
    }
    /// The area of each block that is drawn, seen from above (1 = once and completely; skirts are upright and count nothing).
    private func drawnArea(_ mesh: MeshData) -> [Float] {
        var area = [Float](repeating: 0, count: 16)
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let c = (0..<3).map { mesh.uvs[Int(mesh.indices[t + $0])] }
            let size = abs((c[1].x - c[0].x) * (c[2].y - c[0].y) - (c[2].x - c[0].x) * (c[1].y - c[0].y)) / 2
            guard size > 1e-9 else { continue }
            let middle = (c[0] + c[1] + c[2]) / 3
            area[Int(middle.y * 4) * 4 + Int(middle.x * 4)] += size * 16
        }
        return area
    }

    @Test func everyBlockIsDrawnByOneLevelOnly() {
        // Not a rectangle (the road ahead adds single tiles), and one fine tile in the coarse tile to the east.
        let hidden = [(1, 1), (2, 1), (2, 2), (3, 0)]
        let some = cover(hidden + [(4, 0)])
        #expect(some.isDrawn(4, 0) && !some.isDrawn(4, 1) && !some.isDrawn(-1, 0))
        #expect(some != cover(hidden))
        #expect(CoarseTerrain.parent(of: TileID(zoom: 14, x: tile.x * 4 + 3, y: tile.y * 4)) == tile)
        let coarse = CoarseMesh(tile: tile, step: 4, frame: frame, skirt: 100, flipV: false, heightAt: hills)
        let area = drawnArea(coarse.cut(cover: some) { _, _ in 0 })
        for block in 0..<16 {
            let isHidden = hidden.contains { $0.1 * 4 + $0.0 == block }
            #expect(abs(area[block] - (isHidden ? 0 : 1)) < 0.001, "block \(block)")
        }
        #expect(drawnArea(coarse.cut(cover: cover([])) { _, _ in 0 }).allSatisfy { abs($0 - 1) < 0.001 })
        #expect(coarse.cut(cover: CoarseTerrain.Cover(of: tile) { _ in true }) { _, _ in 0 }.isEmpty)
    }

    @Test func theEdgeOfAHoleHasTheHeightsOfTheFineTerrain() {
        func fine(_ gx: Int, _ gy: Int) -> Float { 2000 + 80 * sin(Float(gx) * 0.11) + 60 * cos(Float(gy) * 0.13) }
        let coarse = CoarseMesh(tile: tile, step: 4, frame: frame, skirt: 0, flipV: false, heightAt: hills)
        // A hole in the middle, and a fine tile beyond the west edge.
        let mesh = coarse.cut(cover: cover([(1, 1), (-1, 3)])) { fine($0, $1) }
        var used = Set<Int>(), sewn = 0
        for index in mesh.indices { used.insert(Int(index)) }
        for index in used {
            // Texture coordinates give the place in height pixels of the tile.
            let x = mesh.uvs[index].x * 256, y = mesh.uvs[index].y * 256
            let onHole = (x == 64 || x == 128) && y >= 64 && y <= 128 || (y == 64 || y == 128) && x >= 64 && x <= 128
            let onWest = x == 0 && y >= 192
            guard x == x.rounded(), y == y.rounded() else { continue }
            let gx = tile.x * 256 + Int(x), gy = tile.y * 256 + Int(y)
            if onHole || onWest {
                sewn += 1
                #expect(mesh.positions[index].y == fine(gx * 4, gy * 4))
            } else if Int(x) % 4 == 0, Int(y) % 4 == 0 {
                #expect(mesh.positions[index].y == hills(gx, gy))           // not lowered
            }
        }
        #expect(sewn == 4 * 64 + 65)                                        // one vertex per height pixel
        for t in 0..<mesh.triangleCount { #expect(faceNormal(mesh, t).y > 0) }
    }

    @Test func anEvenSlopeHasTheSameColourUpToTheEdgeOfTheTile() {
        // A slope down to the east: the shading of the first and last pixel columns is that of the middle.
        let env = LiveEnvironment(setting: .summer, time: .noon, customHour: 12, latitude: 47)
        let heights = (0..<65_536).map { 1500 - Float($0 % 256) * 5 }
        var settings = GroundBakeSettings(environment: env, metersPerPixel: 10, noiseOriginX: 0, noiseOriginY: 0, noiseStep: 0, haze: 0)
        func shade(_ pixels: [UInt8], _ x: Int) -> Int { Int(pixels[(100 * 256 + x) * 4 + 1]) }
        let slope = GroundBaker.bake(heights: heights, size: 256, settings: settings)
        #expect(abs(shade(slope, 0) - shade(slope, 1)) <= 3)
        #expect(abs(shade(slope, 255) - shade(slope, 254)) <= 3)
        // Haze that depends on the place: full in the west, none in the east.
        settings.hazeAt = { $0.x < 128 ? 1 : 0 }
        let hazy = GroundBaker.bake(heights: heights, size: 256, settings: settings)
        #expect(shade(hazy, 250) == shade(slope, 250))
        #expect(shade(hazy, 5) != shade(slope, 5))
    }

    @Test func refinedHeightsKeepASlopeAndPassTheRealHeights() {
        // Fine value u lies at (u + 0.5) / 4 - 0.5 height pixels.
        let slope = GroundBaker.refinedHeights((0..<(16 * 16)).map { Float($0 % 16) * 8 + Float($0 / 16) * 4 }, size: 16, factor: 4)
        #expect(slope.count == 64 * 64)
        for y in 8..<56 { for x in 8..<56 {
            let expected = ((Float(x) + 0.5) / 4 - 0.5) * 8 + ((Float(y) + 0.5) / 4 - 0.5) * 4
            #expect(abs(slope[y * 64 + x] - expected) < 0.01)
        } }
        // With three values per pixel the middle one lies on the pixel itself.
        let hills = (0..<(16 * 16)).map { 1000 + 200 * sin(Float($0 % 16)) * cos(Float($0 / 16) * 0.7) }
        let fine = GroundBaker.refinedHeights(hills, size: 16, factor: 3)
        for y in 0..<16 { for x in 0..<16 { #expect(abs(fine[(y * 3 + 1) * 48 + x * 3 + 1] - hills[y * 16 + x]) < 0.01) } }
    }

    @Test func aRefinedTextureHasTheColoursOfThePlainOneAndMoreDetailOnRock() {
        let env = LiveEnvironment(setting: .summer, time: .noon, customHour: 12, latitude: 47)
        let settings = GroundBakeSettings(environment: env, metersPerPixel: 26, noiseOriginX: 0, noiseOriginY: 0, noiseStep: 38, haze: 0)
        let rock = (0..<(64 * 64)).map { 2000 + Float($0 % 64) * 26 }                      // 45 degrees
        let plain = GroundBaker.bake(heights: rock, size: 64, settings: settings)
        let fine = GroundBaker.bakeRefined(heights: rock, size: 64, factor: 4, settings: settings)
        #expect(fine.count == 16 * plain.count)
        #expect(GroundBaker.bakeRefined(heights: rock, size: 64, factor: 1, settings: settings) == plain)
        func mean(_ p: [UInt8], _ c: Int) -> Double { stride(from: c, to: p.count, by: 4).reduce(0.0) { $0 + Double(p[$1]) } / Double(p.count / 4) }
        for channel in 0..<3 { #expect(abs(mean(plain, channel) - mean(fine, channel)) < 12) }
        #expect(CoarseTerrain.textureDetail(distanceToRoute: 0) == 4 && CoarseTerrain.textureDetail(distanceToRoute: 9000) == 2)
    }

    @Test func theMiddleRingHasLittleHazeBesideTheRoute() {
        #expect(CoarseTerrain.middleHaze(full: 0.3, distanceToRoute: 0) < 0.05)
        #expect(CoarseTerrain.middleHaze(full: 0.3, distanceToRoute: 9000) == 0.3)
        #expect(CoarseTerrain.middleHaze(full: 0.3, distanceToRoute: 4000) < CoarseTerrain.middleHaze(full: 0.3, distanceToRoute: 5500))
    }

    @Test func theFarDistanceReachesKilometres() {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
        let ends = [0.0, 5000].map { frame.geo(east: $0, north: 0) }
        let route = LocalRoute(points: ends.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }, frame: frame)
        for north in [500.0, 3000, 8000, 20_000] { #expect(abs(route.farDistance(east: 2530, north: north) - north) < 5) }
        #expect(abs(route.farDistance(east: 9000, north: 0) - 4000) < 10)           // beyond the end of the route
        #expect(route.farDistance(east: 1050, north: 0) <= 55)                      // at most half the spacing too long
        // The exact distance stops at its limit.
        #expect(route.distanceToRoute(east: 2530, north: 20_000) == 24)
    }
}

@Suite struct FarRoadTests {
    private let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))

    private func eastRoute() -> LocalRoute {
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        return LocalRoute(points: (0...8).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }, frame: frame)
    }

    @Test func theRoadQueryAsksForRoadsAroundTheRouteButNotForPaths() {
        let corridor = [GeoPoint(latitude: 47, longitude: 12), GeoPoint(latitude: 47.01, longitude: 12.01)]
        let query = OverpassQuery.roadQuery(corridor: corridor)
        #expect(query.contains("around:1500,47.00000,12.00000,47.01000,12.01000"))
        #expect(query.contains("primary") && query.contains("residential") && query.contains("track"))
        #expect(!query.contains("footway") && !query.contains("path") && !query.contains("service"))
        #expect(query.contains("out geom"))
        #expect(OverpassQuery.roadQuery(corridor: []) == "[out:json];out;")
    }

    @Test func roadsOfTheDistanceStartWhereTheDetailPiecesEnd() {
        let route = eastRoute()
        // One road 100 m from the route (the detail pieces draw it), one 500 m away.
        let near = OSMStreet(kind: .minor, points: [SIMD2(0, 100), SIMD2(400, 100)])
        let far = OSMStreet(kind: .minor, points: [SIMD2(0, 500), SIMD2(400, 500)])
        let onlyNear = StreetMesh.build(streets: [near], railways: [], heightAt: { _, _ in 100 }, avoiding: route, reach: 0, minimumDistance: 285, spacing: 12, drawsWhatIsKnown: true)
        #expect(onlyNear.mesh.isEmpty)
        let farOne = StreetMesh.build(streets: [far], railways: [], heightAt: { _, _ in 100 }, avoiding: route, reach: 0, minimumDistance: 285, spacing: 12, drawsWhatIsKnown: true)
        #expect(!farOne.mesh.isEmpty)
        #expect(farOne.skipped == 0)
        // 12 m pieces: about 34 quads of 2 triangles.
        #expect(farOne.mesh.triangleCount > 40 && farOne.mesh.triangleCount < 100)
    }

    @Test func aRoadIsDrawnAsFarAsTheHeightsAreKnown() {
        let route = eastRoute()
        let far = OSMStreet(kind: .minor, points: [SIMD2(0, 500), SIMD2(400, 500)])
        let half = StreetMesh.build(streets: [far], railways: [], heightAt: { east, _ in east < 200 ? 100 : nil }, avoiding: route, reach: 0,
                                    minimumDistance: 285, spacing: 12, drawsWhatIsKnown: true)
        #expect(!half.mesh.isEmpty)
        #expect(half.skipped == 1)                     // it is built again when more tiles are in
        #expect(half.mesh.positions.allSatisfy { $0.x < 215 })
        let strict = StreetMesh.build(streets: [far], railways: [], heightAt: { east, _ in east < 200 ? 100 : nil }, avoiding: route, reach: 0,
                                      minimumDistance: 285, spacing: 12)
        #expect(strict.mesh.isEmpty && strict.skipped == 1)
    }
}

@Suite struct BuildingDetailTests {
    private func rectangle(x: Double, y: Double, width: Double, depth: Double) -> [SIMD2<Double>] {
        [SIMD2(x, y), SIMD2(x + width, y), SIMD2(x + width, y + depth), SIMD2(x, y + depth), SIMD2(x, y)]
    }

    @Test func housesGetFramesSillsAPlinthAndFloorBands() {
        let building = OSMBuilding(ring: rectangle(x: -6, y: -4, width: 12, depth: 8), wallHeight: 8, roof: .flat)
        let mesh = BuildingMesh.build([building]) { _, _ in 0 }.mesh
        for index in [ObjectPalette.Index.trimLight, ObjectPalette.Index.plinth] { #expect(mesh.uvs.contains(ObjectPalette.uv(index))) }
        #expect(mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.frameWhite)) || mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.shutterBrown)))
        // Nothing looks down and nothing rises above the roof edge of a flat roof (the cornice ends at the wall top).
        for normal in mesh.normals { #expect(normal.y > -0.01) }
        #expect(mesh.positions.map(\.y).max() ?? 0 <= 8.01)
    }

    @Test func someHousesGetShuttersInOneOfThreeColours() {
        var withShutters = 0, without = 0
        var colours = Set<SIMD2<Float>>()
        let shutters = [ObjectPalette.Index.shutterGreen, ObjectPalette.Index.shutterBrown, ObjectPalette.Index.shutterRed].map { ObjectPalette.uv($0) }
        for offset in stride(from: 0.0, to: 120.0, by: 1.0) {
            let building = OSMBuilding(ring: rectangle(x: offset - 6, y: -4, width: 12, depth: 8), wallHeight: 5.5, roof: .gabled)
            let mesh = BuildingMesh.build([building], heightAt: { _, _ in 0 }, chimneys: false).mesh
            let found = shutters.filter { mesh.uvs.contains($0) }
            if found.isEmpty { without += 1 } else { withShutters += 1; colours.formUnion(found) }
        }
        #expect(withShutters > 10 && without > 10)
        #expect(colours.count >= 2)
    }

    @Test func tallBlocksGetNoShutters() {
        let block = OSMBuilding(ring: rectangle(x: -10, y: -8, width: 20, depth: 16), wallHeight: 15, roof: .flat)
        let mesh = BuildingMesh.build([block]) { _, _ in 0 }.mesh
        #expect(!mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.shutterGreen)))
        #expect(!mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.shutterRed)))
    }
}

@Suite struct SceneryDetailTests {
    private func route() -> LocalRoute {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        return LocalRoute(points: (0...16).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }, frame: frame)
    }

    private func flowerColoursIn(_ season: LiveSeason) -> Int {
        let params = SceneryParams(season: season, latitude: 47, baseHeight: 1000, surface: .asphalt)
        guard let chunk = SceneryChunk.build(route: route(), from: 0, to: 800, params: params, heightAt: { _, _ in 1000 }) else { return -1 }
        typealias Index = ObjectPalette.Index
        let flowers = [Index.flowerYellow, Index.flowerPink, Index.flowerWhite, Index.flowerBlue, Index.flowerRed].map { ObjectPalette.uv($0) }
        return flowers.filter { chunk.objects.uvs.contains($0) }.count
    }

    @Test func meadowsCarryFlowersOfSeveralColoursInSummerAndNoneInAutumn() {
        #expect(flowerColoursIn(.summer) >= 2)
        #expect(flowerColoursIn(.autumn) == 0)
    }

    @Test func theNewFlowerColoursAreBrightAndInThePalette() {
        let summer = ObjectPalette.colors(season: .summer)
        #expect(summer.count == ObjectPalette.count)
        let blue = summer[ObjectPalette.Index.flowerBlue], red = summer[ObjectPalette.Index.flowerRed]
        #expect(blue.z > blue.x + 0.2)
        #expect(red.x > red.y + 0.3 && red.x > red.z + 0.3)
    }

    @Test func nearBroadleafCrownsHaveSevenBlobs() {
        var crowns = MeshData(), single = MeshData()
        PlantMesh.broadleaf(into: &crowns, base: .zero, height: 10, season: .summer, birch: false, seed: 5, full: true)
        PlantMesh.broadleaf(into: &single, base: .zero, height: 10, season: .summer, birch: false, seed: 5, full: false)
        #expect(crowns.triangleCount > single.triangleCount + 150)
    }

    @Test func treesAreNotLessDenseWithBushesBesideThem() {
        let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 1000, surface: .asphalt)
        let chunk = SceneryChunk.build(route: route(), from: 0, to: 400, params: params, heightAt: { _, _ in 400 })
        #expect((chunk?.objects.triangleCount ?? 0) > 300)
        #expect(chunk?.objects.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.bush)) == true)
    }
}


@Suite struct JunctionTests {
    private let east = SIMD2<Double>(1, 0), west = SIMD2<Double>(-1, 0), south = SIMD2<Double>(0, -1)

    private func eastRoute() -> LocalRoute {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        return LocalRoute(points: (0...8).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }, frame: frame)
    }

    private func tJunction() -> [JunctionMesh.Arm] {
        [JunctionMesh.Arm(direction: east, halfWidth: 3), JunctionMesh.Arm(direction: west, halfWidth: 3),
         JunctionMesh.Arm(direction: south, halfWidth: 2.75, yields: true, crossing: true)]
    }

    @Test func twoArmsAreNoJunction() {
        #expect(JunctionMesh.shape(arms: Array(tJunction().prefix(2))) == nil)
    }

    @Test func aTJunctionHasRoundedCornersAndEndsAtTheKerbReach() throws {
        let shape = try #require(JunctionMesh.shape(arms: tJunction()))
        // Two rounded corners (five points each) and the straight side along the road.
        #expect(shape.polygon.count == 12)
        #expect(abs(shape.reach[2] - 6) < 0.01)
        #expect(shape.polygon.allSatisfy { hypot($0.x, $0.y) < 12 })
        // The corner of the main road with the side street is pulled out into the grass: no point lies inside the three roads' lines.
        let widest = shape.polygon.map { -$0.y }.max() ?? 0
        #expect(widest > 5.5)
    }

    @Test func theJunctionPatchLiesFlatAndHasAStopLineAndAZebra() {
        var mesh = MeshData()
        #expect(JunctionMesh.add(center: SIMD2(100, 0), arms: tJunction(), palette: ObjectPalette.Index.asphalt, heightAt: { _, _ in 500 }, into: &mesh))
        // 12 triangles for the patch, 2 for the stop line, 4 stripes of 2.
        #expect(mesh.triangleCount == 22)
        #expect(mesh.normals.allSatisfy { $0.y > 0.99 })
        #expect(mesh.positions.allSatisfy { abs($0.y - 500.38) < 0.01 || abs($0.y - 500.41) < 0.01 })
        let white = ObjectPalette.uv(ObjectPalette.Index.postWhite)
        #expect(mesh.uvs.filter { $0 == white }.count == 30)
        #expect(!JunctionMesh.add(center: SIMD2(100, 0), arms: tJunction(), palette: ObjectPalette.Index.asphalt, heightAt: { _, _ in nil }, into: &mesh))
    }

    @Test func aSideStreetRunsUpToTheRidesRoadAndGetsAPatch() {
        let route = eastRoute()
        let side = OSMStreet(kind: .minor, points: [SIMD2(100, -60), SIMD2(100, 0)])
        let result = StreetMesh.build(streets: [side], railways: [], heightAt: { _, _ in 500 }, avoiding: route)
        #expect(result.skipped == 0)
        #expect(result.mesh.positions.contains { abs($0.z) < 1 })
        #expect(result.mesh.positions.contains { abs($0.x - 100) > 3.4 && abs($0.z) > 3.5 })                // the corner flare beside the street
        #expect(result.mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.postWhite)))
        // A street that only runs along the road still gets no patch.
        let along = OSMStreet(kind: .minor, points: [SIMD2(10, 1), SIMD2(300, 1)])
        #expect(StreetMesh.build(streets: [along], railways: [], heightAt: { _, _ in 500 }, avoiding: route).mesh.isEmpty)
    }

    @Test func aStreetEndBesideTheRoutesRoadIsMovedOntoIt() throws {
        let route = eastRoute()
        // The map's road lies 8 m beside the route: the street ends there, short of the ride's road.
        let side = OSMStreet(kind: .minor, points: [SIMD2(100, -60), SIMD2(100, -30), SIMD2(100, -8)])
        let moved = try #require(StreetMesh.snapped([side], route: route).first)
        #expect(abs(moved.points[2].x - 100) < 1e-6 && abs(moved.points[2].y) < 1e-6)
        #expect(moved.points[0] == side.points[0])                                              // far points stay
        #expect(abs(moved.points[1].y + 30) < 1e-6)                                             // beyond the fade
        // A street that runs along the route, and one that ends far away stay as they are.
        let along = OSMStreet(kind: .minor, points: [SIMD2(10, 5), SIMD2(300, 5)])
        let far = OSMStreet(kind: .minor, points: [SIMD2(100, -60), SIMD2(100, -20)])
        #expect(StreetMesh.snapped([along, far], route: route) == [along, far])
        // Two streets that share the end move together.
        let other = OSMStreet(kind: .minor, points: [SIMD2(100, -8), SIMD2(140, -40)])
        let both = StreetMesh.snapped([side, other], route: route)
        #expect(both[0].points[2] == both[1].points[0])
    }

    @Test func aSmoothedRouteLosesItsJogsButKeepsEndsAndLength() {
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        func geo(_ x: Double, _ y: Double) -> GeoPoint { GeoPoint(latitude: 47 + y / 111_195, longitude: 12 + x / metersPerDegree) }
        // Along the road, a sharp jog of 6 m to the side, and on.
        let jog = [geo(0, 0), geo(30, 0), geo(30, 6), geo(60, 6)]
        let raw = LocalRoute(points: jog, frame: frame)
        let soft = LocalRoute(points: jog, frame: frame, smoothing: 3)
        func sharpest(_ r: LocalRoute) -> Double {
            var worst = 0.0
            for i in 1..<(r.east.count - 1) {
                let a = SIMD2(r.east[i] - r.east[i - 1], r.north[i] - r.north[i - 1]), b = SIMD2(r.east[i + 1] - r.east[i], r.north[i + 1] - r.north[i])
                worst = max(worst, abs(atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y)))
            }
            return worst
        }
        #expect(sharpest(soft) < sharpest(raw) * 0.6)
        #expect(abs(soft.totalMeters - raw.totalMeters) < 1e-6)
        #expect(soft.east.count == raw.east.count)
        #expect(abs(soft.east[0] - raw.east[0]) < 1e-9 && abs(soft.north.last! - raw.north.last!) < 1e-9)
        // A straight route does not move.
        let line = [geo(0, 0), geo(90, 0)]
        let straight = LocalRoute(points: line, frame: frame, smoothing: 3)
        #expect(straight.north.allSatisfy { abs($0) < 1e-6 })
    }

    @Test func aSideStreetThatStopsShortOfTheRidesRoadStillGetsAPatch() {
        let route = eastRoute()
        let side = OSMStreet(kind: .minor, points: [SIMD2(100, -60), SIMD2(100, -8)])
        let result = StreetMesh.build(streets: [side], railways: [], heightAt: { _, _ in 500 }, avoiding: route)
        #expect(result.mesh.positions.contains { abs($0.z) < 1 })
        #expect(result.mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.postWhite)))
    }

    @Test func aCrossingStreetGivesOneJunctionWithFourArms() {
        let route = eastRoute()
        let crossing = OSMStreet(kind: .minor, points: [SIMD2(100, -60), SIMD2(100, 60)])
        let one = StreetMesh.build(streets: [crossing], railways: [], heightAt: { _, _ in 500 }, avoiding: route).mesh
        let white = ObjectPalette.uv(ObjectPalette.Index.postWhite)
        // Two arms give way: a stop line (2 triangles) and 4 stripes (8) each; the patch has four rounded corners.
        #expect(one.uvs.filter { $0 == white }.count == 2 * (2 + 8) * 3)
    }

    @Test func streetsThatMeetGetAPatchAndTheNarrowOnesGiveWay() {
        let main = OSMStreet(kind: .secondary, points: [SIMD2(0, 50), SIMD2(30, 50), SIMD2(60, 50)])
        let side = OSMStreet(kind: .minor, points: [SIMD2(30, 50), SIMD2(30, 90)])
        let joined = StreetMesh.build(streets: [main, side], railways: [], heightAt: { _, _ in 500 }).mesh
        let alone = StreetMesh.build(streets: [main], railways: [], heightAt: { _, _ in 500 }).mesh
        #expect(joined.triangleCount > StreetMesh.build(streets: [main], railways: [], heightAt: { _, _ in 500 }).mesh.triangleCount
                + StreetMesh.build(streets: [side], railways: [], heightAt: { _, _ in 500 }).mesh.triangleCount + 10)
        #expect(joined.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.postWhite)))
        #expect(!alone.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.postWhite)))
        // Two footpaths that meet need no patch.
        let a = OSMStreet(kind: .path, points: [SIMD2(0, 50), SIMD2(30, 50), SIMD2(60, 50)])
        let b = OSMStreet(kind: .path, points: [SIMD2(30, 50), SIMD2(30, 90)])
        let paths = StreetMesh.build(streets: [a, b], railways: [], heightAt: { _, _ in 500 }).mesh
        #expect(paths.triangleCount == StreetMesh.build(streets: [a], railways: [], heightAt: { _, _ in 500 }).mesh.triangleCount
                + StreetMesh.build(streets: [b], railways: [], heightAt: { _, _ in 500 }).mesh.triangleCount)
    }

    private func ring(center: SIMD2<Double>, radius: Double) -> [SIMD2<Double>] {
        (0...16).map { SIMD2(center.x + radius * cos(2 * Double.pi * Double($0) / 16), center.y + radius * sin(2 * Double.pi * Double($0) / 16)) }
    }

    @Test func aRoundaboutGetsAnIslandWithAKerbAndGrass() {
        let roundabout = OSMStreet(kind: .minor, points: ring(center: SIMD2(100, 80), radius: 15), isRoundabout: true)
        let mesh = StreetMesh.build(streets: [roundabout], railways: [], heightAt: { _, _ in 500 }).mesh
        #expect(mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.trimLight)))
        #expect(mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.tuft)))
        #expect(mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.bush)))
        // The carriageway is wide (7 m): the ring reaches out to about radius 18.5 from the centre.
        #expect(mesh.positions.contains { hypot($0.x - 100, -$0.z - 80) > 18.0 })
        // The same ring without the tag is only a street.
        let plain = OSMStreet(kind: .minor, points: ring(center: SIMD2(100, 80), radius: 15))
        #expect(!StreetMesh.build(streets: [plain], railways: [], heightAt: { _, _ in 500 }).mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.trimLight)))
    }

    @Test func noIslandWhereTheRidesRoadCrossesTheRoundabout() {
        let route = eastRoute()
        let roundabout = OSMStreet(kind: .minor, points: ring(center: SIMD2(200, 0), radius: 15), isRoundabout: true)
        let mesh = StreetMesh.build(streets: [roundabout], railways: [], heightAt: { _, _ in 500 }, avoiding: route).mesh
        #expect(!mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.trimLight)))
        #expect(StreetMesh.roundabout(OSMStreet(kind: .minor, points: [SIMD2(0, 0), SIMD2(10, 0), SIMD2(10, 10), SIMD2(0, 10), SIMD2(0, 0)], isRoundabout: true)) == nil)
    }

    @Test func theParserMarksRoundabouts() {
        let json = """
        {"elements":[
          {"type":"way","tags":{"highway":"residential","junction":"roundabout"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.001}]},
          {"type":"way","tags":{"highway":"residential"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.001}]}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12)))
        #expect(data?.streets.map(\.isRoundabout) == [true, false])
    }

    @Test func theFarRoadsStayPlainRibbons() {
        let route = eastRoute()
        let main = OSMStreet(kind: .secondary, points: [SIMD2(0, 500), SIMD2(30, 500), SIMD2(60, 500)])
        let side = OSMStreet(kind: .minor, points: [SIMD2(30, 500), SIMD2(30, 540)])
        let far = StreetMesh.build(streets: [main, side], railways: [], heightAt: { _, _ in 100 }, avoiding: route, reach: 0, minimumDistance: 285, spacing: 12,
                                   drawsWhatIsKnown: true).mesh
        #expect(!far.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.postWhite)))
    }
}

@Suite struct WallTextureTests {
    private typealias Index = ObjectPalette.Index
    private let all = [Index.wallWhite, Index.wallWood, Index.wallStone, Index.wallYellow, Index.wallBrick, Index.wallConcrete,
                       Index.wallBeige, Index.wallPink, Index.wallGlass,
                       Index.roofRed, Index.roofOrange, Index.roofBrown, Index.roofGrey, Index.roofDark, Index.roofGreen]

    private func brightness(_ pixels: [UInt8], _ x: Int, _ y: Int, size: Int) -> Double {
        let o = (y * size + x) * 4
        return (Double(pixels[o]) + Double(pixels[o + 1]) + Double(pixels[o + 2])) / (3 * 255)
    }

    @Test func eachWallColourHasAPatternAndThePlasterColoursShareOne() {
        #expect(WallPattern.pattern(forPalette: Index.wallBrick) == .brick)
        #expect(WallPattern.pattern(forPalette: Index.wallStone) == .stone)
        #expect(WallPattern.pattern(forPalette: Index.wallWood) == .wood)
        #expect(WallPattern.pattern(forPalette: Index.wallConcrete) == .concrete)
        #expect(WallPattern.pattern(forPalette: Index.wallGlass) == .glass)
        for plaster in [Index.wallWhite, Index.wallYellow, Index.wallBeige, Index.wallPink] { #expect(WallPattern.pattern(forPalette: plaster) == .plaster) }
    }

    @Test func theTexturesAreOpaqueDeterministicAndNotFlat() {
        let size = 64
        for index in all {
            let a = WallTexture.bake(palette: index, size: size), b = WallTexture.bake(palette: index, size: size)
            #expect(a.count == size * size * 4)
            #expect(a == b)
            #expect(stride(from: 3, to: a.count, by: 4).allSatisfy { a[$0] == 255 })
            let values = (0..<size * size).map { brightness(a, $0 % size, $0 / size, size: size) }
            let mean = values.reduce(0, +) / Double(values.count)
            let deviation = (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot()
            #expect(deviation > 0.015, "pattern \(index) is flat")
        }
    }

    @Test func theTexturesKeepTheBrightnessOfTheirColour() {
        let size = 64
        let colours = ObjectPalette.colors(season: .summer)
        for index in all {
            let pixels = WallTexture.bake(palette: index, size: size)
            let mean = (0..<size * size).map { brightness(pixels, $0 % size, $0 / size, size: size) }.reduce(0, +) / Double(size * size)
            let base = Double(colours[index].x + colours[index].y + colours[index].z) / 3
            #expect(mean > base * 0.6 && mean < base * 1.2, "pattern \(index) mean \(mean) base \(base)")
        }
    }

    @Test func theTexturesRepeatWithoutASeam() {
        let size = 64
        for index in all {
            let pixels = WallTexture.bake(palette: index, size: size)
            var inside = 0.0, seam = 0.0, seamTop = 0.0, insideRows = 0.0
            for y in 0..<size {
                for x in 0..<(size - 1) { inside += abs(brightness(pixels, x, y, size: size) - brightness(pixels, x + 1, y, size: size)) }
                seam += abs(brightness(pixels, size - 1, y, size: size) - brightness(pixels, 0, y, size: size))
            }
            for x in 0..<size {
                for y in 0..<(size - 1) { insideRows += abs(brightness(pixels, x, y, size: size) - brightness(pixels, x, y + 1, size: size)) }
                seamTop += abs(brightness(pixels, x, size - 1, size: size) - brightness(pixels, x, 0, size: size))
            }
            let perInside = inside / Double(size * (size - 1)), perSeam = seam / Double(size)
            let perInsideRows = insideRows / Double(size * (size - 1)), perSeamTop = seamTop / Double(size)
            #expect(perSeam <= perInside * 2 + 0.03, "pattern \(index) has a vertical seam")
            #expect(perSeamTop <= perInsideRows * 2 + 0.03, "pattern \(index) has a horizontal seam")
        }
    }

    @Test func roofsHaveSnowInWinterAndWallsStayTheSame() {
        let size = 64
        func mean(_ index: Int, _ season: LiveSeason) -> Double {
            let pixels = WallTexture.bake(palette: index, size: size, season: season)
            return (0..<size * size).map { brightness(pixels, $0 % size, $0 / size, size: size) }.reduce(0, +) / Double(size * size)
        }
        for index in [Index.roofRed, Index.roofGrey, Index.roofGreen] {
            #expect(WallTexture.size(palette: index) == WallTexture.roofSize)
            #expect(mean(index, .winter) > mean(index, .summer) + 0.2)
        }
        #expect(WallTexture.bake(palette: Index.wallBrick, size: size, season: .winter) == WallTexture.bake(palette: Index.wallBrick, size: size))
    }

    @Test func theColoursOfTheWallsDifferInTheirTexture() {
        #expect(WallTexture.bake(palette: Index.wallBrick, size: 32) != WallTexture.bake(palette: Index.wallStone, size: 32))
        #expect(WallTexture.bake(palette: Index.wallWhite, size: 32) != WallTexture.bake(palette: Index.wallYellow, size: 32))
    }
}

@Suite struct BuildingStoreyTests {
    private func rectangle(x: Double, y: Double, width: Double, depth: Double) -> [SIMD2<Double>] {
        [SIMD2(x, y), SIMD2(x + width, y), SIMD2(x + width, y + depth), SIMD2(x, y + depth), SIMD2(x, y)]
    }

    @Test func housesWithoutTagsGetOneToThreeStoreys() throws {
        var heights = Set<Double>()
        for offset in 0..<60 {
            let ring = rectangle(x: Double(offset) * 3.7, y: Double(offset) * 1.3, width: 12, depth: 9)
            heights.insert(try #require(OverpassParser.building(tags: ["building": "house"], ring: ring)).wallHeight)
        }
        #expect(Set(heights.map { Int(($0 * 10).rounded()) }) == [34, 63, 92])
        // The map's own facts win.
        let ring = rectangle(x: 0, y: 0, width: 12, depth: 9)
        #expect(abs(try #require(OverpassParser.building(tags: ["building": "house", "building:levels": "2"], ring: ring)).wallHeight - 6.3) < 1e-9)
        #expect(try #require(OverpassParser.building(tags: ["building": "house", "height": "7"], ring: ring)).wallHeight == 5.5)
        // Sheds and tiny buildings stay low.
        #expect(abs(try #require(OverpassParser.building(tags: ["building": "yes"], ring: rectangle(x: 0, y: 0, width: 6, depth: 6))).wallHeight - 3.4) < 1e-9)
        #expect(try #require(OverpassParser.building(tags: ["building": "shed"], ring: ring)).wallHeight == 2.6)
    }

    @Test func aTwoStoreyHouseHasWindowsOnBothFloors() {
        let building = OSMBuilding(ring: rectangle(x: -6, y: -4, width: 12, depth: 8), wallHeight: 6.3, roof: .gabled)
        let mesh = BuildingMesh.build([building]) { _, _ in 0 }.mesh
        let windows = [ObjectPalette.uv(ObjectPalette.Index.window), ObjectPalette.uv(ObjectPalette.Index.windowLit)]
        let heights = mesh.positions.indices.filter { windows.contains(mesh.uvs[$0]) }.map { mesh.positions[$0].y }
        let lowRow = heights.contains { (y: Float) in y < 2.5 }, highRow = heights.contains { (y: Float) in y > 4.5 }
        #expect(lowRow && highRow)
        // 6.3 m is exactly two storeys, not one because of rounding.
        let three = OSMBuilding(ring: rectangle(x: -6, y: -4, width: 12, depth: 8), wallHeight: 9.2, roof: .gabled)
        let tall = BuildingMesh.build([three]) { _, _ in 0 }.mesh
        let tallHeights = tall.positions.indices.filter { windows.contains(tall.uvs[$0]) }.map { tall.positions[$0].y }
        let upperRow = tallHeights.contains { (y: Float) in y > 7.5 }
        #expect(upperRow)
    }

    @Test func texturedWallsGoToTheirOwnMeshWithTheSameGeometry() throws {
        let building = OSMBuilding(ring: rectangle(x: -6, y: -4, width: 12, depth: 8), wallHeight: 6.3, roof: .gabled, wallPalette: ObjectPalette.Index.wallBrick)
        let plain = BuildingMesh.build([building], heightAt: { _, _ in 0 }, chimneys: false)
        let textured = BuildingMesh.build([building], heightAt: { _, _ in 0 }, chimneys: false, texturedWalls: true)
        let walls = try #require(textured.walls[ObjectPalette.Index.wallBrick])
        // The slopes of the roof have their own mesh too.
        let roof = try #require(textured.walls.first { $0.key != ObjectPalette.Index.wallBrick })
        #expect(textured.walls.count == 2 && WallPattern.pattern(forPalette: roof.key).isRoof)
        #expect(textured.mesh.triangleCount + walls.triangleCount + roof.value.triangleCount == plain.mesh.triangleCount)
        #expect(!textured.mesh.uvs.contains(ObjectPalette.uv(roof.key)))
        // The tiles have their true size: a triangle covers as many square metres of the texture as of the roof.
        for i in stride(from: 0, to: roof.value.indices.count, by: 3) {
            let k = (0..<3).map { Int(roof.value.indices[i + $0]) }, p = k.map { roof.value.positions[$0] }, t = k.map { roof.value.uvs[$0] * WallTexture.tileMetres }
            let area = simd_length(simd_cross(p[1] - p[0], p[2] - p[0])), a = t[1] - t[0], b = t[2] - t[0], covered = abs(a.x * b.y - a.y * b.x)
            #expect(abs(area - covered) < 0.05 * area + 0.02)
        }
        #expect(!textured.mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.wallBrick)))
        #expect(plain.mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.wallBrick)))
        // The texture coordinates are metres over the tile: the 12 m wall is three tiles wide, the 6.3 m wall plus the gable about 2 high.
        let us: [Float] = walls.uvs.map { $0.x }, vs: [Float] = walls.uvs.map { $0.y }
        #expect((us.max() ?? 0) - (us.min() ?? 0) > 2.9)
        #expect((vs.max() ?? 0) > 1.5 && (vs.max() ?? 0) < 3)
        #expect((vs.min() ?? 0) < 0.1)
        #expect(walls.normals.allSatisfy { $0.y > -0.01 })
    }

    @Test func eachWallColourGetsItsOwnMesh() {
        let a = OSMBuilding(ring: rectangle(x: 0, y: 0, width: 10, depth: 8), wallHeight: 6, roof: .flat, wallPalette: ObjectPalette.Index.wallStone)
        let b = OSMBuilding(ring: rectangle(x: 30, y: 0, width: 10, depth: 8), wallHeight: 6, roof: .flat, wallPalette: ObjectPalette.Index.wallWood)
        let result = BuildingMesh.build([a, b], heightAt: { _, _ in 0 }, texturedWalls: true)
        #expect(Set(result.walls.keys) == [ObjectPalette.Index.wallStone, ObjectPalette.Index.wallWood])
    }
}

@Suite struct WaterOutlineTests {
    private let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))

    private func eastRoute() -> LocalRoute {
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        return LocalRoute(points: (0...8).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }, frame: frame)
    }

    private func rectangle(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [SIMD2<Double>] {
        [SIMD2(x0, y0), SIMD2(x1, y0), SIMD2(x1, y1), SIMD2(x0, y1), SIMD2(x0, y0)]
    }

    @Test func aMultipolygonKeepsItsInnerRingsAsHoles() throws {
        let json = """
        {"elements":[{"type":"relation","tags":{"natural":"water","type":"multipolygon"},"members":[
        {"type":"way","role":"outer","geometry":[{"lat":47.0,"lon":12.0},{"lat":47.0,"lon":12.004},{"lat":47.003,"lon":12.004},{"lat":47.003,"lon":12.0},{"lat":47.0,"lon":12.0}]},
        {"type":"way","role":"inner","geometry":[{"lat":47.001,"lon":12.001},{"lat":47.001,"lon":12.002},{"lat":47.002,"lon":12.002},{"lat":47.002,"lon":12.001},{"lat":47.001,"lon":12.001}]}
        ]}]}
        """
        let data = try #require(OverpassParser.parse(Data(json.utf8), frame: frame))
        let lake = try #require(data.polygons.first)
        #expect(data.polygons.count == 1 && lake.holes.count == 1)
        let island = frame.local(latitude: 47.0015, longitude: 12.0015)
        let shore = frame.local(latitude: 47.0005, longitude: 12.003)
        #expect(!lake.contains(island))
        #expect(lake.contains(shore))
        // The map does not paint the island either.
        var map = LandCoverMap(minEast: -100, minNorth: -100, maxEast: 500, maxNorth: 500, cell: 10)
        map.paint(data)
        #expect(map.landClass(east: island.x, north: island.y) == .unknown)
        #expect(map.landClass(east: shore.x, north: shore.y) == .water)
    }

    @Test func aWaterAreaThatSwallowsTheRoadIsDropped() {
        let route = eastRoute()                              // 400 m along the east axis
        var polygons = [
            OSMPolygon(landClass: .water, ring: rectangle(-50, -30, 450, 30)),            // the road lies in it for 400 m
            OSMPolygon(landClass: .water, ring: rectangle(0, 40, 300, 100)),              // a lake beside the road
            OSMPolygon(landClass: .water, ring: rectangle(100, -200, 140, 200)),          // a river under a 40 m bridge
            OSMPolygon(landClass: .forest, ring: rectangle(-50, -30, 450, 30))            // other classes are left alone
        ]
        let dropped = OverpassParser.dropEngulfing(&polygons, route: route)
        #expect(dropped == 1)
        #expect(polygons.count == 3)
        #expect(polygons.map(\.landClass) == [.water, .water, .forest])
        #expect(polygons[1].ring == rectangle(100, -200, 140, 200))
    }

    @Test func waterTrianglesOutsideTheOutlineAreLeftOut() {
        // An L-shaped outline: the triangle over the notch has its middle outside.
        let ring: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(100, 0), SIMD2(100, 40), SIMD2(40, 40), SIMD2(40, 100), SIMD2(0, 100)]
        let outside: [Int] = [1, 4, 5]                      // (100,0), (40,100), (0,100): its middle (47,67) lies in the notch
        let inside: [Int] = [0, 1, 3]
        #expect(WaterMesh.insideTriangles(outside + inside, ring: ring, holes: []) == inside)
    }
}

@Suite struct UprightBeamTests {
    @Test func anUprightBeamIsASolidPostNotAFlatPlate() {
        var mesh = MeshData()
        mesh.addBeam(from: SIMD3(10, 0, 20), to: SIMD3(10, 0.75, 20), width: 0.09, height: 0.09, paletteIndex: ObjectPalette.Index.postWhite)
        #expect(mesh.triangleCount == 12)
        let xs = mesh.positions.map(\.x), zs = mesh.positions.map(\.z), ys = mesh.positions.map(\.y)
        #expect(abs((xs.max() ?? 0) - (xs.min() ?? 0) - 0.09) < 1e-4)
        #expect(abs((zs.max() ?? 0) - (zs.min() ?? 0) - 0.09) < 1e-4)          // it has depth too (it was a plate with no depth)
        #expect(abs((ys.max() ?? 0) - (ys.min() ?? 0) - 0.75) < 1e-4)
        #expect(mesh.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-4 })
        // A level beam still keeps its horizontal faces level.
        var level = MeshData()
        level.addBeam(from: SIMD3(0, 1, 0), to: SIMD3(2, 1, 0), width: 0.2, height: 0.1, paletteIndex: ObjectPalette.Index.rail)
        let top = level.positions.map(\.y)
        #expect(abs((top.max() ?? 0) - 1.05) < 1e-4 && abs((top.min() ?? 0) - 0.95) < 1e-4)
    }
}

@Suite struct FigurePartsTests {
    private func isUnit(_ mesh: MeshData) -> Bool { mesh.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-3 } }

    @Test func aLimbIsASmoothRoundSurfaceWithNormalsPointingOut() {
        var mesh = MeshData()
        mesh.addLimb(from: SIMD3(0, 0, 0), to: SIMD3(0, 1, 0), radii: [SIMD2(0.1, 0.1), SIMD2(0.12, 0.12), SIMD2(0.08, 0.08)], sides: 12,
                     paletteIndex: ObjectPalette.Index.skin)
        #expect(!mesh.isEmpty)
        #expect(mesh.normals.count == mesh.positions.count && mesh.uvs.count == mesh.positions.count)
        #expect(isUnit(mesh))
        for (position, normal) in zip(mesh.positions, mesh.normals) {
            let radial = SIMD3<Float>(position.x, 0, position.z)
            guard simd_length(radial) > 0.02 else { continue }          // the poles
            #expect(simd_dot(normal, simd_normalize(radial)) > 0.15)
        }
        // Rounded ends reach past the end points by about a radius.
        #expect((mesh.positions.map(\.y).min() ?? 0) < -0.09 && (mesh.positions.map(\.y).max() ?? 0) > 1.07)
        // An open end does not.
        var open = MeshData()
        open.addLimb(from: SIMD3(0, 0, 0), to: SIMD3(0, 1, 0), radii: [SIMD2(0.1, 0.1), SIMD2(0.1, 0.1)], paletteIndex: ObjectPalette.Index.skin, roundA: false, roundB: false)
        #expect(abs((open.positions.map(\.y).min() ?? 1)) < 1e-5)
    }

    @Test func anEllipsoidLiesOnItsSurface() {
        var mesh = MeshData()
        let centre = SIMD3<Float>(1, 2, 3), radii = SIMD3<Float>(0.3, 0.5, 0.2)
        mesh.addEllipsoid(center: centre, radii: radii, paletteIndex: ObjectPalette.Index.skin)
        #expect(isUnit(mesh))
        for p in mesh.positions {
            let q = (p - centre) / radii
            #expect(abs(simd_length(q) - 1) < 1e-3)
        }
        // A helmet shell (sweep under pi) is open below.
        var shell = MeshData()
        shell.addEllipsoid(center: SIMD3(0, 0, 0), radii: SIMD3(1, 1, 1), sweep: 1.6, paletteIndex: ObjectPalette.Index.helmet)
        #expect((shell.positions.map(\.y).min() ?? 0) > -0.1)
    }

    @Test func aRingIsRoundAroundItsAxis() {
        var mesh = MeshData()
        mesh.addRing(center: SIMD3(0, 0.3, 0), axis: SIMD3(1, 0, 0), radius: 0.3, tube: SIMD2(0.02, 0.015), segments: 24, sides: 6, paletteIndex: ObjectPalette.Index.tyre)
        #expect(isUnit(mesh))
        #expect(mesh.triangleCount == 24 * 6 * 2)
        for p in mesh.positions {
            #expect(abs(p.x) <= 0.0151)
            let radius = hypot(p.y - 0.3, p.z)
            #expect(radius > 0.27 && radius < 0.33)
        }
        // The normals of the outer side point away from the axis.
        for (p, n) in zip(mesh.positions, mesh.normals) where hypot(p.y - 0.3, p.z) > 0.32 {
            #expect(simd_dot(n, simd_normalize(SIMD3(0, p.y - 0.3, p.z))) > 0.5)
        }
    }

    @Test func theShadeCoordinateRunsSmoothlyFromLightToDark() {
        let rows = Float(ObjectPalette.shadeRows)
        let towardsLight = ObjectPalette.shadeCoordinate(normal: SIMD3(-0.35, 0.85, 0.40))
        let away = ObjectPalette.shadeCoordinate(normal: SIMD3(0.35, -0.85, -0.40))
        #expect(abs(towardsLight - 0.5 / rows) < 1e-4)
        #expect(abs(away - (rows - 0.5) / rows) < 1e-4)
        let up = ObjectPalette.shadeCoordinate(normal: SIMD3(0, 1, 0)), side = ObjectPalette.shadeCoordinate(normal: SIMD3(0, 0, -1))
        #expect(up < side)
        #expect(ObjectPalette.shadeCoordinate(normal: .zero) == 0.5 / rows)
        #expect(ObjectPalette.figureShadedRGBA(season: .summer).count == ObjectPalette.count * ObjectPalette.shadeRows * 4)
    }

    @Test func theFiguresAreRoundAndDetailed() {
        let rider = RiderMesh.build()
        let runner = RunnerMesh.build(phase: 0.1)
        for mesh in [rider, runner] {
            #expect(mesh.normals.count == mesh.positions.count && mesh.uvs.count == mesh.positions.count)
            #expect(mesh.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-3 })
            #expect(mesh.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
            #expect(mesh.indices.allSatisfy { Int($0) < mesh.positions.count })
            // Left and right are about equally wide (the figure is symmetric across the middle plane).
            let left = mesh.positions.map(\.x).min() ?? 0, rightEdge = mesh.positions.map(\.x).max() ?? 0
            #expect(left < -0.15 && rightEdge > 0.15)
        }
        #expect(runner.triangleCount > 3000)
        // Many different brightnesses: the surfaces are curved, not boxes with six directions.
        let directions = Set(rider.normals.map { SIMD3<Int>(Int(($0.x * 8).rounded()), Int(($0.y * 8).rounded()), Int(($0.z * 8).rounded())) })
        #expect(directions.count > 150)
    }

    @Test func theRunnerKeepsItsFeetNearTheGround() {
        for index in 0..<12 {
            let mesh = RunnerMesh.build(phase: Double(index) / 12)
            #expect((mesh.positions.map(\.y).min() ?? 1) > -0.05)
        }
    }
}

@Suite struct HousesAtTheShoreTests {
    private func square(_ x: Double, _ y: Double, _ size: Double) -> [SIMD2<Double>] {
        [SIMD2(x, y), SIMD2(x + size, y), SIMD2(x + size, y + size), SIMD2(x, y + size), SIMD2(x, y)]
    }

    private func lake() -> OSMPolygon {
        OSMPolygon(landClass: .water, ring: [SIMD2(0, 0), SIMD2(200, 0), SIMD2(200, 100), SIMD2(0, 100), SIMD2(0, 0)])
    }

    private func area(_ mesh: MeshData) -> Double {
        var sum = 0.0
        for t in 0..<mesh.triangleCount {
            let a = mesh.positions[Int(mesh.indices[t * 3])], b = mesh.positions[Int(mesh.indices[t * 3 + 1])], c = mesh.positions[Int(mesh.indices[t * 3 + 2])]
            sum += Double(abs((b.x - a.x) * (c.z - a.z) - (b.z - a.z) * (c.x - a.x))) / 2
        }
        return sum
    }

    @Test func aHouseAtTheShoreIsCutOutOfTheWaterWithAMargin() {
        var data = OSMData()
        data.polygons = [lake()]
        // A boathouse of 12 x 12 m at the east shore, half in the lake.
        let house = square(194, 40, 12)
        let result = WaterMesh.build(data, buildings: [house]) { _, _ in 439 }
        #expect(result.skipped == 0)
        #expect(result.mesh.triangleCount > 0)
        // No water inside the house outline (within the 3 m rows) and none 2 m around it.
        for t in 0..<result.mesh.triangleCount {
            let a = result.mesh.positions[Int(result.mesh.indices[t * 3])], b = result.mesh.positions[Int(result.mesh.indices[t * 3 + 1])]
            let c = result.mesh.positions[Int(result.mesh.indices[t * 3 + 2])]
            let middle = (a + b + c) / 3
            let inside = middle.x > 192 && middle.x < 208 && -middle.z > 38 && -middle.z < 54
            #expect(!inside)
        }
        // The lake without the house is 200 x 100 m; the cut takes about (6 + 6) x (12 + 6) m of it.
        #expect(abs(area(result.mesh) - (20_000 - 8 * 18)) < 400)
    }

    @Test func aLakeWithoutHousesNearItIsUnchanged() {
        var data = OSMData()
        data.polygons = [lake()]
        let plain = WaterMesh.build(data) { _, _ in 439 }
        let far = WaterMesh.build(data, buildings: [square(1000, 1000, 10)]) { _, _ in 439 }
        #expect(far.mesh.triangleCount == plain.mesh.triangleCount)
        #expect(abs(area(far.mesh) - 20_000) < 1)
    }

    @Test func theWaterLevelStaysTheSameAroundTheHouse() {
        var data = OSMData()
        data.polygons = [lake()]
        let result = WaterMesh.build(data, buildings: [square(194, 40, 12)]) { _, _ in 439 }
        #expect(result.mesh.positions.allSatisfy { abs($0.y - 439.25) < 0.01 })
    }

    @Test func aDiagonalShoreIsOneStraightLineAndNotAStaircase() {
        var mesh = MeshData()
        let triangle: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(300, 0), SIMD2(0, 300), SIMD2(0, 0)]
        WaterMesh.addRows(ring: triangle, holes: [], clip: nil, level: 10, uv: ObjectPalette.uv(ObjectPalette.Index.water), mesh: &mesh)
        #expect(mesh.triangleCount > 100)
        // Every corner on the slanted side lies exactly on the line east + north = 300 (a staircase would end each step 1.5 m off it). The
        // top row, whose upper border has no crossing at the very tip, keeps vertical ends and is left out.
        var worst: Float = 0
        for p in mesh.positions where p.x > 0.001 && -p.z > 0.001 && -p.z < 294 { worst = max(worst, abs(p.x + (-p.z) - 300)) }
        #expect(worst < 0.01)
    }

    /// A shore that runs along the strips, with corners between their borders: the area is exact and no corner lies outside the outline.
    @Test func aShoreAlongTheStripsIsFollowedExactly() {
        var ring: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(400, 0)]
        for k in 0...40 { ring.append(SIMD2(400 - Double(k) * 10, 61.3 + 1.4 * sin(Double(k) * 1.7) + Double(k) * 0.13)) }
        let hole = [SIMD2(100, 20.4), SIMD2(150, 21.1), SIMD2(148, 30.7), SIMD2(103, 29.2)]
        var mesh = MeshData()
        WaterMesh.addRows(ring: ring, holes: [hole], clip: nil, level: 10, uv: .zero, mesh: &mesh)
        #expect(abs(area(mesh) - abs(PolygonTriangulator.signedArea(ring)) + abs(PolygonTriangulator.signedArea(hole))) < 1)
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let c = (0..<3).map { mesh.positions[Int(mesh.indices[t + $0])] }, m = c.reduce(.zero, +) / 3, p = SIMD2(Double(m.x), Double(-m.z))
            guard simd_length(simd_cross(c[1] - c[0], c[2] - c[0])) > 0.02 else { continue }           // (a hair on the outline: rounding decides)
            #expect(PolygonTriangulator.contains(ring, p) && !PolygonTriangulator.contains(hole, p))
        }
    }

    @Test func theBedOfALakeIsDrawnLowerButNotItsShore() {
        var map = LandCoverMap(minEast: -100, minNorth: -100, maxEast: 400, maxNorth: 300)
        map.paint(lake())
        func bed(_ east: Double, _ north: Double) -> Double { WaterMesh.bed(at: SIMD2(east, north), east: SIMD2(6.5, 0), south: SIMD2(0, -6.5), map) }
        #expect(bed(100, 50) == WaterMesh.bedDepth && bed(15, 15) == WaterMesh.bedDepth)
        #expect(bed(4, 50) == 0 && bed(100, 97) == 0 && bed(-20, 50) == 0)
    }

    /// The ground beside the road is drawn lower than it is: the foam lies on the water there, and not on the ground that was measured.
    @Test func foamLiesWhereTheWaterIsSeenToEnd() {
        var data = OSMData()
        data.polygons = [lake()]
        func height(_ east: Double, _ north: Double) -> Double? { east < 6 ? 443 : 439 }
        func lowest(_ result: WaterMesh.Result) -> Float { result.shore.positions.filter { $0.z < -20 && $0.z > -80 }.map(\.x).min() ?? 99 }
        let plain = WaterMesh.build(data, heightAt: height), dug = WaterMesh.build(data, heightAt: height, trench: { east, _ in east < 6 ? 5 : 0 })
        #expect(lowest(plain) > 3 && abs(lowest(dug)) < 0.1)
    }

    @Test func aHouseBesideARiverIsCutOutOfIt() {
        var data = OSMData()
        data.waterways = [OSMWaterway(width: 10, points: [SIMD2(0, 0), SIMD2(100, 0)])]
        let house = square(50, 0, 6)
        let plain = WaterMesh.build(data) { _, _ in 300 }
        let cut = WaterMesh.build(data, buildings: [house]) { _, _ in 300 }
        #expect(plain.streams.triangleCount == 2)
        #expect(cut.streams.triangleCount > 2)
        let plainArea = area(plain.streams), cutArea = area(cut.streams)
        #expect(cutArea < plainArea - 20)
        for t in 0..<cut.streams.triangleCount {
            let a = cut.streams.positions[Int(cut.streams.indices[t * 3])], b = cut.streams.positions[Int(cut.streams.indices[t * 3 + 1])]
            let c = cut.streams.positions[Int(cut.streams.indices[t * 3 + 2])]
            let middle = (a + b + c) / 3
            #expect(!(middle.x > 50.5 && middle.x < 59.5 && abs(middle.z) < 6))
        }
    }

    @Test func groundUnderAHouseAtTheShoreIsNotLakeColoured() {
        var map = LandCoverMap(minEast: -100, minNorth: -100, maxEast: 400, maxNorth: 400, cell: 20)
        var data = OSMData()
        data.polygons = [OSMPolygon(landClass: .water, ring: [SIMD2(-100, -100), SIMD2(200, -100), SIMD2(200, 400), SIMD2(-100, 400), SIMD2(-100, -100)])]
        // A house at the shore of the lake, in cells whose middle lies in the water (the lake itself is painted first).
        data.buildings = [OSMBuilding(ring: square(135, 100, 12), wallHeight: 5.5, roof: .gabled)]
        map.paint(data)
        #expect(map.landClass(east: 150, north: 110) == .urban)
        // Far from the house the lake stays a lake.
        #expect(map.landClass(east: 0, north: 300) == .water)
    }
}

@Suite struct SignsAndBarriersTests {
    private let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12))

    private func eastRoute() -> LocalRoute {
        let metersPerDegree = 111_320.0 * cos(47.0 * .pi / 180)
        let points = (0...8).map { GeoPoint(latitude: 47, longitude: 12 + Double($0) * 50 / metersPerDegree) }
        return LocalRoute(points: points, frame: frame)
    }

    private func maxY(_ mesh: MeshData) -> Float { mesh.positions.map { $0.y }.max() ?? 0 }

    @Test func aRailwayAcrossTheRoadIsOneLevelCrossing() {
        let route = eastRoute()
        let across = OSMRailway(isPlatform: false, points: [SIMD2(200, -60), SIMD2(200, 60)])
        let second = OSMRailway(isPlatform: false, points: [SIMD2(205, -60), SIMD2(205, 60)])
        let crossings = LevelCrossingMesh.crossings(railways: [across, second], route: route)
        #expect(crossings.count == 1)
        #expect(abs((crossings.first?.position.x ?? 0) - 200) < 3)
        // Along the road, beside it, a platform and a line that does not reach it: no crossing.
        let along = OSMRailway(isPlatform: false, points: [SIMD2(0, 3), SIMD2(400, 3)])
        let beside = OSMRailway(isPlatform: false, points: [SIMD2(100, 20), SIMD2(100, 80)])
        let platform = OSMRailway(isPlatform: true, points: [SIMD2(300, -60), SIMD2(300, 60)])
        let overhead = OSMRailway(isPlatform: false, points: [SIMD2(250, -60), SIMD2(250, 60)], isBridge: true, isTunnel: false)
        let underground = OSMRailway(isPlatform: false, points: [SIMD2(150, -60), SIMD2(150, 60)], isBridge: false, isTunnel: true)
        #expect(LevelCrossingMesh.crossings(railways: [along, beside, platform, overhead, underground], route: route).isEmpty)
        // A slanted line (45 degrees) crosses too.
        let slanted = OSMRailway(isPlatform: false, points: [SIMD2(100, -40), SIMD2(180, 40)])
        #expect(LevelCrossingMesh.crossings(railways: [slanted], route: route).count == 1)
    }

    @Test func aLevelCrossingHasRailsAndTwoCrossbucks() {
        let route = eastRoute()
        let across = OSMRailway(isPlatform: false, points: [SIMD2(200, -60), SIMD2(200, 60)])
        let crossings = LevelCrossingMesh.crossings(railways: [across], route: route)
        let built = LevelCrossingMesh.build(crossings: crossings, route: route, roadWidth: 6) { _, _ in 1000 }
        #expect(built.count == 1 && built.skipped == 0)
        // The crossbuck posts are 2.4 m high; the signs stand in front of the rails (west of them, the rider comes from the west) on both sides.
        #expect(abs(maxY(built.mesh) - (1000 - 0.05 + LevelCrossingMesh.signHeight)) < 0.1)
        let signSide = built.mesh.positions.filter { $0.y > 1001 }
        let west = signSide.allSatisfy { $0.x < 200 }
        let north = signSide.contains { $0.z < -1 }
        let south = signSide.contains { $0.z > 1 }
        #expect(!signSide.isEmpty)
        #expect(west)
        #expect(north && south)
        // The rails lie close to the ground.
        let low = built.mesh.positions.filter { $0.y < 1000.5 }
        #expect(low.count > 20)
        let blind = LevelCrossingMesh.build(crossings: crossings, route: route, roadWidth: 6) { _, _ in nil }
        #expect(blind.count == 0 && blind.skipped == 1 && blind.mesh.isEmpty)
    }

    @Test func theParserReadsSignsAndBarriers() {
        let json = """
        {"elements":[
          {"type":"node","id":1,"lat":47.00003,"lon":12.0005,"tags":{"highway":"stop"}},
          {"type":"node","id":2,"lat":47.00003,"lon":12.0006,"tags":{"highway":"give_way"}},
          {"type":"node","id":3,"lat":47.00003,"lon":12.0007,"tags":{"traffic_sign":"maxspeed","maxspeed":"50"}},
          {"type":"node","id":4,"lat":47.00003,"lon":12.0008,"tags":{"traffic_sign":"DE:274[30]"}},
          {"type":"node","id":5,"lat":47.00003,"lon":12.0009,"tags":{"traffic_sign":"city_limit"}},
          {"type":"node","id":6,"lat":47.00003,"lon":12.0010,"tags":{"highway":"bus_stop"}},
          {"type":"way","id":7,"tags":{"barrier":"hedge","height":"1.8"},"geometry":[{"lat":47.0001,"lon":12.0},{"lat":47.0001,"lon":12.0003}]},
          {"type":"way","id":8,"tags":{"barrier":"fence"},"geometry":[{"lat":47.0001,"lon":12.0},{"lat":47.0001,"lon":12.0003}]},
          {"type":"way","id":9,"tags":{"barrier":"gate"},"geometry":[{"lat":47.0001,"lon":12.0},{"lat":47.0001,"lon":12.0003}]},
          {"type":"way","id":10,"tags":{"barrier":"wall"},"geometry":[{"lat":47.0001,"lon":12.0},{"lat":47.0001,"lon":12.0003}]}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        #expect(data != nil)
        let kinds: [SignKind] = data?.signs.map { $0.kind } ?? []
        #expect(kinds == [SignKind.stop, SignKind.giveWay, SignKind.speedLimit(50), SignKind.speedLimit(30), SignKind.cityLimit])
        let barrierKinds: [BarrierKind] = data?.barriers.map { $0.kind } ?? []
        #expect(barrierKinds == [BarrierKind.hedge, BarrierKind.fence, BarrierKind.wall])
        #expect(data?.barriers.first?.height == 1.8)
    }

    @Test func theDetailQueryAsksForSignsAndBarriersNearTheRoadOnly() {
        let corridor = [GeoPoint(latitude: 47, longitude: 12), GeoPoint(latitude: 47, longitude: 12.001)]
        let detail = OverpassQuery.detailQuery(corridor: corridor)
        #expect(detail.contains("node[\"traffic_sign\"](around:60,"))
        #expect(detail.contains("\"barrier\"~") && detail.contains("hedge"))
        let land = OverpassQuery.query(south: 46.99, west: 11.99, north: 47.01, east: 12.01, withBuildings: false)
        #expect(!land.contains("traffic_sign") && !land.contains("barrier"))
    }

    @Test func aSignStandsBesideTheRoadAndLooksBackAlongTheRoute() {
        let route = eastRoute()
        // On the road itself: it is moved out to 3.8 m from the middle.
        let sign = OSMSign(position: SIMD2(100, 2), kind: .speedLimit(50))
        let result = TrafficSignMesh.build(signs: [sign, sign], route: route) { _, _ in 1000 }
        #expect(result.count == 1)                                  // the same sign twice is drawn once
        #expect(result.skipped == 0)
        #expect(result.mesh.triangleCount > 20)
        #expect(result.mesh.positions.allSatisfy { abs($0.z) > 3.3 })
        #expect(abs(maxY(result.mesh) - (1000 - 0.05 + TrafficSignMesh.faceHeight + 0.4)) < 0.01)
        // The red ring faces the rider, who comes from the west and looks east.
        let red = ObjectPalette.uv(ObjectPalette.Index.postRed)
        var faces = 0
        for t in 0..<result.mesh.triangleCount where result.mesh.uvs[Int(result.mesh.indices[t * 3])] == red {
            faces += 1
            #expect(result.mesh.normals[Int(result.mesh.indices[t * 3])].x < -0.5)
        }
        #expect(faces > 10)
    }

    @Test func farSignsAndSignsWithoutTerrainAreLeftOut() {
        let route = eastRoute()
        let far = OSMSign(position: SIMD2(100, 80), kind: .stop)
        #expect(TrafficSignMesh.build(signs: [far], route: route) { _, _ in 1000 }.count == 0)
        let near = OSMSign(position: SIMD2(100, 5), kind: .giveWay)
        let none = TrafficSignMesh.build(signs: [near], route: route) { _, _ in nil }
        #expect(none.count == 0 && none.skipped == 1 && none.mesh.isEmpty)
        let stop = TrafficSignMesh.build(signs: [OSMSign(position: SIMD2(100, 5), kind: .stop)], route: route) { _, _ in 1000 }
        #expect(stop.count == 1 && stop.mesh.triangleCount > 30)
        let way = TrafficSignMesh.build(signs: [near], route: route) { _, _ in 1000 }
        #expect(way.count == 1 && way.mesh.triangleCount > 15)
    }

    @Test func everyDigitOfTheFontHasFiveRows() {
        for digit in "0123456789STOP" {
            let rows: [UInt8] = TrafficSignMesh.font[digit] ?? []
            #expect(rows.count == 5)
            let valid = rows.allSatisfy { (row: UInt8) in row < 8 && row > 0 }
            #expect(valid)
        }
    }

    @Test func aFenceHasPostsAndRailsAndFollowsTheGround() {
        let line: [SIMD2<Double>] = [SIMD2(100, 20), SIMD2(130, 20)]
        let flat = BarrierMesh.build(barriers: [OSMBarrier(kind: .fence, points: line)]) { _, _ in 500 }
        #expect(flat.count == 1 && flat.skipped == 0)
        #expect(abs(maxY(flat.mesh) - 501.1) < 0.01)                 // the posts, 1.1 m high
        let slope = BarrierMesh.build(barriers: [OSMBarrier(kind: .fence, points: line)]) { east, _ in 500 + east * 0.1 }
        #expect(abs(maxY(slope.mesh) - 514.1) < 0.01)                // 13 m higher at the far end
        let tall = BarrierMesh.build(barriers: [OSMBarrier(kind: .fence, points: line, height: 2.0)]) { _, _ in 500 }
        #expect(abs(maxY(tall.mesh) - 502.0) < 0.01)
    }

    @Test func aHedgeAndAWallAreBoxesOfTheirOwnWidth() {
        let line: [SIMD2<Double>] = [SIMD2(100, 20), SIMD2(130, 20)]
        let hedge = BarrierMesh.build(barriers: [OSMBarrier(kind: .hedge, points: line)]) { _, _ in 500 }
        #expect(abs(maxY(hedge.hedges) - 501.3) < 0.01)
        let zs = hedge.hedges.positions.map { $0.z }
        #expect(abs(((zs.max() ?? 0) - (zs.min() ?? 0)) - 0.9) < 0.01)
        let wall = BarrierMesh.build(barriers: [OSMBarrier(kind: .wall, points: line)]) { _, _ in 500 }
        #expect(abs(maxY(wall.mesh) - 501.0) < 0.01)
        let wallZs = wall.mesh.positions.map { $0.z }
        #expect(abs(((wallZs.max() ?? 0) - (wallZs.min() ?? 0)) - 0.4) < 0.01)
        #expect(wall.mesh.triangleCount < hedge.hedges.triangleCount + 1)
    }

    @Test func barriersOnTheRoadAreLeftOutAndMissingTerrainIsCounted() {
        let route = eastRoute()
        let onRoad = OSMBarrier(kind: .hedge, points: [SIMD2(50, 0), SIMD2(150, 0)])
        #expect(!BarrierMesh.build(barriers: [onRoad]) { _, _ in 500 }.hedges.isEmpty)
        #expect(BarrierMesh.build(barriers: [onRoad], heightAt: { _, _ in 500 }, avoiding: route).hedges.isEmpty)
        let beside = OSMBarrier(kind: .hedge, points: [SIMD2(50, 8), SIMD2(150, 8)])
        #expect(!BarrierMesh.build(barriers: [beside], heightAt: { _, _ in 500 }, avoiding: route).hedges.isEmpty)
        let blind = BarrierMesh.build(barriers: [beside]) { _, _ in nil }
        #expect(blind.hedges.isEmpty && blind.skipped == 1 && blind.count == 0)
    }

    @Test func theParserReadsPowerLinesLiftsCliffsAndRocks() {
        let json = """
        {"elements":[
          {"type":"way","id":1,"tags":{"power":"line"},"geometry":[{"lat":47.0003,"lon":12.0},{"lat":47.0003,"lon":12.001}]},
          {"type":"way","id":2,"tags":{"power":"minor_line"},"geometry":[{"lat":47.0003,"lon":12.0},{"lat":47.0003,"lon":12.001}]},
          {"type":"way","id":3,"tags":{"power":"cable"},"geometry":[{"lat":47.0003,"lon":12.0},{"lat":47.0003,"lon":12.001}]},
          {"type":"way","id":4,"tags":{"aerialway":"chair_lift"},"geometry":[{"lat":47.0003,"lon":12.0},{"lat":47.0010,"lon":12.001}]},
          {"type":"way","id":5,"tags":{"aerialway":"station"},"geometry":[{"lat":47.0003,"lon":12.0},{"lat":47.0010,"lon":12.001}]},
          {"type":"way","id":6,"tags":{"natural":"cliff"},"geometry":[{"lat":47.0003,"lon":12.0},{"lat":47.0003,"lon":12.0004}]},
          {"type":"node","id":7,"lat":47.0002,"lon":12.0002,"tags":{"natural":"rock"}},
          {"type":"node","id":8,"lat":47.0002,"lon":12.0003,"tags":{"natural":"stone"}},
          {"type":"node","id":9,"lat":47.0002,"lon":12.0004,"tags":{"natural":"peak"}}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        #expect(data != nil)
        let kinds: [WireKind] = data?.wires.map { $0.kind } ?? []
        #expect(kinds == [WireKind.powerHigh, WireKind.powerLow, WireKind.lift])
        #expect(data?.cliffs.count == 1)
        #expect(data?.boulders.count == 2)
        let corridor = [GeoPoint(latitude: 47, longitude: 12), GeoPoint(latitude: 47, longitude: 12.001)]
        let detail = OverpassQuery.detailQuery(corridor: corridor)
        #expect(detail.contains("\"power\"~") && detail.contains("aerialway") && detail.contains("\"cliff\"") && detail.contains("(rock|stone)"))
        #expect(detail.contains("around:900,"))
    }

    @Test func aPowerLineHasPolesAndCablesThatSag() {
        let line: [SIMD2<Double>] = [SIMD2(100, 30), SIMD2(160, 30)]
        let low = WireMesh.build(wires: [OSMWire(kind: .powerLow, points: line)]) { _, _ in 500 }
        #expect(low.count == 1 && low.skipped == 0)
        #expect(abs(maxY(low.mesh) - (500 - 0.05 + 9 + 0.05)) < 0.01)            // the pole tops
        // The middle of a 60 m span hangs 1.2 m below the arm (at 508.35).
        let middle = low.mesh.positions.filter { abs($0.x - 130) < 0.5 && $0.z < -29 && $0.z > -31 && $0.y > 500 + 8 - 3 && $0.y < 500 + 8.3 }
        #expect(!middle.isEmpty)
        let hanging = middle.map { $0.y }.min() ?? 0
        #expect(hanging > 506.9 && hanging < 507.4)
        let high = WireMesh.build(wires: [OSMWire(kind: .powerHigh, points: line)]) { _, _ in 500 }
        #expect(abs(maxY(high.mesh) - (500 - 0.05 + 24 + 0.05)) < 0.01)
        #expect(high.mesh.triangleCount > low.mesh.triangleCount)
        let blind = WireMesh.build(wires: [OSMWire(kind: .lift, points: line)]) { east, _ in east < 120 ? 500 : nil }
        #expect(blind.mesh.isEmpty && blind.skipped == 1 && blind.count == 0)
    }

    @Test func polesStayOffTheRoadButTheCablesCrossIt() {
        let route = eastRoute()
        let across: [SIMD2<Double>] = [SIMD2(100, -40), SIMD2(100, 1)]
        let onRoad = WireMesh.build(wires: [OSMWire(kind: .powerLow, points: across)], heightAt: { _, _ in 500 }, avoiding: route)
        // The pole at (100, 1) is left out, the one at (100, -40) stays: its top is the highest point, the other end only has the cable.
        #expect(onRoad.mesh.triangleCount > 24)
        let nearRoadTops = onRoad.mesh.positions.filter { $0.z > -3 && $0.z < 0 && $0.y > 508.9 }
        #expect(nearRoadTops.isEmpty)
        let farTops = onRoad.mesh.positions.filter { $0.z > 39 && $0.z < 41 && $0.y > 508.9 }
        #expect(!farTops.isEmpty)
    }

    @Test func theParserTellsCabinsChairsAndDragLiftsApart() {
        let json = """
        {"elements":[
          {"type":"way","id":1,"tags":{"aerialway":"cable_car"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.001,"lon":12.001}]},
          {"type":"way","id":2,"tags":{"aerialway":"gondola"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.002,"lon":12.001}]},
          {"type":"way","id":3,"tags":{"aerialway":"chair_lift"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.003,"lon":12.001}]},
          {"type":"way","id":4,"tags":{"aerialway":"drag_lift"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.004,"lon":12.001}]}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12)))
        let carriers: [LiftCarrier] = data?.wires.map { $0.carrier } ?? []
        #expect(carriers == [LiftCarrier.cabin, LiftCarrier.cabin, LiftCarrier.chair, LiftCarrier.none])
    }

    private static let liftWay: [SIMD2<Double>] = (0...6).map { SIMD2(Double($0) * 100, 300) }

    private func lift(_ carrier: LiftCarrier, way: [SIMD2<Double>] = Self.liftWay, avoiding route: LocalRoute? = nil,
                      heightAt: (Double, Double) -> Double? = { east, _ in 500 + east / 2 }) throws -> LiftLine {
        try #require(WireMesh.build(wires: [OSMWire(kind: .lift, points: way, carrier: carrier)], heightAt: heightAt, avoiding: route).lifts.first)
    }

    @Test func cabinsAndChairsHangOnTheCablesOfALift() throws {
        let bare = WireMesh.build(wires: [OSMWire(kind: .lift, points: Self.liftWay)]) { _, _ in 500 }
        let cabins = WireMesh.build(wires: [OSMWire(kind: .lift, points: Self.liftWay, carrier: .cabin)]) { _, _ in 500 }
        // They move, so they are not in the fixed mesh; a drag lift and a power line carry nothing.
        #expect(bare.lifts.isEmpty && cabins.lifts.count == 1)
        #expect(cabins.mesh.triangleCount == bare.mesh.triangleCount)
        #expect(WireMesh.build(wires: [OSMWire(kind: .powerLow, points: Self.liftWay, carrier: .cabin)]) { _, _ in 500 }.lifts.isEmpty)
        // About 1,200 m of cable: a cabin every 70 m, a chair every 28 m; a very long lift has no more than the limit.
        #expect(try lift(.cabin, heightAt: { _, _ in 500 }).count == 17)
        #expect(try lift(.chair, heightAt: { _, _ in 500 }).count == 43)
        #expect(try lift(.chair, way: (0...30).map { SIMD2(Double($0) * 100, 300) }).count == LiftLine.limit)
        #expect(!LiftLine.mesh(.cabin).isEmpty && LiftLine.mesh(.chair).positions.allSatisfy { $0.y <= 0.05 })
    }

    @Test func aCabinRidesUpOnTheRightAndDownOnTheLeft() throws {
        let line = try lift(.cabin)
        let time = Double(line.length) / LiftLine.speed(.cabin)
        // The way runs east and uphill, so right is south (+z); a carrier that looks along -z is turned by -90 degrees to look east.
        let up = line.place(0, at: time * 0.25), down = line.place(0, at: time * 0.75)
        #expect(abs(up.position.x - 300) < 5 && abs(down.position.x - 300) < 5)
        #expect(up.position.z > -300 && down.position.z < -300)
        #expect(abs(abs(up.position.z - down.position.z) - 2.4) < 0.1)
        #expect(abs(up.yaw + .pi / 2) < 0.05 && abs(down.yaw - .pi / 2) < 0.05)
        // On the cable: 8.35 m over the ground at the poles, a little less between them.
        #expect(up.position.y - (500 + up.position.x / 2) < 8.6 && up.position.y - (500 + up.position.x / 2) > 5.5)
    }

    @Test(arguments: [LiftCarrier.cabin, .chair]) func aLiftRunsEvenlyAndWithoutJumps(carrier: LiftCarrier) throws {
        let line = try lift(carrier)
        let step = 1.0 / 30, metres = Float(LiftLine.speed(carrier) * step)
        var last = line.place(3, at: 0)
        for frame in 1...Int(Double(line.length) / LiftLine.speed(carrier) / step) {
            let here = line.place(3, at: Double(frame) * step)
            #expect(simd_distance(here.position, last.position) < metres * 1.05)
            last = here
        }
        // One round later it is where it was, and every carrier follows the one before it.
        #expect(simd_distance(last.position, line.place(3, at: 0).position) < metres * 2)
        let gap = Double(line.length) / Double(line.count) / LiftLine.speed(carrier)
        #expect(simd_distance(line.place(4, at: 10).position, line.place(3, at: 10 + gap).position) < 0.05)
    }

    @Test func aCabinThatWouldHangInTheGroundOrOverTheRoadIsHidden() throws {
        let hill: (Double, Double) -> Double? = { east, _ in east > 230 && east < 270 ? 508 : 500 }
        let line = try lift(.cabin, heightAt: hill)
        let time = Double(line.length) / LiftLine.speed(.cabin)
        let places = stride(from: 0.0, to: time, by: 0.5).map { line.place(0, at: $0) }
        #expect(places.filter { $0.position.x > 235 && $0.position.x < 265 }.allSatisfy { !$0.isFree })
        #expect(places.filter { $0.position.x < 200 || $0.position.x > 300 }.allSatisfy { $0.isFree })
    }

    @Test func neighbouringPiecesBringTheSameLift() throws {
        let line = try lift(.cabin), again = try lift(.cabin, heightAt: { east, _ in 500.4 + east / 2 })
        #expect(line.isSameLift(as: again))
        #expect(try !line.isSameLift(as: lift(.chair)))
        #expect(try !line.isSameLift(as: lift(.cabin, way: Self.liftWay.map { $0 + SIMD2(0, 200) })))
    }

    @Test func aCliffIsARockFaceOnTheDropSideAndRocksAreBoulders() {
        let edge: [SIMD2<Double>] = [SIMD2(100, 20), SIMD2(130, 20)]
        let result = CliffMesh.build(cliffs: [OSMCliff(points: edge)], boulders: []) { _, _ in 500 }
        #expect(result.count == 1 && result.skipped == 0)
        #expect(abs(maxY(result.mesh) - 500.3) < 0.01)
        let low = result.mesh.positions.map { $0.y }.min() ?? 0
        #expect(low < 496.6 && low > 493.4)                                            // 3.5 to 6.5 m deep
        let zs = result.mesh.positions.map { $0.z }
        #expect(abs((zs.min() ?? 0) - (-20)) < 0.01)                                   // the edge
        #expect(abs((zs.max() ?? 0) - (-18.8)) < 0.01)                                 // the drop is to the right (south) of a way that runs east
        #expect(CliffMesh.depth(at: SIMD2(100, 20)) == CliffMesh.depth(at: SIMD2(100, 20)))
        let route = eastRoute()
        let onRoad = CliffMesh.build(cliffs: [OSMCliff(points: [SIMD2(50, 1), SIMD2(150, 1)])], boulders: [], heightAt: { _, _ in 500 }, avoiding: route)
        #expect(onRoad.mesh.isEmpty)
        let rocks = CliffMesh.build(cliffs: [], boulders: [OSMBoulder(position: SIMD2(100, 20)), OSMBoulder(position: SIMD2(100, 1))],
                                    heightAt: { _, _ in 500 }, avoiding: route)
        #expect(rocks.count == 1 && rocks.mesh.triangleCount > 10)                      // the rock on the road is left out
        let blind = CliffMesh.build(cliffs: [], boulders: [OSMBoulder(position: SIMD2(100, 20))]) { _, _ in nil }
        #expect(blind.mesh.isEmpty && blind.skipped == 1)
    }

    @Test func theParserReadsStreetFurnitureAndCrops() {
        let json = """
        {"elements":[
          {"type":"node","id":1,"lat":47.00003,"lon":12.0005,"tags":{"highway":"street_lamp"}},
          {"type":"node","id":2,"lat":47.00003,"lon":12.0006,"tags":{"amenity":"bench"}},
          {"type":"node","id":3,"lat":47.00003,"lon":12.0007,"tags":{"highway":"bus_stop"}},
          {"type":"node","id":4,"lat":47.00003,"lon":12.0008,"tags":{"highway":"traffic_signals"}},
          {"type":"node","id":5,"lat":47.00003,"lon":12.0009,"tags":{"amenity":"cafe"}},
          {"type":"way","id":6,"tags":{"landuse":"vineyard"},"geometry":[{"lat":47.001,"lon":12.0},{"lat":47.001,"lon":12.001},{"lat":47.002,"lon":12.001},{"lat":47.002,"lon":12.0},{"lat":47.001,"lon":12.0}]},
          {"type":"way","id":7,"tags":{"landuse":"orchard"},"geometry":[{"lat":47.003,"lon":12.0},{"lat":47.003,"lon":12.001},{"lat":47.004,"lon":12.001},{"lat":47.004,"lon":12.0},{"lat":47.003,"lon":12.0}]},
          {"type":"way","id":8,"tags":{"landuse":"farmland"},"geometry":[{"lat":47.005,"lon":12.0},{"lat":47.005,"lon":12.001},{"lat":47.006,"lon":12.001},{"lat":47.006,"lon":12.0},{"lat":47.005,"lon":12.0}]}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        #expect(data != nil)
        let kinds: [FurnitureKind] = data?.furniture.map { $0.kind } ?? []
        #expect(kinds == [FurnitureKind.lamp, FurnitureKind.bench, FurnitureKind.busStop, FurnitureKind.trafficSignal])
        let crops: [CropKind?] = data?.polygons.map { $0.crop } ?? []
        #expect(crops == [CropKind.vineyard, CropKind.orchard, nil])
        let corridor = [GeoPoint(latitude: 47, longitude: 12), GeoPoint(latitude: 47, longitude: 12.001)]
        let detail = OverpassQuery.detailQuery(corridor: corridor)
        #expect(detail.contains("street_lamp") && detail.contains("bench|") && detail.contains("orchard|vineyard"))
    }

    @Test func theParserReadsPicnicTablesSheltersAndFountains() {
        let json = """
        {"elements":[
          {"type":"node","id":1,"lat":47.00003,"lon":12.0005,"tags":{"leisure":"picnic_table"}},
          {"type":"node","id":2,"lat":47.00003,"lon":12.0006,"tags":{"amenity":"shelter"}},
          {"type":"node","id":3,"lat":47.00003,"lon":12.0007,"tags":{"amenity":"fountain"}},
          {"type":"node","id":4,"lat":47.00003,"lon":12.0008,"tags":{"amenity":"drinking_water"}}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        let kinds: [FurnitureKind] = data?.furniture.map { $0.kind } ?? []
        #expect(kinds == [FurnitureKind.picnicTable, FurnitureKind.shelter, FurnitureKind.fountain, FurnitureKind.fountain])
        let corridor = [GeoPoint(latitude: 47, longitude: 12), GeoPoint(latitude: 47, longitude: 12.001)]
        let detail = OverpassQuery.detailQuery(corridor: corridor)
        let asksForTables = detail.contains("picnic_table")
        let asksForShelters = detail.contains("bench|shelter|fountain|drinking_water")
        #expect(asksForTables)
        #expect(asksForShelters)
    }

    @Test func theParserReadsBollardsAndGates() {
        let json = """
        {"elements":[
          {"type":"node","id":1,"lat":47.00003,"lon":12.0005,"tags":{"barrier":"bollard"}},
          {"type":"node","id":2,"lat":47.00003,"lon":12.0006,"tags":{"barrier":"lift_gate"}},
          {"type":"node","id":3,"lat":47.00003,"lon":12.0007,"tags":{"barrier":"gate"}},
          {"type":"node","id":4,"lat":47.00003,"lon":12.0008,"tags":{"barrier":"cattle_grid"}}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        let kinds: [FurnitureKind] = data?.furniture.map { $0.kind } ?? []
        #expect(kinds == [FurnitureKind.bollard, FurnitureKind.gate, FurnitureKind.gate])
        let corridor = [GeoPoint(latitude: 47, longitude: 12), GeoPoint(latitude: 47, longitude: 12.001)]
        let asks = OverpassQuery.detailQuery(corridor: corridor).contains("bollard|gate|lift_gate|swing_gate")
        #expect(asks)
    }

    @Test func bollardsAndGatesAreBuiltBesideTheRoad() {
        let route = eastRoute()
        let bollard = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 5), kind: .bollard)], route: route) { _, _ in 1000 }
        #expect(bollard.count == 1 && abs(maxY(bollard.mesh) - (1000 - 0.05 + 0.9)) < 0.01)
        let gate = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 5), kind: .gate)], route: route) { _, _ in 1000 }
        #expect(gate.count == 1)
        // The open boom reaches above the post: 1.1 m hinge + 2.4 m.
        #expect(maxY(gate.mesh) > 1000 - 0.05 + 3.4)
    }

    @Test func theParserReadsGuidepostsAndInformationBoards() {
        let json = """
        {"elements":[
          {"type":"node","id":1,"lat":47.00003,"lon":12.0005,"tags":{"tourism":"information","information":"guidepost"}},
          {"type":"node","id":2,"lat":47.00003,"lon":12.0006,"tags":{"tourism":"information","information":"board"}},
          {"type":"node","id":3,"lat":47.00003,"lon":12.0007,"tags":{"tourism":"information","information":"map"}},
          {"type":"node","id":4,"lat":47.00003,"lon":12.0008,"tags":{"tourism":"information","information":"office"}},
          {"type":"node","id":5,"lat":47.00003,"lon":12.0009,"tags":{"tourism":"viewpoint"}}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        let kinds: [FurnitureKind] = data?.furniture.map { $0.kind } ?? []
        #expect(kinds == [FurnitureKind.guidepost, FurnitureKind.infoBoard, FurnitureKind.infoBoard])
        let corridor = [GeoPoint(latitude: 47, longitude: 12), GeoPoint(latitude: 47, longitude: 12.001)]
        let asks = OverpassQuery.detailQuery(corridor: corridor).contains("guidepost|board|map")
        #expect(asks)
    }

    @Test func guidepostsAndBoardsAreBuiltBesideTheRoad() {
        let route = eastRoute()
        let post = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 5), kind: .guidepost)], route: route) { _, _ in 1000 }
        #expect(post.count == 1 && abs(maxY(post.mesh) - (1000 - 0.05 + 2.3)) < 0.01)
        let board = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 5), kind: .infoBoard)], route: route) { _, _ in 1000 }
        #expect(board.count == 1 && abs(maxY(board.mesh) - (1000 - 0.05 + 2.1)) < 0.01)
        // A guidepost is a post with plates: more than a bare post (10 triangles).
        #expect(post.mesh.triangleCount >= 30)
    }

    @Test func theParserReadsWasteBasketsAndBicycleRacks() {
        let json = """
        {"elements":[
          {"type":"node","id":1,"lat":47.00003,"lon":12.0005,"tags":{"amenity":"waste_basket"}},
          {"type":"node","id":2,"lat":47.00003,"lon":12.0006,"tags":{"amenity":"bicycle_parking"}},
          {"type":"node","id":3,"lat":47.00003,"lon":12.0007,"tags":{"amenity":"recycling"}}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        let kinds: [FurnitureKind] = data?.furniture.map { $0.kind } ?? []
        #expect(kinds == [FurnitureKind.wasteBasket, FurnitureKind.bikeRack])
        let corridor = [GeoPoint(latitude: 47, longitude: 12), GeoPoint(latitude: 47, longitude: 12.001)]
        let asks = OverpassQuery.detailQuery(corridor: corridor).contains("waste_basket|bicycle_parking")
        #expect(asks)
    }

    @Test func wasteBasketsAndBicycleRacksAreBuiltBesideTheRoad() {
        let route = eastRoute()
        let bin = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 5), kind: .wasteBasket)], route: route) { _, _ in 1000 }
        #expect(bin.count == 1 && abs(maxY(bin.mesh) - (1000 - 0.05 + 1.2)) < 0.01)
        let rack = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 5), kind: .bikeRack)], route: route) { _, _ in 1000 }
        #expect(rack.count == 1 && abs(maxY(rack.mesh) - (1000 - 0.05 + 0.85 + 0.025)) < 0.01)
        // Five loops of three beams, 12 triangles a beam.
        #expect(rack.mesh.triangleCount >= 5 * 3 * 8)
    }

    @Test func picnicTablesSheltersAndFountainsAreBuiltBesideTheRoad() {
        let route = eastRoute()
        let spots: [FurnitureKind] = [.picnicTable, .shelter, .fountain]
        for kind in spots {
            let result = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 8), kind: kind)], route: route) { _, _ in 1000 }
            #expect(result.count == 1 && result.skipped == 0)
            #expect(result.mesh.triangleCount > 10)
        }
        let shelter = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 8), kind: .shelter)], route: route) { _, _ in 1000 }
        #expect(abs(maxY(shelter.mesh) - (1000 - 0.05 + 2.42)) < 0.01)
        let table = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 8), kind: .picnicTable)], route: route) { _, _ in 1000 }
        #expect(abs(maxY(table.mesh) - (1000 - 0.05 + 0.77)) < 0.01)
    }

    @Test func streetFurnitureStandsBesideTheRoadAndFacesIt() {
        let route = eastRoute()
        let spots: [FurnitureKind] = [.lamp, .bench, .busStop, .trafficSignal]
        for kind in spots {
            let result = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 5), kind: kind)], route: route) { _, _ in 1000 }
            #expect(result.count == 1 && result.skipped == 0)
            #expect(result.mesh.triangleCount > 10)
        }
        let lamp = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 5), kind: .lamp)], route: route) { _, _ in 1000 }
        #expect(abs(maxY(lamp.mesh) - (1000 - 0.05 + FurnitureMesh.lampHeight)) < 0.01)
        // The arm reaches over the road: the lamp head lies nearer to the route (north 0) than the post (north 5).
        let nearest = lamp.mesh.positions.map { abs($0.z) }.min() ?? 99
        #expect(nearest < 4.0)
        let signal = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 5), kind: .trafficSignal)], route: route) { _, _ in 1000 }
        #expect(abs(maxY(signal.mesh) - (1000 - 0.05 + FurnitureMesh.signalHeight)) < 0.01)
        let far = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 80), kind: .bench)], route: route) { _, _ in 1000 }
        #expect(far.count == 0)
        let blind = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 5), kind: .bench)], route: route) { _, _ in nil }
        #expect(blind.count == 0 && blind.skipped == 1 && blind.mesh.isEmpty)
    }

    private func field(_ crop: CropKind?, east: Double, north: Double, size: Double) -> OSMPolygon {
        OSMPolygon(landClass: .farmland, ring: [SIMD2(east, north), SIMD2(east + size, north), SIMD2(east + size, north + size),
                                                SIMD2(east, north + size), SIMD2(east, north)], crop: crop)
    }

    @Test func aVineyardGetsRowsAndAnOrchardGetsTreesInRows() {
        let route = eastRoute()
        let vineyard = field(.vineyard, east: 100, north: 30, size: 60)
        let rows = CropMesh.rows(of: vineyard, spacing: CropMesh.vineSpacing)
        #expect(rows.count >= 20 && rows.count <= 32)                              // 60 m across at 2.2 m
        #expect(rows.allSatisfy { $0.count >= 2 })
        let vines = CropMesh.build(fields: [vineyard], heightAt: { _, _ in 500 }, avoiding: route)
        #expect(vines.count == 1 && vines.skipped == 0)
        #expect(abs(maxY(vines.mesh) - 501.9) < 0.1)                               // the posts
        let orchard = CropMesh.build(fields: [field(.orchard, east: 100, north: 30, size: 60)], heightAt: { _, _ in 500 }, avoiding: route)
        #expect(orchard.count == 1)
        #expect(maxY(orchard.mesh) > 502.5)                                        // the crowns
        #expect(orchard.mesh.triangleCount > 100)
        // Where there are too many rows the far ones are missing, in whatever order the map has the fields; vines take no trees away.
        let fields = [field(.vineyard, east: 100, north: 60, size: 80), field(.orchard, east: 200, north: 80, size: 60), field(.orchard, east: 200, north: 10, size: 60)]
        let capped = CropMesh.build(fields: fields, heightAt: { _, _ in 500 }, avoiding: route, maxPieces: 40, maxTrees: 20)
        let inOrchards = capped.mesh.positions.filter { $0.x > 190 }
        #expect(!inOrchards.isEmpty && inOrchards.allSatisfy { $0.z > -75 })
        #expect(capped.mesh.positions.contains { $0.x < 185 })
        // Nothing beyond the reach; bare trees in winter, with stems and branches and no leaves.
        let long = CropMesh.build(fields: [field(.orchard, east: 100, north: 30, size: 400)], heightAt: { _, _ in 500 }, avoiding: route)
        #expect(long.mesh.positions.allSatisfy { $0.z > -154 })
        let winter = CropMesh.build(fields: [fields[2]], heightAt: { _, _ in 500 }, avoiding: route, season: .winter)
        #expect(maxY(winter.mesh) > 502.5 && winter.mesh.uvs.allSatisfy { $0 == ObjectPalette.uv(ObjectPalette.Index.trunk) })
        // Plain farmland has no rows, a field far from the route is not built, and one on the road is cut by the clearance.
        #expect(CropMesh.build(fields: [field(nil, east: 100, north: 30, size: 60)], heightAt: { _, _ in 500 }, avoiding: route).mesh.isEmpty)
        #expect(CropMesh.build(fields: [field(.vineyard, east: 100, north: 600, size: 60)], heightAt: { _, _ in 500 }, avoiding: route).mesh.isEmpty)
        let blind = CropMesh.build(fields: [vineyard], heightAt: { _, _ in nil }, avoiding: route)
        #expect(blind.mesh.isEmpty && blind.skipped > 0 && blind.count == 0)
    }

    @Test func theParserReadsLandmarks() {
        let json = """
        {"elements":[
          {"type":"node","id":1,"lat":47.0001,"lon":12.0005,"tags":{"historic":"wayside_cross"}},
          {"type":"node","id":2,"lat":47.0001,"lon":12.0006,"tags":{"historic":"wayside_shrine"}},
          {"type":"node","id":3,"lat":47.0001,"lon":12.0007,"tags":{"man_made":"mast","height":"62 m"}},
          {"type":"node","id":4,"lat":47.0001,"lon":12.0008,"tags":{"man_made":"chimney"}},
          {"type":"node","id":5,"lat":47.0001,"lon":12.0009,"tags":{"man_made":"water_tower"}},
          {"type":"node","id":6,"lat":47.0001,"lon":12.0010,"tags":{"man_made":"summit_cross"}},
          {"type":"node","id":7,"lat":47.0001,"lon":12.0011,"tags":{"man_made":"surveillance"}}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        #expect(data != nil)
        let kinds: [LandmarkKind] = data?.landmarks.map { $0.kind } ?? []
        #expect(kinds == [LandmarkKind.cross, LandmarkKind.shrine, LandmarkKind.tower, LandmarkKind.chimney, LandmarkKind.waterTower, LandmarkKind.cross])
        #expect(data?.landmarks[2].height == 62)
        let corridor = [GeoPoint(latitude: 47, longitude: 12), GeoPoint(latitude: 47, longitude: 12.001)]
        let detail = OverpassQuery.detailQuery(corridor: corridor)
        #expect(detail.contains("wayside_cross") && detail.contains("water_tower") && detail.contains("around:900,"))
    }

    @Test func theParserReadsWindTurbinesLighthousesAndWindmills() {
        let json = """
        {"elements":[
          {"type":"node","id":1,"lat":47.0001,"lon":12.0005,"tags":{"power":"generator","generator:source":"wind","height":"95"}},
          {"type":"node","id":2,"lat":47.0001,"lon":12.0006,"tags":{"power":"generator","generator:source":"solar"}},
          {"type":"node","id":3,"lat":47.0001,"lon":12.0007,"tags":{"man_made":"lighthouse"}},
          {"type":"node","id":4,"lat":47.0001,"lon":12.0008,"tags":{"man_made":"windmill"}},
          {"type":"node","id":5,"lat":47.0001,"lon":12.0009,"tags":{"power":"generator"}}
        ]}
        """
        let data = OverpassParser.parse(Data(json.utf8), frame: frame)
        let kinds: [LandmarkKind] = data?.landmarks.map { $0.kind } ?? []
        #expect(kinds == [LandmarkKind.windTurbine, LandmarkKind.lighthouse, LandmarkKind.windmill])
        #expect(data?.landmarks.first?.height == 95)
        let corridor = [GeoPoint(latitude: 47, longitude: 12), GeoPoint(latitude: 47, longitude: 12.001)]
        let detail = OverpassQuery.detailQuery(corridor: corridor)
        let asksForTurbines = detail.contains("generator:source")
        let asksForLighthouses = detail.contains("lighthouse|windmill")
        #expect(asksForTurbines)
        #expect(asksForLighthouses)
    }

    @Test func aWindTurbineHasATowerANacelleAndThreeBlades() {
        let route = eastRoute()
        let turbine = LandmarkMesh.build(landmarks: [OSMLandmark(position: SIMD2(100, 400), kind: .windTurbine, height: 60)], route: route) { _, _ in 500 }
        #expect(turbine.count == 1 && turbine.skipped == 0)
        // The hub is at 60 m, the blades are 30 m long: at least one points more than half way up whatever the angle, none higher than the tip.
        let top = maxY(turbine.mesh)
        #expect(top > 500 - 0.05 + 60 + 14 && top < 500 - 0.05 + 60 + 31)
        // Three blades of two beams, a nacelle and a tower: well more than a bare tower.
        let tower = LandmarkMesh.build(landmarks: [OSMLandmark(position: SIMD2(100, 400), kind: .tower)], route: route) { _, _ in 500 }
        #expect(turbine.mesh.triangleCount > tower.mesh.triangleCount)
        // Not on the road.
        #expect(LandmarkMesh.build(landmarks: [OSMLandmark(position: SIMD2(100, 2), kind: .windTurbine)], route: route) { _, _ in 500 }.count == 0)
    }

    @Test func aLighthouseAndAWindmillHaveTheirHeights() {
        let route = eastRoute()
        let lighthouse = LandmarkMesh.build(landmarks: [OSMLandmark(position: SIMD2(100, 400), kind: .lighthouse, height: 30)], route: route) { _, _ in 500 }
        #expect(lighthouse.count == 1)
        #expect(abs(maxY(lighthouse.mesh) - (500 - 0.05 + 30 + 3)) < 0.01)                 // the roof cone is 3 m high
        let mill = LandmarkMesh.build(landmarks: [OSMLandmark(position: SIMD2(100, 400), kind: .windmill)], route: route) { _, _ in 500 }
        #expect(mill.count == 1)
        let top = maxY(mill.mesh)
        #expect(top > 500 - 0.05 + 11 && top < 500 - 0.05 + 18.5)                          // the tower is 10 m, the sails 9 m long
    }

    @Test func spinningRotorsAreSeparateMeshesAroundTheirHub() {
        let route = eastRoute()
        let landmarks = [OSMLandmark(position: SIMD2(100, 400), kind: .windTurbine, height: 60), OSMLandmark(position: SIMD2(300, 400), kind: .windmill),
                         OSMLandmark(position: SIMD2(500, 400), kind: .tower)]
        let still = LandmarkMesh.build(landmarks: landmarks, route: route) { _, _ in 500 }
        let spinning = LandmarkMesh.build(landmarks: landmarks, route: route, spinning: true) { _, _ in 500 }
        #expect(still.rotors.isEmpty)
        // One rotor for the turbine, one for the windmill, none for the tower; the body and the rotors together are what stood still before.
        #expect(spinning.count == 3 && spinning.rotors.count == 2)
        let rotorTriangles = spinning.rotors.reduce(0) { $0 + $1.mesh.triangleCount }
        #expect(rotorTriangles > 0)
        #expect(spinning.mesh.triangleCount + rotorTriangles == still.mesh.triangleCount)
        // The blades are built around the origin and the hub is where the old blades hung: 60 m up, 2.6 m in front of the tower.
        let turbine = spinning.rotors[0]
        #expect(abs(turbine.pivot.y - (500 - 0.05 + 60)) < 0.001)
        #expect(abs(simd_length(SIMD2(turbine.pivot.x - 100, turbine.pivot.z + 400)) - 2.6) < 0.001)
        let reach = turbine.mesh.positions.map { simd_length($0) }.max() ?? 0
        #expect(reach > 14 && reach < 31)                                        // blades of 30 m, none beyond the tip
        // Nothing of the turbine's body reaches higher than the nacelle any more (alone, so that the tower of the third landmark is not counted).
        let alone = LandmarkMesh.build(landmarks: [landmarks[0]], route: route, spinning: true) { _, _ in 500 }
        #expect(maxY(alone.mesh) < 500 - 0.05 + 60 + 1.5)
    }

    @Test func aRotorTurnsClockwiseAsSeenFromTheFront() {
        // A windmill looking north (forward = +z in scene coordinates, right = +x); its first sail starts 0.35 rad from straight up towards the right.
        var body = MeshData()
        let spec = LandmarkMesh.buildBody(into: &body, base: .zero, facing: SIMD2(0, 1), kind: .windmill, height: 10)
        #expect(spec != nil)
        guard let spec else { return }
        #expect(simd_length(spec.right - SIMD3(1, 0, 0)) < 1e-5 && simd_length(spec.forward - SIMD3(0, 0, 1)) < 1e-5)
        var blades = MeshData()
        LandmarkMesh.addRotor(into: &blades, centre: .zero, right: spec.right, blades: spec.blades, length: spec.length, phase: spec.phase, chord: spec.chord,
                              thickness: spec.thickness, paletteIndex: spec.paletteIndex)
        let rotor = LandmarkMesh.Rotor(pivot: spec.centre, axis: -spec.forward, radiansPerSecond: 0.5, mesh: blades)
        // The sail tip of the first sail, then the same sail built a little later in its turn (phase + 0.1): turning the rotor by 0.1 rad must give it.
        func tip(phase: Float) -> SIMD3<Float> {
            var m = MeshData()
            LandmarkMesh.addRotor(into: &m, centre: .zero, right: spec.right, blades: 1, length: spec.length, phase: phase, chord: 0.01, thickness: 0.01, paletteIndex: spec.paletteIndex)
            return m.positions.max { simd_length($0) < simd_length($1) } ?? .zero
        }
        let before = tip(phase: spec.phase)
        let after = tip(phase: spec.phase + 0.1)
        let turned = simd_quatf(angle: 0.1, axis: rotor.axis).act(before)
        #expect(simd_length(turned - after) < 0.05 * spec.length * 0.1 + 0.05)
        #expect(after.x > before.x)                                              // the sail moves towards the right: clockwise from the front
    }

    @Test func rotorSpeedsAreSlowAndDifferFromPlaceToPlace() {
        var turbines = Set<Float>()
        for i in 0..<40 {
            let speed = LandmarkMesh.rotorSpeed(kind: .windTurbine, base: SIMD3(Float(i) * 37, 0, Float(i) * 91))
            #expect(speed >= 0.95 && speed <= 1.7)                               // 9 to 16 turns a minute
            turbines.insert(speed)
            let mill = LandmarkMesh.rotorSpeed(kind: .windmill, base: SIMD3(Float(i) * 37, 0, Float(i) * 91))
            #expect(mill >= 0.32 && mill <= 0.62)
        }
        #expect(turbines.count > 3)
        #expect(LandmarkMesh.rotorSpeed(kind: .lighthouse, base: .zero) == 0)
    }

    @Test func landmarksStandWhereTheMapPutsThemAndSmallOnesFaceTheRoad() {
        let route = eastRoute()
        func built(_ landmark: OSMLandmark) -> LandmarkMesh.Result {
            LandmarkMesh.build(landmarks: [landmark], route: route) { _, _ in 500 }
        }
        let cross = built(OSMLandmark(position: SIMD2(100, 6), kind: .cross))
        #expect(cross.count == 1 && abs(maxY(cross.mesh) - (500 - 0.05 + 2.4)) < 0.01)
        let shrine = built(OSMLandmark(position: SIMD2(100, 6), kind: .shrine))
        #expect(shrine.count == 1 && shrine.mesh.triangleCount > 20)
        // A small thing far from the route is not drawn; a big one is, wherever it stands.
        #expect(built(OSMLandmark(position: SIMD2(100, 200), kind: .cross)).count == 0)
        let mast = built(OSMLandmark(position: SIMD2(100, 400), kind: .tower, height: 62))
        #expect(mast.count == 1 && abs(maxY(mast.mesh) - (500 - 0.05 + 62)) < 0.01)
        let chimney = built(OSMLandmark(position: SIMD2(100, 400), kind: .chimney))
        #expect(abs(maxY(chimney.mesh) - (500 - 0.05 + 40)) < 0.01)
        let water = built(OSMLandmark(position: SIMD2(100, 400), kind: .waterTower))
        #expect(maxY(water.mesh) > 500 + 24)
        // Never on the road, and not without terrain.
        #expect(built(OSMLandmark(position: SIMD2(100, 2), kind: .tower)).count == 0)
        let blind = LandmarkMesh.build(landmarks: [OSMLandmark(position: SIMD2(100, 400), kind: .tower)], route: route) { _, _ in nil }
        #expect(blind.count == 0 && blind.skipped == 1 && blind.mesh.isEmpty)
    }
}

@Suite struct FinishGateTests {
    private let centre = SIMD3<Float>(100, 20, 50)

    /// A road going east (the rider's right is +z) with a cross slope: the left edge lower, the right edge higher.
    private func gate() -> MeshData {
        var mesh = MeshData()
        FinishGate.build(into: &mesh, centre: centre, along: SIMD2(1, 0), halfRoad: 3, leftY: 19.8, rightY: 20.3, slopeAlong: 0, leftFoot: 18, rightFoot: 19)
        return mesh
    }

    private func triangles(_ mesh: MeshData, colour: Int) -> [Int] {
        let uv = ObjectPalette.uv(colour)
        return (0..<mesh.triangleCount).filter { simd_length(mesh.uvs[Int(mesh.indices[$0 * 3])] - uv) < 1e-5 }
    }

    private func height(_ mesh: MeshData, _ triangle: Int) -> Float { mesh.positions[Int(mesh.indices[triangle * 3])].y }

    @Test func theBannerHangsHighEnoughOnTwoPostsBesideTheRoad() {
        let mesh = gate()
        #expect(!mesh.isEmpty)
        let top = mesh.positions.map { $0.y }.max() ?? 0
        #expect(abs(top - (20 + FinishGate.clearance + FinishGate.bannerHeight + 0.5)) < 0.01)      // the posts stand a little above the banner
        // The posts reach down to the ground beside the road (the left one is lower), and stand outside the road on both sides.
        let bottom = mesh.positions.map { $0.y }.min() ?? 0
        #expect(abs(bottom - (18 - 0.3)) < 0.01)
        let zs = mesh.positions.map { $0.z }
        let offset = FinishGate.postOffset(halfRoad: 3)
        #expect((zs.min() ?? 0) < 50 - offset && (zs.max() ?? 0) > 50 + offset)
        #expect(offset > 3 + 1)
        // The banner is at least as wide as the text with a margin.
        #expect(FinishGate.bannerWidth(halfRoad: 3) >= FinishGate.textWidth + 1.5)
    }

    @Test func theLettersAndTheStripsFaceTheOncomingRider() {
        let mesh = gate()
        // Above the road's clearance only the banner has white faces: the letters and the chequered strips. They all look back along the road (-x).
        let white = triangles(mesh, colour: ObjectPalette.Index.postWhite).filter { height(mesh, $0) > 24 }
        #expect(white.count > 100)                                                    // six letters of 8 to 12 pixels, and the strips
        #expect(white.allSatisfy { faceNormal(mesh, $0).x < 0 })
        // The letters lie on the banner: between its two ends.
        let half = FinishGate.bannerWidth(halfRoad: 3) / 2
        for t in white {
            for corner in 0..<3 {
                let p = mesh.positions[Int(mesh.indices[t * 3 + corner])]
                #expect(p.z >= 50 - half - 0.001 && p.z <= 50 + half + 0.001)
                #expect(p.y >= 20 + FinishGate.clearance - 0.001 && p.y <= 20 + FinishGate.clearance + FinishGate.bannerHeight + 0.001)
            }
        }
    }

    @Test func everyLetterOfTheBannerExistsAndNLooksNothingLikeH() {
        // The first device screenshot read "FIHISH": in a 3 x 5 font the N and the H look alike.
        for letter in FinishGate.text { #expect(FinishGate.glyphs[letter]?.count == 5, "no letter \(letter)") }
        let n = FinishGate.glyphs["N"]!, h = FinishGate.glyphs["H"]!
        #expect(n != h)
        // An N has the diagonal: the inner pixel of the rows moves from left to right; an H has the bar across the middle.
        #expect(n == [0b10001, 0b11001, 0b10101, 0b10011, 0b10001])
        #expect(h[2] == 0b11111 && n[2] != 0b11111)
        let distinct = Set(FinishGate.text.compactMap { FinishGate.glyphs[$0] })
        #expect(distinct.count == Set(FinishGate.text).count)
        // The text fits in the banner with a margin.
        #expect(FinishGate.textWidth <= FinishGate.bannerWidth(halfRoad: 3) - 1.5)
    }

    @Test func theChequeredLineLiesOnTheRoadWithItsCrossSlope() {
        let mesh = gate()
        let low = (0..<mesh.triangleCount).filter { height(mesh, $0) < 21 && mesh.positions[Int(mesh.indices[$0 * 3])].y > 19 }
        // Six squares across and two rows, two triangles each; half of them white, half dark.
        #expect(low.count == 24)
        #expect(triangles(mesh, colour: ObjectPalette.Index.postWhite).filter { low.contains($0) }.count == 12)
        #expect(triangles(mesh, colour: ObjectPalette.Index.window).filter { low.contains($0) }.count == 12)
        let points = low.flatMap { t in (0..<3).map { mesh.positions[Int(mesh.indices[t * 3 + $0])] } }
        #expect(abs((points.map { $0.y }.min() ?? 0) - (19.8 + 0.05)) < 0.001)       // the left edge of the road
        #expect(abs((points.map { $0.y }.max() ?? 0) - (20.3 + 0.05)) < 0.001)       // the right edge
        #expect(abs((points.map { $0.z }.min() ?? 0) - 47) < 0.001 && abs((points.map { $0.z }.max() ?? 0) - 53) < 0.001)   // the width of the road
        #expect(abs((points.map { $0.x }.min() ?? 0) - 98) < 0.001 && abs((points.map { $0.x }.max() ?? 0) - 100) < 0.001)  // two metres up to the end of the route
        // Seen from above.
        #expect(low.allSatisfy { faceNormal(mesh, $0).y > 0 })
    }

    @Test func theLineFollowsAClimbAlongTheRoad() {
        var mesh = MeshData()
        FinishGate.build(into: &mesh, centre: centre, along: SIMD2(1, 0), halfRoad: 3, leftY: 20, rightY: 20, slopeAlong: 0.1, leftFoot: 18, rightFoot: 18)
        let low = (0..<mesh.triangleCount).filter { height(mesh, $0) < 21 && mesh.positions[Int(mesh.indices[$0 * 3])].y > 19 }
        let ys = low.flatMap { t in (0..<3).map { mesh.positions[Int(mesh.indices[t * 3 + $0])].y } }
        #expect(abs((ys.max() ?? 0) - 20.05) < 0.001 && abs((ys.min() ?? 0) - (20 - 0.2 + 0.05)) < 0.001)   // 10 % over two metres
    }
}

@Suite("Live view: sound and dust of the ride")
struct RideGroundTests {
    private func loudness(_ samples: ArraySlice<Float>) -> Float { (samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(max(samples.count, 1))).squareRoot() }
    /// Sign changes per second: how high a noise sounds.
    private func brightness(_ samples: [Float], sampleRate: Double) -> Double {
        Double(zip(samples, samples.dropFirst()).count { ($0 < 0) != ($1 < 0) }) / Double(samples.count) * sampleRate
    }

    @Test func everySurfaceHasItsContact() {
        #expect(GroundContact.on(.asphalt, snowy: false, wet: false) == .asphalt)
        #expect(GroundContact.on(.asphalt, snowy: false, wet: true) == .wetAsphalt)
        #expect(GroundContact.on(.track, snowy: false, wet: true) == .gravel)
        #expect(GroundContact.on(.forestTrail, snowy: false, wet: false) == .earth)
        #expect(GroundContact.on(.boardwalk, snowy: true, wet: false) == .snow)
    }

    @Test func nothingIsHeardWhileNothingMoves() {
        for sport in LiveSport.allCases {
            #expect(RideSoundMix.make(ground: .asphalt, sport: sport, metersPerSecond: 8, moving: false) == nil)
            #expect(RideSoundMix.make(ground: .asphalt, sport: sport, metersPerSecond: 0, moving: true) == nil)
        }
    }

    @Test func tyresAndStepsExcludeEachOther() throws {
        let ride = try #require(RideSoundMix.make(ground: .gravel, sport: .cycling, metersPerSecond: 8, moving: true))
        let run = try #require(RideSoundMix.make(ground: .gravel, sport: .running, metersPerSecond: 3, moving: true))
        #expect(ride.rolling > 0 && ride.step == 0)
        #expect(run.rolling == 0 && run.step > 0)
        let fast = try #require(RideSoundMix.make(ground: .gravel, sport: .cycling, metersPerSecond: 40, moving: true))
        #expect(fast.rolling > ride.rolling && fast.wind > ride.wind && fast.rate > ride.rate)
        #expect(fast.rolling + fast.wind <= 1)
    }

    @Test(arguments: [120.0, 170, 200]) func twoStepsInAStride(cadence: Double) {
        // One minute at 60 frames a second, with an uneven frame now and then.
        var phase = 0.0, feet: [Footfall.Foot] = [], time = 0.0, frame = 0
        while time < 60 {
            let dt = frame.isMultiple(of: 97) ? 0.05 : 1.0 / 60
            let next = phase + LiveSport.running.cyclesPerSecond(cadence: cadence) * dt
            if let landing = Footfall.landing(from: phase, to: next) { feet.append(landing.foot) }
            phase = next; time += dt; frame += 1
        }
        #expect(abs(Double(feet.count) - cadence) <= 2)
        #expect(zip(feet, feet.dropFirst()).allSatisfy { $0 != $1 })
    }

    @Test func aLongFrameGivesOneStep() {
        #expect(Footfall.landing(from: 0.2, to: 0.3)?.foot == .right)
        #expect(Footfall.landing(from: 0.7, to: 0.8)?.foot == .left)
        #expect(Footfall.landing(from: 0.3, to: 0.7) == nil)
        #expect(Footfall.landing(from: 1, to: 1) == nil)
        #expect(Footfall.landing(from: 0.2, to: 7.8)?.foot == .left)
    }

    /// The figure's lower foot is the one that is said to have landed.
    @Test func theFootThatLandsIsOnTheGround() {
        for (phase, side) in [(Footfall.rightPhase, Float(1)), (Footfall.leftPhase, Float(-1))] {
            let mesh = RunnerMesh.build(phase: phase + 0.02)
            let right = mesh.positions.filter { $0.x > 0.03 }.map(\.y).min() ?? 0, left = mesh.positions.filter { $0.x < -0.03 }.map(\.y).min() ?? 0
            #expect((left - right) * side > 0.02)
        }
    }

    @Test(arguments: GroundContact.allCases) func rollingLoopsHaveNoSeam(ground: GroundContact) {
        let rate = 22_050.0
        let loop = RideSound.rolling(ground, seconds: 2, sampleRate: rate)
        #expect(loop.count == 44_100)
        #expect(loop.allSatisfy { abs($0) <= 0.9 && $0.isFinite })
        #expect(abs(loudness(loop[...]) - 0.14) < 0.03)
        // The step from the last sample to the first is no larger than the largest ones inside.
        let steps = zip(loop, loop.dropFirst()).map { abs($0 - $1) }.sorted()
        #expect(abs(loop[0] - loop[loop.count - 1]) <= steps[steps.count * 999 / 1000])
        // Nor does the loudness jump there.
        let start = loudness(loop[0..<4_410]), end = loudness(loop[(loop.count - 4_410)...])
        #expect(max(start, end) / min(start, end) < 2)
        #expect(RideSound.rolling(ground, seconds: 2, sampleRate: rate) == loop)
    }

    @Test func groundsSoundDifferent() {
        func height(_ ground: GroundContact) -> Double { brightness(RideSound.rolling(ground, seconds: 1), sampleRate: 44_100) }
        let asphalt = height(.asphalt), wet = height(.wetAsphalt), gravel = height(.gravel), earth = height(.earth)
        #expect(earth < gravel && asphalt < gravel && asphalt * 2 < wet)
    }

    @Test(arguments: GroundContact.allCases) func stepsAreShortAndVary(ground: GroundContact) {
        let steps = (0..<RideSound.stepVariants).map { RideSound.footstep(ground, variant: $0, sampleRate: 22_050) }
        for step in steps {
            let peak = step.map { abs($0) }.max() ?? 0
            #expect(peak > 0.5 && peak <= 0.71)
            #expect(abs(step[0]) < 0.05 && abs(step[step.count - 1]) < 0.001)
            #expect(loudness(step[0..<(step.count / 2)]) > loudness(step[(step.count / 2)...]) * 4)
        }
        #expect(Set(steps.map { $0.map(\.bitPattern) }).count == steps.count)
        #expect(RideSound.footstep(ground, variant: 2, sampleRate: 22_050) == steps[2])
    }

    @Test func dustNeedsDryGround() {
        func puff(_ surface: RoadSurface, snowy: Bool = false, _ rain: PrecipitationKind = .none, _ season: LiveSeason = .summer, tunnel: Bool = false) -> GroundPuffKind? {
            .on(surface, snowy: snowy, precipitation: rain, season: season, inTunnel: tunnel)
        }
        #expect(puff(.gravel) == .dust && puff(.asphalt) == nil && puff(.forestTrail) == nil)
        #expect(puff(.gravel, .rain) == nil && puff(.asphalt, .rain) == .spray && puff(.asphalt, .rain, tunnel: true) == nil)
        #expect(puff(.trail, .none, .winter) == nil && puff(.trail, snowy: true, .none, .winter) == .snow)
    }

    @Test func puffsStayFewRiseAndFade() {
        var puffs = GroundPuffs()
        var most = 0
        for _ in 0..<600 {
            puffs.advance(1.0 / 60)
            puffs.roll(.dust, meters: 12.0 / 60, speed: 12, at: SIMD3(0, 10, 0), forward: SIMD3(0, 0, -1))
            most = max(most, puffs.puffs.count { $0.isAlive })
        }
        #expect(most > 10 && puffs.puffs.count <= GroundPuffs.capacity)
        #expect(puffs.puffs.allSatisfy { $0.position.y > 9.9 && $0.position.y < 11.5 && $0.opacity <= 0.7 })
        for _ in 0..<120 { puffs.advance(1.0 / 60) }
        #expect(puffs.puffs.allSatisfy { !$0.isAlive && $0.opacity == 0 })
        // A slow wheel and a road without dust throw nothing up.
        var still = GroundPuffs()
        still.roll(.dust, meters: 1, speed: 1, at: .zero, forward: SIMD3(0, 0, -1))
        still.roll(nil, meters: 1, speed: 10, at: .zero, forward: SIMD3(0, 0, -1))
        still.step(nil, at: .zero, forward: SIMD3(0, 0, -1))
        #expect(still.puffs.isEmpty)
    }

    @Test func puffTextureIsSoftAtItsEdge() {
        let size = 32, pixels = GroundPuffs.texture(size: size)
        #expect(pixels.count == size * size * 4)
        #expect((0..<size).allSatisfy { pixels[$0 * 4 + 3] == 0 && pixels[($0 * size) * 4 + 3] == 0 })
        #expect(pixels[(size / 2 * size + size / 2) * 4 + 3] > 200)
    }
}

@Suite("Live view: balconies and dormers")
struct HouseDetailTests {
    /// A house whose long sides look south and north; `isOpen` says what stands around it.
    private func house(width: Double = 14, depth: Double = 10, wall: Double = 6.3, flat: Bool = false, seed: Int = 0, slope: Double = 0,
                       isOpen: @escaping (SIMD2<Double>) -> Bool = { _ in true }) -> HouseDetail {
        let ring = [SIMD2(0, 0), SIMD2(width, 0), SIMD2(width, depth), SIMD2(0, depth)]
        return HouseDetail(ring: ring, ground: ring.map { 100 + $0.x * slope }, centre: SIMD2(width / 2, depth / 2), axis: SIMD2(1, 0), halfWidth: depth / 2,
                           level: 100, wall: wall, rise: flat ? 0 : depth / 2 * 0.55, seed: seed, wallIndex: ObjectPalette.Index.wallWhite,
                           roofIndex: ObjectPalette.Index.roofRed, isOpen: isOpen)
    }
    private func box(_ mesh: MeshData) -> (low: SIMD3<Float>, high: SIMD3<Float>) {
        (mesh.positions.reduce(SIMD3(repeating: .infinity)) { simd_min($0, $1) }, mesh.positions.reduce(SIMD3(repeating: -.infinity)) { simd_max($0, $1) })
    }

    @Test func aHouseHasALongWoodenBalconyOnItsSunnySide() {
        let mesh = house().balconies(), bounds = box(mesh)
        #expect(!mesh.isEmpty && mesh.triangleCount < 120)
        // In front of the south wall (z = 0 there, south is +z), over the ground floor and under the eaves.
        #expect(bounds.low.z >= -0.01 && abs(bounds.high.z - 1.14) < 0.01)
        #expect(bounds.low.y > 102.6 && bounds.high.y < 106.3)
        #expect(bounds.low.x > 0.3 && bounds.high.x < 13.7)
        // Someone on the street below sees its underside.
        #expect(mesh.normals.contains { $0.y < -0.99 })
        #expect(house(seed: 3).balconies().isEmpty)                         // not on every house
        #expect(house(wall: 3.4).balconies().isEmpty)                       // nor on one with a ground floor only
        #expect([1, 3].contains(house(slope: 0.2).balconyEdge()))           // and never along a wall on a slope
    }

    @Test func aBalconyNeedsAirInFrontOfIt() {
        // The neighbour stands 2 m south: the balcony goes to one of the short sides, and there is none when those are blocked too.
        let edge = house(isOpen: { $0.y > -2 }).balconyEdge()
        #expect(edge == 1 || edge == 3)
        #expect(house(isOpen: { $0.y > -2 && $0.x > -1 && $0.x < 15 }).balconyEdge() == nil)
        // Through the whole builder: two houses wall to wall.
        func ring(_ y: Double) -> [SIMD2<Double>] { [SIMD2(0, y), SIMD2(14, y), SIMD2(14, y + 10), SIMD2(0, y + 10), SIMD2(0, y)] }
        let near = OSMBuilding(ring: ring(0), wallHeight: 6.3, roof: .gabled, wallPalette: ObjectPalette.Index.wallWhite, isHome: true)
        let neighbour = OSMBuilding(ring: ring(-11), wallHeight: 6.3, roof: .gabled)
        func balconyInTheGap(_ buildings: [OSMBuilding]) -> Bool {
            let mesh = BuildingMesh.build(buildings) { _, _ in 100 }.mesh, wood = ObjectPalette.uv(ObjectPalette.Index.balconyWood)
            return zip(mesh.positions, mesh.uvs).contains { $1 == wood && $0.z > 0.9 && $0.z < 1.2 && $0.x > 0 && $0.x < 14 }
        }
        #expect(balconyInTheGap([near]) && !balconyInTheGap([near, neighbour]))
    }

    @Test func aBlockHasSmallBalconiesOnEveryUpperFloor() {
        let mesh = house(width: 26, depth: 12, wall: 12.1, flat: true, seed: 1).balconies()
        let slabs = Set(mesh.positions.filter { $0.z > 1 }.map { Int((($0.y - 100) / 2.9).rounded(.down)) })
        #expect(slabs.isSuperset(of: [1, 2, 3]) && !slabs.contains(0) || slabs == [0, 1, 2, 3])
        let bounds = box(mesh)
        #expect(bounds.low.y > 102.6 && bounds.high.y < 112.1)
        #expect(bounds.low.x > 0 && bounds.high.x < 26)
    }

    @Test func dormersStandOnBothSlopesInsideTheRoof() {
        let house = house(), places = house.dormerPlaces(), mesh = house.dormers(), bounds = box(mesh)
        #expect(places.count >= 2 && Set(places.map(\.side)) == [-1, 1])
        // Between the eaves (106.3) and the ridge (2.75 m higher), inside the walls.
        #expect(bounds.low.y > 106.3 && bounds.high.y < 109.05)
        #expect(bounds.low.x > 0 && bounds.high.x < 14 && bounds.low.z > -10 && bounds.high.z < 0)
        // Nothing of a dormer hangs over the roof with air below it: the lowest points lie on the slope.
        let foot = 109.05 - 0.55 * 5 * 0.74
        #expect(abs(Double(mesh.positions.filter { abs(abs($0.z + 5) - 3.7) < 0.001 }.map(\.y).min() ?? 0) - foot) < 0.01)
        #expect(mesh.triangleCount == places.count * 21)
    }

    @Test func smallRoofsFlatRoofsAndStrangeOutlinesHaveNone() {
        #expect(house(depth: 6).dormers().isEmpty)
        #expect(house(flat: true).dormers().isEmpty)
        #expect(house(seed: 22).dormers().isEmpty)
    }

    @Test func onlyHomesHaveThem() {
        let ring = [SIMD2(0.0, 0.0), SIMD2(14, 0), SIMD2(14, 10), SIMD2(0, 10), SIMD2(0, 0)]
        #expect(OverpassParser.building(tags: ["building": "house"], ring: ring)?.isHome == true)
        #expect(OverpassParser.building(tags: ["building": "barn"], ring: ring)?.isHome == false)
        #expect(OverpassParser.building(tags: ["building": "church"], ring: ring)?.isHome == false)
        #expect(OverpassParser.building(tags: ["building": "yes"], ring: ring.map { $0 / 2 })?.isHome == false)       // a shed
    }
}

@Suite struct StairTests {
    /// 3 km to the east, with a path from 1000 to 1200 m.
    private static let route: LocalRoute = {
        let origin = GeoPoint(latitude: 47, longitude: 13), frame = LocalFrame(origin: origin)
        let points = stride(from: 0.0, through: 3000, by: 50).map { d -> GeoPoint in
            let g = frame.geo(east: d, north: 0)
            return GeoPoint(latitude: g.latitude, longitude: g.longitude)
        }
        return LocalRoute(points: points, frame: frame, spacing: 3, smoothing: 0)
    }()
    private static let surfaces = RouteSurfaces(fallback: .asphalt, runs: [.init(start: 1000, end: 1200, surface: .trail, width: 1.4)])

    /// The heights of the level faces, lowest first (1 cm).
    private func treads(_ mesh: MeshData) -> [Int] {
        var levels = Set<Int>()
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let y = (0..<3).map { mesh.positions[Int(mesh.indices[t + $0])].y }
            if y.max()! - y.min()! < 1e-4 { levels.insert(Int((y[0] * 100).rounded())) }
        }
        return levels.sorted()
    }

    @Test func theQuestionAsksOnlyForStairs() {
        let query = OverpassQuery.stairQuery(corridor: [GeoPoint(latitude: 47, longitude: 13)])
        #expect(query.contains("way[\"highway\"=\"steps\"](around:120,47.00000,13.00000);") && query.contains("out geom;"))
    }

    @Test func tagsSayWhatTheStairsAreLike() {
        let line = [SIMD2(0.0, 0.0), SIMD2(5, 0)]
        func make(_ tags: [String: String]) -> OSMStairs? { OSMStairs.make(tags: tags.merging(["highway": "steps"]) { a, _ in a }, points: line) }
        #expect(make(["surface": "sett", "step_count": "16", "handrail": "yes"]) == OSMStairs(points: line, material: .stone, count: 16, railRight: true))
        #expect(make(["handrail:right": "yes", "handrail": "yes"]).map { !$0.railLeft && $0.railRight } == true)
        #expect(make(["handrail:left": "yes", "handrail:right": "no"]).map { $0.railLeft && !$0.railRight } == true)
        #expect(make(["handrail": "no"])?.railRight == false)
        #expect(make(["sac_scale": "mountain_hiking"])?.material == .earth)
        #expect(make(["width": "2.5 m"])?.width == 2.5)
        // Underpasses, stations and buildings.
        for tags in [["level": "-1;0"], ["layer": "-1"], ["tunnel": "yes"], ["indoor": "yes"]] { #expect(make(tags) == nil) }
        #expect(OSMStairs.make(tags: ["highway": "path"], points: line) == nil)
    }

    @Test func theAnswerIsRead() throws {
        let json = #"{"elements":[{"type":"way","id":1,"tags":{"highway":"steps","step_count":"6"},"geometry":[{"lat":47,"lon":13},{"lat":47.0001,"lon":13}]}]}"#
        let data = try #require(OverpassParser.parse(Data(json.utf8), frame: LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13))))
        #expect(data.stairs.count == 1 && data.stairs[0].count == 6)
        // They are no streets: nothing draws a ribbon there and the route does not follow them as a way.
        #expect(data.streets.isEmpty && data.rideWays.isEmpty)
    }

    @Test func aFlightBelongsToOnePieceOfOneAnswer() {
        let flight = OSMStairs(points: [SIMD2(1990, 40), SIMD2(2010, 50)]), far = OSMStairs(points: [SIMD2(500, 300), SIMD2(500, 310)])
        #expect(OSMStairWindows.byPiece([flight, far], route: Self.route, window: 0) == [1: [flight]])
        #expect(OSMStairWindows.byPiece([flight], route: Self.route, window: 1).isEmpty)
        let corridor = OSMStairWindows.corridor(route: Self.route, index: 0, frame: LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13)))
        #expect(corridor.count == 51)
    }

    @Test func stepsClimbFromTheGroundAtOneEndToTheOther() {
        // 6 m to the north, rising 1.2 m.
        func ground(_ e: Double, _ n: Double) -> Double? { 100 + (n - 40) * 0.2 }
        let built = StairMesh.build(stairs: [OSMStairs(points: [SIMD2(500, 40), SIMD2(500, 46)])], route: Self.route, surfaces: Self.surfaces, heightAt: ground)
        #expect(built.count == 1 && built.treads == 7 && built.climbs.isEmpty && built.skipped == 0)
        let levels = treads(built.mesh)
        #expect(levels.count == 7 && levels.last == 10155 && levels.first == 10052)
        // Every body reaches under the ground.
        #expect(built.mesh.positions.map(\.y).min()! < 99.6)
        // The mapped number counts where it fits the rise, and not where it does not.
        func count(_ steps: Int) -> Int {
            StairMesh.build(stairs: [OSMStairs(points: [SIMD2(500, 40), SIMD2(500, 46)], count: steps)], route: Self.route, surfaces: Self.surfaces, heightAt: ground).treads
        }
        #expect(count(10) == 10 && count(40) == 7)
    }

    @Test func levelGroundAndMissingHeights() {
        let flight = OSMStairs(points: [SIMD2(500, 40), SIMD2(500, 46)], railRight: true)
        let level = StairMesh.build(stairs: [flight], route: Self.route, surfaces: Self.surfaces, heightAt: { _, _ in 100 })
        #expect(level.treads == 6 && level.mesh.positions.allSatisfy { $0.y.isFinite })
        // The rail is on the right of the way: to the north that is the east.
        let rail = level.mesh.positions.filter { $0.y > 101.2 }
        #expect(!rail.isEmpty && rail.allSatisfy { $0.x > 500.5 })
        let blind = StairMesh.build(stairs: [flight], route: Self.route, surfaces: Self.surfaces, heightAt: { _, _ in nil })
        #expect(blind.skipped == 1 && blind.mesh.isEmpty)
    }

    @Test func snowLiesOnTheStepsAboveTheSnowLine() {
        func hasSnow(_ material: OSMStairs.Material, _ snowLine: Double) -> Bool {
            let snow = ObjectPalette.uv(ObjectPalette.Index.snow)
            return StairMesh.build(stairs: [OSMStairs(points: [SIMD2(500, 40), SIMD2(500, 46)], material: material)], route: Self.route, surfaces: Self.surfaces,
                                   snowLine: snowLine, heightAt: { _, _ in 1000 }).mesh.uvs.contains(snow)
        }
        #expect(hasSnow(.stone, 900) && !hasSnow(.stone, 1100) && !hasSnow(.metal, 900))
    }

    @Test func stairsAtTheRoadEndAtItsEdge() {
        let built = StairMesh.build(stairs: [OSMStairs(points: [SIMD2(500, -1), SIMD2(500, 12)]), OSMStairs(points: [SIMD2(600, 1), SIMD2(606, 1)])],
                                    route: Self.route, surfaces: Self.surfaces, heightAt: { _, _ in 100 })
        // The second one lies on an asphalt road: nothing is built there.
        #expect(built.count == 1 && built.climbs.isEmpty)
        #expect(built.mesh.positions.allSatisfy { Double(-$0.z) > Self.surfaces.width(at: 500) / 2 })
    }

    @Test func theRideClimbsTheStairsOnItsPath() throws {
        func ground(_ e: Double, _ n: Double) -> Double? { 100 + (e - 1100) * 0.2 }
        for ends in [[1100.0, 1108], [1108, 1100]] {
            let built = StairMesh.build(stairs: [OSMStairs(points: ends.map { SIMD2($0, 0.4) })], route: Self.route, surfaces: Self.surfaces, heightAt: ground)
            let climb = try #require(built.climbs.first)
            #expect(built.climbs.count == 1 && abs(climb.range.lowerBound - 1100) < 0.1 && abs(climb.range.upperBound - 1108) < 0.1)
            // As wide as the path, in the middle of it, though the map has them 40 cm beside it.
            #expect(abs(built.mesh.positions.map(\.z).max()! - 0.7) < 0.01 && abs(built.mesh.positions.map(\.z).min()! + 0.7) < 0.01)
            // Feet and steps: never more than half a riser apart.
            let levels = treads(built.mesh).map { Double($0) / 100 }
            for (i, level) in levels.enumerated() {
                let d = 1100 + (Double(i) + 0.5) * 8 / Double(levels.count)
                let feet = ground(d, 0)! + Self.surfaces.lift(at: d) + climb.lift(at: d)
                #expect(abs(feet - level) < 0.03)
            }
            #expect(climb.lift(at: 1098.5) == 0 && climb.lift(at: 1099.5) == climb.lift / 2)
        }
        // On a path that leans with the slope the steps lean too: their left edge lies as high over the path as the right one.
        let leaning = StairMesh.build(stairs: [OSMStairs(points: [SIMD2(1100, 0), SIMD2(1108, 0)])], route: Self.route, surfaces: Self.surfaces) { e, n in
            ground(e, n)! + n * 0.2
        }
        let left = leaning.mesh.positions.filter { $0.z < 0 }.map(\.y).max()!, right = leaning.mesh.positions.filter { $0.z > 0 }.map(\.y).max()!
        #expect(abs(left - right - 0.28) < 0.001)
        // A flight across the path is not climbed.
        #expect(StairMesh.build(stairs: [OSMStairs(points: [SIMD2(1100, -2), SIMD2(1100, 2)])], route: Self.route, surfaces: Self.surfaces, heightAt: ground).climbs.isEmpty)
    }
}

@Suite struct DirectionSignTests {
    private static let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 13))
    /// 2 km to the east.
    private static let route: LocalRoute = {
        let points = stride(from: 0.0, through: 2000, by: 50).map { d -> GeoPoint in
            let g = frame.geo(east: d, north: 0)
            return GeoPoint(latitude: g.latitude, longitude: g.longitude)
        }
        return LocalRoute(points: points, frame: frame, spacing: 3, smoothing: 0)
    }()

    @Test func aGuidepostSaysWhatTheMapSays() {
        func line(_ s: String) -> SignLine? { GuidePlate.line(s) }
        #expect(line("Gerlitzen-Gipfel 45min 7/73") == SignLine("Gerlitzen-Gipfel", trailing: "45 min  7/73"))
        #expect(line(" Seppl Hütte 1h15min 7") == SignLine("Seppl Hütte", trailing: "1:15 h  7"))
        #expect(line("Kanzelhöhe 1h") == SignLine("Kanzelhöhe", trailing: "1:00 h"))
        #expect(line("Prefelnig 35 min 1/2A") == SignLine("Prefelnig", trailing: "35 min  1/2A"))
        #expect(line("Golk 41") == SignLine("Golk", trailing: "41"))
        #expect(line("Gerlitzen (Via Alpina) 5h10min 41") == SignLine("Gerlitzen (Via Alpina)", trailing: "5:10 h  41"))
        #expect(line("Kreuzköpfl 4½h 1a,1d") == SignLine("Kreuzköpfl", trailing: "4½ h  1a,1d") && line("Sonnblick 8-9h 102") == SignLine("Sonnblick", trailing: "8-9 h  102"))
        #expect(line("Fusch ?") == SignLine("Fusch") && line("?") == nil)
        #expect(line("St. Urban") == SignLine("St. Urban") && line("41") == SignLine("41") && line(" ") == nil)
        let plates = GuidePlate.plates(tags: ["direction_east": "A 5min; B; C; D; E", "direction_northwest": "F", "direction_up": "G", "information": "guidepost"])
        #expect(plates.count == 2 && plates[0].lines.map(\.text) == ["A", "B", "C", "D"])
        #expect(simd_distance(plates[0].direction, SIMD2(1, 0)) < 1e-9 && simd_distance(plates[1].direction, SIMD2(-1, 1) / 2.0.squareRoot()) < 1e-9)
    }

    @Test func platesPointWhereTheyLeadAndCanBeReadFromBothSides() {
        let post = OSMFurniture(position: SIMD2(100, 5), kind: .guidepost, plates: [GuidePlate(direction: SIMD2(1, 0), lines: [SignLine("Ossiach")])])
        let built = FurnitureMesh.build(furniture: [post], route: Self.route) { _, _ in 100 }
        #expect(built.count == 1 && built.labels.count == 2)
        #expect(built.mesh.positions.map(\.x).max()! > 100.8 && built.mesh.positions.map(\.x).min()! > 99.9)
        for label in built.labels {
            // The reader stands where (right x up) looks to: the text lies on that side of the plate, and inside its length.
            let out = simd_cross(label.right, label.up), end = label.corner + label.right * label.size.x
            #expect(simd_dot(label.corner - SIMD3(100, label.corner.y, -5), out) > 0.01)
            #expect(min(label.corner.x, end.x) > 100.08 && max(label.corner.x, end.x) < 101.6)
        }
        #expect(built.labels[0].right == -built.labels[1].right)
        // A post without texts keeps its two bare plates.
        let bare = FurnitureMesh.build(furniture: [OSMFurniture(position: SIMD2(100, 5), kind: .guidepost)], route: Self.route) { _, _ in 100 }
        #expect(bare.count == 1 && bare.labels.isEmpty && !bare.mesh.isEmpty)
    }

    @Test func destinationsAreReadInTheirDirection() {
        let way = [SIMD2(0.0, 0.0), SIMD2(10, 0)]
        let one = OSMDestination.make(tags: ["highway": "primary", "destination": "Villach;Wörthersee Nord", "destination:colour": ";green", "destination:ref": "B83"], points: way)
        #expect(one == [OSMDestination(points: way, lines: [SignLine("Villach"), SignLine("Wörthersee Nord", isLocal: true)], ref: "B83")])
        let both = OSMDestination.make(tags: ["highway": "tertiary", "destination:forward": "A", "destination:backward": "B"], points: way)
        #expect(both.map { $0.lines[0].text } == ["A", "B"] && both[1].points == way.reversed())
        #expect(OSMDestination.make(tags: ["highway": "motorway_link", "destination": "Wien"], points: way).isEmpty)
        #expect(OSMDestination.make(tags: ["highway": "primary"], points: way).isEmpty)
    }

    @Test func boardsStandBeforeTheJunctionAndPointIntoTheWay() {
        func way(_ from: SIMD2<Double>, _ to: SIMD2<Double>, _ text: String) -> OSMDestination { OSMDestination(points: [from, to], lines: [SignLine(text)]) }
        let boards = DirectionSignMesh.boards([
            way(SIMD2(500, 0), SIMD2(500, -80), "Right"), way(SIMD2(500, 0), SIMD2(500, 80), "Left"), way(SIMD2(1000, 1), SIMD2(1080, 1), "Ahead"),
            way(SIMD2(1080, 1), SIMD2(1160, 1), "Ahead"),              // the same road, cut by the map
            way(SIMD2(1500, 0), SIMD2(1400, 5), "Back"), way(SIMD2(700, 60), SIMD2(700, 0), "Not from here")
        ], route: Self.route)
        #expect(boards.map { $0.lines[0].text } == ["Right", "Left", "Ahead"])
        #expect(abs(boards[0].arrow - .pi / 2) < 0.01 && abs(boards[1].arrow + .pi / 2) < 0.01 && boards[2].arrow == 0)
        #expect(boards.allSatisfy { $0.place < $0.junction - 20 } && abs(boards[0].place - boards[1].place) >= DirectionSignMesh.boardSpacing)
        let surfaces = RouteSurfaces(fallback: .asphalt)
        let built = DirectionSignMesh.build(boards: boards, in: 0..<1000, route: Self.route, surfaces: surfaces) { _, _ in 100 }
        #expect(built.count == 3 && built.labels.count == 3)
        // On the right (south, +z), clear of the road, facing the rider who comes from the west.
        #expect(built.mesh.positions.allSatisfy { Double($0.z) > surfaces.width(at: 500) / 2 + 0.5 })
        for label in built.labels { #expect(simd_cross(label.right, label.up).x < -0.9) }
        #expect(DirectionSignMesh.build(boards: boards, in: 1000..<2000, route: Self.route, surfaces: surfaces) { _, _ in 100 }.count == 0)
    }

    @Test func townSignsCarryTheirName() {
        #expect(TrafficSignMesh.townLines("Reifnitz") == ["Reifnitz"])
        #expect(TrafficSignMesh.townLines("Klagenfurt am Wörthersee") == ["Klagenfurt", "am Wörthersee"])
        let named = TrafficSignMesh.build(signs: [OSMSign(position: SIMD2(100, 5), kind: .cityLimit, name: "Reifnitz"), OSMSign(position: SIMD2(300, 5), kind: .cityLimit)],
                                          route: Self.route) { _, _ in 100 }
        #expect(named.count == 2 && named.labels.map { $0.lines[0].text } == ["Reifnitz"] && named.labels[0].style == .town)
    }

    @Test func labelsThatLookAlikeShareTheirPlace() {
        func label(_ text: String, width: Float = 1) -> SignLabel {
            SignLabel(style: .hiking, lines: [SignLine(text)], corner: .zero, right: SIMD3(1, 0, 0), size: SIMD2(width, 0.1))
        }
        let atlas = SignAtlas([label("A"), label("B"), label("A"), label("C", width: 1.5)])
        #expect(atlas.cells.map(\.label) == [0, 1, 3] && atlas.mesh.triangleCount == 8)
        for (i, a) in atlas.cells.enumerated() {
            #expect(a.x + a.width <= SignAtlas.width && a.y + a.height <= atlas.height)
            for b in atlas.cells.dropFirst(i + 1) { #expect(a.x + a.width <= b.x || b.x + b.width <= a.x || a.y + a.height <= b.y || b.y + b.height <= a.y) }
        }
        #expect(atlas.mesh.uvs.allSatisfy { $0.x >= 0 && $0.x <= 1 && $0.y >= 0 && $0.y <= 1 })
        #expect(SignAtlas([]).cells.isEmpty && SignAtlas([]).mesh.isEmpty)
        // More than fits: the rest stays without lettering.
        #expect(SignAtlas((0..<800).map { label("\($0)", width: 2.5) }).height <= SignAtlas.maxHeight)
    }
}
