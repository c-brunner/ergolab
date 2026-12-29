// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Testing
import simd
@testable import ErgoLabKit

@Suite struct StreetTextureTests {
    private func pixel(_ look: StreetLook, across: Double, row: Int) -> SIMD3<Int> {
        let x = min(Int(Double(StreetTexture.uv(look, across: across, along: 0).x) * Double(StreetTexture.width)), look.firstPixel + look.pixels - 1)
        let i = (row * StreetTexture.width + x) * 4, p = StreetTexture.pixels
        return SIMD3(Int(p[i]), Int(p[i + 1]), Int(p[i + 2]))
    }
    private func mean(_ look: StreetLook) -> Int {
        var sum = 0
        for row in stride(from: 0, to: 256, by: 8) { for a in stride(from: 0.02, to: 1, by: 0.04) { sum += pixel(look, across: a, row: row).x } }
        return sum / (32 * 25)
    }

    @Test func stripsLieSideBySide() {
        var end = 0
        for look in StreetLook.allCases {
            #expect(look.firstPixel == end)
            end += look.pixels
            // Both edges of the street lie inside of its own strip.
            for across in [0.0, 1] {
                let x = Double(StreetTexture.uv(look, across: across, along: 0).x) * Double(StreetTexture.width)
                #expect(x >= Double(look.firstPixel + 4) && x <= Double(end - 4))
            }
        }
        #expect(end <= StreetTexture.width)
        #expect(StreetTexture.pixels.count == StreetTexture.width * StreetTexture.height * 4)
        #expect(abs(StreetTexture.uv(.main, across: 0.5, along: 24).y - 2) < 1e-6)
    }

    @Test func linesWhereTheyBelongAndSnow() {
        #expect(pixel(.main, across: 0.0625, row: 200).x > 180 && pixel(.main, across: 0.5, row: 20).x > 180)
        #expect(pixel(.main, across: 0.5, row: 200).x < 110)                          // between two dashes
        #expect(pixel(.mainWithoutCentreLine, across: 0.0625, row: 20).x > 180 && pixel(.mainWithoutCentreLine, across: 0.5, row: 20).x < 110)
        #expect(pixel(.side, across: 0.0625, row: 20).x < 110)
        for look in StreetLook.allCases where look.snowy != look { #expect(mean(look.snowy) > mean(look) + 15, "\(look)") }
        #expect(mean(.sideSnow) > mean(.mainSnow))                                    // ploughed is darker than trodden
    }

    @Test func looksFollowTheMap() {
        func look(_ kind: StreetKind, _ surface: RoadSurface? = nil, line: Bool = true, ring: Bool = false) -> StreetLook {
            StreetLook.look(of: OSMStreet(kind: kind, surface: surface, points: [], hasCentreLine: line), isRing: ring)
        }
        #expect(look(.secondary) == .main && look(.secondary, line: false) == .mainWithoutCentreLine && look(.primary, ring: true) == .mainWithoutCentreLine)
        #expect(look(.minor) == .side && look(.track) == .gravel && look(.track, .asphalt) == .side && look(.path) == .footpath)
        // The road beside the shore path of the Weissensee.
        #expect(!OSMStreet.hasCentreLine(tags: ["highway": "secondary", "lane_markings": "no"]))
        #expect(OSMStreet.hasCentreLine(tags: ["highway": "secondary"]) && OSMStreet.hasCentreLine(tags: ["highway": "primary", "lanes": "2"]))
        #expect(!OSMStreet.hasCentreLine(tags: ["highway": "secondary", "oneway": "yes"]) && OSMStreet.hasCentreLine(tags: ["highway": "motorway", "oneway": "yes"]))
    }

    @Test func surfacesGoIntoTheirOwnMesh() {
        let main = OSMStreet(kind: .secondary, points: [SIMD2(0, 50), SIMD2(120, 50)]), side = OSMStreet(kind: .minor, points: [SIMD2(60, 50), SIMD2(60, 120)])
        let plain = StreetMesh.build(streets: [main, side], railways: [], heightAt: { _, _ in 500 })
        let made = StreetMesh.build(streets: [main, side], railways: [], heightAt: { x, _ in x < 30 ? 500 : 400 }, textured: true, snowLine: 450)
        #expect(plain.roads.isEmpty && !made.roads.isEmpty)
        // Only the stop line and the crossing stay behind.
        #expect(made.mesh.uvs.allSatisfy { $0 == ObjectPalette.uv(ObjectPalette.Index.postWhite) })
        #expect(made.roads.normals.allSatisfy { $0.y > 0 })
        #expect(made.roads.uvs.count == made.roads.positions.count && made.roads.normals.count == made.roads.positions.count)
        func has(_ look: StreetLook) -> Bool {
            let from = StreetTexture.uv(look, across: 0, along: 0).x, to = StreetTexture.uv(look, across: 1, along: 0).x
            return made.roads.uvs.contains { $0.x >= from && $0.x <= to }
        }
        #expect(has(.main) && has(.mainSnow) && has(.side) && !has(.sideSnow) && !has(.gravel))
    }

    @Test func bridgesCarryTheSurface() {
        let bridge = OSMBridge(kind: .secondary, points: [SIMD2(0, 50), SIMD2(60, 50)])
        let made = StreetMesh.build(streets: [], railways: [], heightAt: { x, _ in x > 10 && x < 50 ? 490 : 500 }, bridges: [bridge], textured: true)
        #expect(!made.roads.isEmpty && !made.mesh.isEmpty)
        #expect(!made.mesh.uvs.contains(ObjectPalette.uv(ObjectPalette.Index.asphalt)))
    }
}
