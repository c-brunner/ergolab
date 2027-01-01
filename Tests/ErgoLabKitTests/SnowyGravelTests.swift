// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
@testable import ErgoLabKit

/// The ride's gravel road in winter: trodden snow above the snow line, and below it no summer grass at its edges.
struct SnowyGravelTests {
    /// Mean colour (red, green, blue) between two places across the road.
    private func mean(_ from: Double, _ to: Double, snowy: Bool, season: LiveSeason) -> [Double] {
        let width = 128, height = 64, pixels = RoadTextureBaker.bake(surface: .gravel, width: width, height: height, snowy: snowy, season: season)
        var sum = [0.0, 0, 0], count = 0.0
        for row in 0..<height { for column in Int(from * Double(width))..<Int(to * Double(width)) {
            for c in 0..<3 { sum[c] += Double(pixels[(row * width + column) * 4 + c]) }
            count += 1
        } }
        return sum.map { $0 / count }
    }

    @Test func snowLiesOnGravelAboveTheSnowLineButNotOnAsphalt() {
        #expect(SceneryRules.isSnowy(.gravel, altitude: 1500, snowLine: 900, inTunnel: false))
        #expect(!SceneryRules.isSnowy(.gravel, altitude: 700, snowLine: 900, inTunnel: false))
        #expect(!SceneryRules.isSnowy(.gravel, altitude: 1500, snowLine: 900, inTunnel: true))
        #expect(!SceneryRules.isSnowy(.asphalt, altitude: 1500, snowLine: 900, inTunnel: false))
    }

    @Test func snowyGravelIsWhiteWithDarkerWheelTracks() {
        let edge = mean(0, 0.1, snowy: true, season: .winter), middle = mean(0.46, 0.54, snowy: true, season: .winter), track = mean(0.27, 0.33, snowy: true, season: .winter)
        #expect(edge.allSatisfy { $0 > 200 } && middle.allSatisfy { $0 > 200 })
        #expect(track[2] < middle[2] - 15)
    }

    @Test func theVergeHasTheColourOfTheSeason() {
        let winter = mean(0, 0.04, snowy: false, season: .winter), summer = mean(0, 0.04, snowy: false, season: .summer)
        #expect(winter[0] >= winter[1])
        #expect(summer[1] > summer[0])
    }

    @Test func stonesHardlyShowThroughTroddenSnow() {
        for surface in RoadSurface.allCases {
            for (bare, snowy) in [(RoadDetail.shares(surface), RoadDetail.shares(surface, snowy: true)), (SurfaceRelief.shares(surface), SurfaceRelief.shares(surface, snowy: true))] {
                #expect(snowy.x <= bare.x * 0.25 && snowy.y == 0 && snowy.z <= bare.z * 0.25)
            }
        }
        #expect(SurfaceRelief.shares(.gravel, snowy: true).z > 0)
    }
}
