// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
@testable import ErgoLabKit

@Suite struct LoadComparisonTests {
    @Test func costIsTheMeanOfTheTurns() {
        var one = LoadComparison("Shadows")
        one.add(with: 25, without: 24)
        one.add(with: 26, without: 24)
        #expect(one.cost == 1.5)
        #expect(one.scatter == 0.5)
        #expect(one.line(noise: 0.2) == "Shadows: 1.50 ms (+-0.50)")
        #expect(one.line(noise: 2).contains("within the noise"))
        #expect(LoadComparison("Rays").line(noise: 0) == "Rays: not measured")
    }

    @Test func noiseIsTheLargestDifference() {
        var nothing = LoadComparison("Nothing")
        nothing.add(with: 24.1, without: 24)
        nothing.add(with: 24, without: 24.3)
        #expect(abs(nothing.noise - 0.3) < 1e-9)
    }

    /// On a chip whose frame time follows the work, the goal is reached in a few tries and not passed by far.
    @Test(arguments: [0.002, 0.014, 0.1]) func workGrowsToTheGoal(slope: Double) {
        var work = 50, tries = 0
        while let more = LoadComparison.moreWork(work, frame: 4 + slope * Double(work), goal: 24) { work = more; tries += 1 }
        #expect(tries < 14)
        #expect(4 + slope * Double(work) < 36)
    }
}
