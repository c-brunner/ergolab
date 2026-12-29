// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Testing
import simd
@testable import ErgoLabKit

@Suite struct PlantDetailTests {
    private static let pattern = PlantDetail.pattern()
    private func value(_ x: Int, _ y: Int, _ channel: Int) -> Int { Int(Self.pattern[(y * PlantDetail.size + x) * 4 + channel]) }

    @Test func thePatternIsNeutralOnAverageAndHasNoSeam() {
        let size = PlantDetail.size
        #expect(Self.pattern.count == size * size * 4)
        for channel in 0..<3 {
            var sum = 0, seam = 0, inside = 0
            for y in 0..<size { for x in 0..<size { sum += value(x, y, channel) } }
            #expect(abs(Double(sum) / Double(size * size) - 128) < 3, "channel \(channel)")
            for i in 0..<size {
                seam += abs(value(size - 1, i, channel) - value(0, i, channel)) + abs(value(i, size - 1, channel) - value(i, 0, channel))
                inside += abs(value(200, i, channel) - value(201, i, channel)) + abs(value(i, 300, channel) - value(i, 301, channel))
            }
            #expect(Double(seam) < Double(inside) * 1.8, "channel \(channel): \(seam) against \(inside)")
        }
    }

    @Test func leavesNeedlesAndBarkAreToldApart() {
        typealias Index = ObjectPalette.Index
        let kinds = PlantDetail.kinds()
        func kind(_ index: Int) -> [UInt8] { Array(kinds[index * 4..<index * 4 + 3]) }
        #expect(kinds.count == ObjectPalette.count * 4)
        #expect(kind(Index.leaf) == [255, 0, 0] && kind(Index.coniferMid) == [0, 255, 0] && kind(Index.birch) == [0, 0, 255] && kind(Index.rock) == [0, 0, 255])
        // No colour is two things at once.
        for index in 0..<ObjectPalette.count { #expect(kind(index).filter { $0 > 0 }.count <= 1) }
    }

    @Test func theCoordinateHoldsColourSideAndHeight() {
        var mesh = MeshData()
        mesh.positions = [SIMD3(0, 100, 0), SIMD3(0, 122.5, 0), SIMD3(0, 190, 0), SIMD3(5, 104, 5)]
        mesh.normals = [SIMD3(1, 0, 0), SIMD3(0, 0, -1), SIMD3(0, 1, 0), SIMD3(0, 1, 0)]
        mesh.uvs = [SIMD2(0.1, 0.5), SIMD2(0.2, 0.5), SIMD2(0.3, 0.5), SIMD2(0.4, 0.5)]
        let made = PlantDetail.coordinates(mesh, trees: [.init(vertices: 0..<3, foot: 100)])
        #expect(made.map(\.x) == mesh.uvs.map(\.x))
        #expect(made[0].y == 0)
        #expect(abs(made[1].y - 1.45) < 0.001)
        #expect(abs(made[2].y - 2.9) < 0.001)       // (taller than the coordinate can hold: still the same side)
        #expect(made[3].y == 2)                     // (no tree: stands still)
    }

    @Test func aPieceOfRoadKnowsItsTrees() throws {
        typealias Index = ObjectPalette.Index
        let frame = LocalFrame(origin: GeoPoint(latitude: 47, longitude: 12)), end = frame.geo(east: 3000, north: 0)
        let route = LocalRoute(points: [GeoPoint(latitude: 47, longitude: 12), GeoPoint(latitude: end.latitude, longitude: end.longitude)], frame: frame)
        let params = SceneryParams(season: .summer, latitude: 47, baseHeight: 800, surface: .asphalt)
        let chunk = try #require(SceneryChunk.build(route: route, from: 1000, to: 1250, params: params) { _, _ in 800 })
        #expect(chunk.trees.count > 10 && chunk.trees.count == chunk.distantTrees.count)
        for (mesh, trees) in [(chunk.objects, chunk.trees), (chunk.distant, chunk.distantTrees)] {
            // One after the other, and nothing of a tree far below its foot.
            #expect(zip(trees, trees.dropFirst()).allSatisfy { $0.vertices.upperBound <= $1.vertices.lowerBound })
            #expect(trees.allSatisfy { !$0.vertices.isEmpty && $0.vertices.upperBound <= mesh.positions.count })
            #expect(trees.allSatisfy { tree in tree.vertices.allSatisfy { mesh.positions[$0].y > tree.foot - 1.5 } })
            // Posts stand still; every light leaf belongs to a tree (bushes and clumps share the other leaf colour).
            let inTrees = Set(trees.flatMap { Array($0.vertices) })
            func indices(_ index: Int) -> [Int] { mesh.uvs.indices.filter { mesh.uvs[$0] == ObjectPalette.uv(index) } }
            let posts = indices(Index.postWhite) + indices(Index.postRed), leaves = indices(Index.leafLight)
            #expect(!posts.isEmpty && !leaves.isEmpty)
            #expect(posts.allSatisfy { !inTrees.contains($0) } && leaves.allSatisfy(inTrees.contains))
        }
    }

    @Test func everyConnectionOfTheGraphLeadsSomewhere() {
        for lit in [false, true] {
            let text = PlantGraph.usda(lit: lit)
            var defined: Set<String> = [], node = ""
            for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if line.hasPrefix("def Shader") { node = "/" + line.split(separator: "\"")[1] }
                if line.contains(".connect") { continue }
                let words = line.split(separator: " ")
                if words.count >= 2, words[1].hasPrefix("outputs:") || (node.isEmpty && words[1].hasPrefix("inputs:")) { defined.insert(PlantGraph.materialPath + node + "." + words[1]) }
            }
            let targets = text.components(separatedBy: ".connect = <").dropFirst().map { String($0.prefix { $0 != ">" }) }
            #expect(targets.count > 50 && targets.allSatisfy(defined.contains))
            for input in PlantGraph.Input.allCases { #expect(targets.contains("\(PlantGraph.materialPath).inputs:\(input.rawValue)") == (lit || input != .glow)) }
        }
    }
}
