// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
import simd
@testable import ErgoLabKit

@Suite struct SurfaceRoughnessTests {
    /// Towards the sun or the eye: degrees above the horizon, and the way round.
    static func direction(_ height: Float, _ turn: Float = 0) -> SIMD3<Float> {
        let h = height * .pi / 180, t = turn * .pi / 180
        return SIMD3(cos(h) * sin(t), sin(h), -cos(h) * cos(t))
    }

    @Test func aRoadShinesTowardsALowSunAndNotFromBehind() {
        let sun = Self.direction(8), towards = Self.direction(4, 180), behind = Self.direction(4), worn = MaterialTable.way(.asphalt).dry - MaterialTable.polish
        #expect(SurfaceLight.shine(sun: sun, view: towards, roughness: worn) > 0.5)
        #expect(SurfaceLight.shine(sun: sun, view: towards, roughness: worn) > 30 * SurfaceLight.shine(sun: sun, view: behind, roughness: worn))
        // Dull ground stays dull also when it is seen along the surface.
        #expect(SurfaceLight.shine(sun: sun, view: towards, roughness: MaterialTable.earth.dry) < 0.15)
        // At noon nearly nothing, without a sun nothing; a road that climbs in front of the eye has its streak too.
        #expect(SurfaceLight.shine(sun: Self.direction(65), view: Self.direction(8, 180), roughness: worn) < 0.06)
        #expect(SurfaceLight.shine(sun: Self.direction(-4), view: towards, roughness: 0.3) == 0)
        #expect(SurfaceLight.shine(sun: sun, view: Self.direction(-3, 180), roughness: worn) > 0.5)
    }

    @Test func theTableHoldsKnownRanges() {
        for surface in RoadSurface.allCases {
            let dry = MaterialTable.road(surface, wet: false, snowy: false), wet = MaterialTable.road(surface, wet: true, snowy: false)
            #expect((0.7...0.96).contains(dry.x) && (0.2...0.8).contains(wet.x) && wet.x < dry.x - 0.1, "\(surface)")
            #expect(MaterialTable.road(surface, wet: false, snowy: true) == SIMD3(MaterialTable.snow, 0, 0))
        }
        for v in [MaterialTable.earth, MaterialTable.grass, MaterialTable.loose, MaterialTable.rock] { #expect(v.wet < v.dry) }
        #expect(MaterialTable.rock.dry < MaterialTable.grass.dry && MaterialTable.crust < MaterialTable.snow)
        #expect(MaterialTable.road(.asphalt, wet: false, snowy: false).y > MaterialTable.road(.asphalt, wet: true, snowy: false).y)
    }

    @Test func thingsHaveTheirMaterial() {
        typealias I = ObjectPalette.Index
        for index in 0..<ObjectPalette.count {
            let m = MaterialTable.thing(index)
            #expect((0.1...0.95).contains(m.roughness) && (0...0.6).contains(m.metalness) && (0.05...0.5).contains(m.specular), "\(index)")
        }
        for plant in [I.leaf, I.coniferDark, I.tuft, I.skin, I.trunk, I.wetEarth] { #expect(MaterialTable.thing(plant) == .dull) }
        #expect(MaterialTable.thing(I.window).roughness < MaterialTable.thing(I.postRed).roughness && MaterialTable.thing(I.postRed).roughness < MaterialTable.thing(I.wallWhite).roughness)
        #expect(MaterialTable.thing(I.rail).metalness > 0 && MaterialTable.thing(I.postRed).metalness == 0)
        #expect(MaterialTable.thing(I.roofGrey, season: .winter) == .snow && MaterialTable.thing(I.wallWhite, season: .winter) == MaterialTable.thing(I.wallWhite))
        // The first row only glows and must not shine.
        let row = ObjectPalette.count * 4, rough = MaterialTable.pixels(\.roughness, season: .summer), specular = MaterialTable.pixels(\.specular, season: .summer)
        #expect(rough.count == 2 * row && rough.prefix(row).allSatisfy { $0 == 255 } && rough[row + I.window * 4] == 31)
        #expect((0..<ObjectPalette.count).allSatisfy { specular[$0 * 4] == 0 && specular[row + $0 * 4] > 0 })
    }

    @Test func theGraphIsWholeAndOnlyThereWhenItIsOn() {
        for lit in [false, true] {
            for finish: SurfaceFinish in [.roughness, [.roughness, .relief]] {
                let road = RoadGraph.usda(lit: lit, finish: finish), ground = GroundGraph.usda(lit: lit, finish: finish)
                #expect(GraphText(road, material: RoadGraph.materialPath).isWhole && GraphText(ground, material: GroundGraph.materialPath).isWhole)
                for input in SurfaceRoughness.Input.allCases { #expect(road.contains("<\(RoadGraph.materialPath).inputs:\(input.rawValue)>")  || input == .finishOpen) }
            }
            #expect(!RoadGraph.usda(lit: lit, finish: .noise).contains("finishOpen") && !GroundGraph.usda(lit: lit).contains("finishSky"))
        }
        #expect(GraphText(RoadGraph.usda(ragged: true, finish: .roughness), material: RoadGraph.materialPath).isWhole)
    }

    @Test func tracksAndStreetsLieWhereTheirPicturesHaveThem() {
        for place: Float in [0.18, 0.38, 0.62, 0.82] { #expect(SurfaceRoughness.track(place) > 0.99) }
        for place: Float in [0.03, 0.28, 0.5, 0.72, 0.97] { #expect(SurfaceRoughness.track(place) < 0.01) }
        let mean = (0..<1000).reduce(Float(0)) { $0 + SurfaceRoughness.track((Float($1) + 0.5) / 1000) } / 1000
        #expect(abs(mean - SurfaceRoughness.trackMean) < 0.06)
        let dull = MaterialTable.dullStreets
        for look in StreetLook.allCases {
            let u = StreetTexture.uv(look, across: 0.5, along: 0).x, isDull = u > dull.from && u < dull.to
            #expect(isDull == [.gravel, .footpath, .footpathSnow, .gravelSnow, .sideSnow].contains(look), "\(look)")
        }
    }

    @Test func noShineUnderClosedCloud() {
        #expect(SurfaceRoughness.sunShare(SkyConditions(cloudCover: 1, fog: 0)) == 0 && SurfaceRoughness.sunShare(SkyConditions(cloudCover: 0.2, fog: 0)) == 1)
        #expect(SurfaceRoughness.openPixel(sun: 0, sky: 1) == [0, 255, 0, 255])
    }
}
