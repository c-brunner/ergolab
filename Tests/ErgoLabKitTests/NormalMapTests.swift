// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd
import Testing
@testable import ErgoLabKit

@Suite struct NormalMapTests {
    /// A ridge that runs down the rows: it rises along the row up to the middle and falls after it.
    private static func ridge(_ size: Int) -> [Float] {
        (0..<size * size).map { index in let x = Float(index % size); return min(x, Float(size) - x) / Float(size) }
    }

    @Test func slopesAreRiseByMetresAndGoOnOverTheEdge() {
        let slopes = NormalMap.slopes(Self.ridge(16), size: 16, length: 2)
        #expect(abs(slopes[3].x - 0.5) < 1e-5 && abs(slopes[12].x + 0.5) < 1e-5 && abs(slopes[3].y) < 1e-6)
        #expect(abs(slopes[0].x) < 1e-6)          // the lowest line: as high on both sides, over the edge
    }

    @Test func smallerLevelsHoldTheAverageDirection() {
        let map = NormalMap.slopeMap([NormalMap.slopes(Self.ridge(16), size: 16, length: 2)], size: 16)
        #expect(map.levels.map(\.count) == [16 * 16 * 2, 8 * 8 * 2, 4 * 4 * 2, 2 * 2 * 2, 2] && map.channels == 2)
        // Both sides of the ridge together are level.
        #expect(map.levels.last == [128, 128])
        #expect(map.levels[0][3 * 2] == UInt8((128 + 127 * 0.5 / NormalMap.steepest).rounded()))
    }

    @Test func normalsPointAwayFromTheRise() {
        // Rises along the row and down the rows: the normal leans back along the row, and up the picture.
        let map = NormalMap.tangentMap([SIMD2(1, 1)], size: 1), part = 127 / Float(3).squareRoot()
        #expect(map.levels == [[UInt8((128 - part).rounded()), UInt8((128 + part).rounded())]])
    }

    @Test func groundAndRoadHaveAReliefThatIsLevelOnAverage() throws {
        let ground = SurfaceRelief.ground(relief: true), road = SurfaceRelief.road(relief: true)
        #expect(ground.pattern == GroundDetail.pattern() && road.pattern == RoadDetail.pattern() && SurfaceRelief.ground(relief: false).maps == nil)
        for maps in [try #require(ground.maps), try #require(road.maps)] {
            for map in [maps.fine, maps.wide] {
                #expect(map.size <= GroundDetail.size && map.levels.last!.allSatisfy { abs(Int($0) - 128) <= 3 })
                for channel in 0..<map.channels {
                    let values = stride(from: channel, to: map.levels[0].count, by: map.channels).map { (Double(map.levels[0][$0]) - 128) / 127 * Double(NormalMap.steepest) }
                    let spread = (values.reduce(0) { $0 + $1 * $1 } / Double(values.count)).squareRoot()
                    #expect((0.03...0.9).contains(spread), "channel \(channel): \(spread)")
                }
            }
        }
    }

    /// Dark places of the colours are the low ones: gaps between tufts and stones, cracks in rock and road.
    @Test func theReliefFitsTheColours() {
        for (pattern, heights) in [GroundDetail.layers(), RoadDetail.layers()] {
            for channel in 0..<3 {
                let a = heights.indices.map { Double(pattern[$0 * 4 + channel]) }, b = heights.map { Double($0[channel]) }
                let ma = a.reduce(0, +) / Double(a.count), mb = b.reduce(0, +) / Double(b.count)
                let both = zip(a, b).reduce(0) { $0 + ($1.0 - ma) * ($1.1 - mb) }, aa = a.reduce(0) { $0 + ($1 - ma) * ($1 - ma) }, bb = b.reduce(0) { $0 + ($1 - mb) * ($1 - mb) }
                #expect(both / (aa * bb).squareRoot() > 0.3, "channel \(channel): \(both / (aa * bb).squareRoot())")
            }
        }
    }

    @Test func mortarLiesDeeperThanTheBricks() {
        let base = ObjectPalette.colors(season: .summer)[ObjectPalette.Index.wallBrick], mortar = base * 0.25 + SIMD3<Float>(0.80, 0.78, 0.74) * 0.75
        var joint = 0.0, joints = 0.0, brick = 0.0, bricks = 0.0
        for row in 0..<200 {
            for column in 0..<200 {
                let u = (Double(column) + 0.5) / 200, v = (Double(row) + 0.5) / 200, colour = WallTexture.brick(base, u, v), height = WallRelief.height(.brick, u: u, v: v)
                if simd_distance(colour, mortar) < 0.12 { joint += height; joints += 1 } else { brick += height; bricks += 1 }
            }
        }
        #expect(joints > 1000 && bricks > 1000 && joint / joints < 0.003 && brick / bricks > 0.007)
    }

    @Test func theUpperEdgeOfAStoneIsBrighter() {
        // A single step: high above row 4 to 7, low elsewhere. Its upper edge faces up.
        let size = WallRelief.size, heights = (0..<size * size).map { index -> Float in (200..<300).contains(index / size) ? 0.05 : 0 }
        let light = WallRelief.lightFromAbove(NormalMap.slopes(heights, size: size, length: 4)), half = WallRelief.colourSize
        #expect(light[100 * half] > 1.1 && light[150 * half - half] < 0.9 && light[125 * half] == 1)
    }

    @Test func wallsKeepTheirBrightness() throws {
        let baked = WallRelief.bake()
        #expect(Set(baked.maps.keys) == Set(WallPattern.allCases).subtracting([.glass]))
        #expect(baked.shaded[ObjectPalette.Index.wallWood] == nil && baked.shaded[ObjectPalette.Index.wallBrick] != nil)
        for (index, shaded) in baked.shaded {
            let plain = try #require(baked.colours[index])
            #expect(shaded != plain, "colour \(index)")
            #expect(shaded.count == WallRelief.colourSize * WallRelief.colourSize * 4)
            let sums = [plain, shaded].map { $0.reduce(0) { $0 + Int($1) } }
            #expect(abs(Double(sums[1]) / Double(sums[0]) - 1) < 0.01)
        }
    }

    @Test func tangentsFollowTheTextureOnEveryWall() {
        for turn in stride(from: Float(0), to: 6.3, by: 0.7) {
            let side = SIMD3<Float>(cos(turn), 0, sin(turn)), out = SIMD3<Float>(-sin(turn), 0, cos(turn))
            var mesh = MeshData()
            for inside in [out, -out] {
                mesh.addTexturedQuad(.zero, side * 4, side * 4 + [0, 4, 0], [0, 4, 0], uvA: [0, 0], uvB: [1, 0], uvC: [1, 1], uvD: [0, 1], awayFrom: inside * -5)
            }
            let (along, up) = WallRelief.tangents(mesh)
            #expect(along.count == mesh.positions.count && along.allSatisfy { simd_distance($0, side) < 1e-3 } && up.allSatisfy { simd_distance($0, [0, 1, 0]) < 1e-3 })
        }
    }

    @Test func naturalPathsStaySmooth() {
        for surface in RoadSurface.allCases { #expect((SurfaceRelief.shares(surface) == .zero) == (surface.isNatural || surface == .boardwalk)) }
    }

    @Test func theGraphsLookTheReliefUp() {
        for text in [GroundGraph.usda(finish: .relief), RoadGraph.usda(finish: .relief)] {
            for input in SurfaceRelief.Input.allCases { #expect(text.contains("inputs:\(input.rawValue)")) }
        }
        #expect(!GroundGraph.usda(finish: .noise).contains("relief") && !RoadGraph.usda().contains("relief"))
    }
}
