// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

@Suite struct FinishConfettiTests {
    let confetti = FinishConfetti(centre: SIMD3(100, 50, -30), along: SIMD2(0, -1), halfRoad: 3)

    @Test func startsAtThePostsAndFliesOverTheRoad() throws {
        let post = FinishGate.postOffset(halfRoad: 3)
        #expect(confetti.pose(0, at: 0) == nil)
        for (i, piece) in confetti.pieces.enumerated() {
            #expect(abs(abs(piece.start.x - 100) - post) < 0.01)
            let later = try #require(confetti.pose(i, at: 1.5)).position
            #expect(abs(later.x - 100) < post + 1 && later.y > 50)
            #expect((later.x - 100) * (piece.start.x - 100) < (piece.start.x - 100) * (piece.start.x - 100) + 1)
        }
        let highest = confetti.pieces.indices.compactMap { confetti.pose($0, at: 1.2)?.position.y }.max() ?? 0
        #expect(highest > 50 + FinishGate.clearance)
    }

    @Test func comesDownAndStaysThere() throws {
        for i in confetti.pieces.indices {
            var last = try #require(confetti.pose(i, at: 0.6)).position
            for step in 1...130 {
                let now = try #require(confetti.pose(i, at: 0.6 + Double(step) * 0.1)).position
                #expect(simd_distance(now, last) < 1.6 && now.y >= confetti.ground)
                last = now
            }
            let one = try #require(confetti.pose(i, at: 13)), two = try #require(confetti.pose(i, at: 13.5))
            #expect(simd_distance(one.position, two.position) < 0.01 && one.position.y < 50.1)
            #expect(abs(one.orientation.act(SIMD3(0, 0, 1)).y) > 0.99)
        }
        #expect(confetti.pose(0, at: FinishConfetti.duration) == nil)
    }
}
