// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
@testable import ErgoLabKit

/// The frame of the finish of the ground and the road.
@Suite struct SurfaceFinishTests {
    static let all: SurfaceFinish = [.noise, .relief, .roughness, .snowGlow]

    @Test func withoutAFinishTheGraphsAreAsBefore() {
        for text in [GroundGraph.usda(), RoadGraph.usda(lit: true)] { #expect(!text.contains("finishSun")) }
        #expect(SurfaceFinish(RenderFeature.standard) == Self.all && SurfaceFinish(Set(RenderFeature.allCases)) == Self.all && SurfaceFinish([]).isEmpty)
        // The costly ones are not on from the start.
        #expect(RenderFeature.standard.isDisjoint(with: [.skylight, .softshadows, .mirror, .blur]))
    }

    @Test func theGraphsAreWhole() {
        for lit in [false, true] {
            for finish in [Self.all, .noise, .relief, .roughness, .snowGlow] {
                let ground = GraphText(GroundGraph.usda(lit: lit, finish: finish), material: GroundGraph.materialPath), road = GraphText(RoadGraph.usda(lit: lit, finish: finish), material: RoadGraph.materialPath)
                #expect(ground.isWhole && road.isWhole)
            }
        }
        for input in SurfaceFinish.Input.allCases { #expect(GroundGraph.usda(finish: Self.all).contains("inputs:\(input.rawValue) = ")) }
    }

    @Test func theSharedLightIsAWholeGraph() {
        var b = ReflectionGraph.Builder(root: "/Root/X")
        let place = SurfaceFinish.Place(kind: .road, world: ("a", "b", "c"), eye: ("d", "e", "f"), away: "g", root: "/Root/X")
        let normal = b.vector("ND_constant_vector3", ["float3 value = (0, 1, 0)"]), rough = b.number("ND_constant_float", ["float value = 0.4"])
        #expect(SurfaceLight.colour(&b, "c", normal: normal, roughness: rough, at: place) != "c" && b.nodes.count > 20)
        #expect(Set(RoadSurface.allCases.map(\.finishCode)).count == RoadSurface.allCases.count && RoadSurface.allCases.allSatisfy { $0.finishCode >= 1 })
    }
}
