// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd
import Testing
@testable import ErgoLabKit

struct VineMeshTests {
    static let points = (0...10).map { SIMD2(Double($0) * 3, 20) }
    static func row(_ season: LiveSeason = .summer, near: Bool = true, rise: Double = 0) -> MeshData {
        var mesh = MeshData()
        VineMesh.add(points, points.map { 500 + $0.x * rise }, season: season, isNear: { _ in near }, into: &mesh)
        return mesh
    }
    /// The places of everything that has one of these colours.
    static func places(_ mesh: MeshData, _ colours: [Int]) -> [SIMD3<Float>] {
        let wanted = colours.map { ObjectPalette.uv($0).x }
        return zip(mesh.positions, mesh.uvs).filter { wanted.contains($0.1.x) }.map(\.0)
    }
    static let leaves = [ObjectPalette.Index.leaf, ObjectPalette.Index.bush]

    @Test func leavesStandOnStems() {
        let mesh = Self.row(), leaves = Self.places(mesh, Self.leaves)
        #expect(!leaves.isEmpty && leaves.allSatisfy { $0.y > 500.35 && $0.y < 501.95 && abs($0.z + 20) < 0.45 })
        // The wall of leaves is not straight.
        #expect(Set(leaves.map { ($0.y * 100).rounded() }).count > 30)
        let wood = Self.places(mesh, [ObjectPalette.Index.trunk])
        #expect(wood.contains { $0.y < 500 } && wood.contains { $0.y > 501.85 })
    }

    @Test func noLeavesInWinter() {
        for near in [true, false] {
            let mesh = Self.row(.winter, near: near)
            #expect(Self.places(mesh, Self.leaves).isEmpty && !Self.places(mesh, [ObjectPalette.Index.bare]).isEmpty && !Self.places(mesh, [ObjectPalette.Index.trunk]).isEmpty)
        }
    }

    @Test func farRowsAreSimpler() {
        #expect(Self.row(near: false).triangleCount * 2 < Self.row().triangleCount)
        #expect(Self.row(near: false).triangleCount < 120)          // 10 pieces of 3 m with a post every 6 m
    }

    @Test func rowsFollowTheSlopeAndAreMadeTheSameTwice() {
        let leaves = Self.places(Self.row(rise: 0.3), Self.leaves)
        #expect(leaves.allSatisfy { let over = $0.y - 500 - $0.x * 0.3; return over > 0.3 && over < 2 })
        #expect(Self.row().positions == Self.row().positions)
    }

    @Test func everythingHasADirection() {
        for season in LiveSeason.allCases {
            let mesh = Self.row(season)
            #expect(mesh.normals.count == mesh.positions.count && mesh.normals.allSatisfy { abs(simd_length($0) - 1) < 0.001 })
        }
    }
}

struct GreeneryTextureTests {
    @Test func everyCornerLiesInTheBandOfItsColour() {
        for season in [LiveSeason.summer, .winter] {
            var mesh = VineMeshTests.row(season, rise: 0.3)
            mesh.append(BarrierMesh.build(barriers: [OSMBarrier(kind: .hedge, points: [SIMD2(0, 0), SIMD2(20, 30)], height: 3)]) { east, _ in 700 + east * 0.2 }.hedges)
            let mapped = GreeneryTexture.mapped(mesh)
            #expect(mapped.positions == mesh.positions && mesh.positions.count == mesh.indices.count)
            for (old, new) in zip(mesh.uvs, mapped.uvs) {
                let rows = GreeneryTexture.Band.of(colour: old).rows, row = (1 - new.y) * Float(GreeneryTexture.height)
                #expect(row > Float(rows.lowerBound) + 7 && row < Float(rows.upperBound) - 7)
            }
        }
    }

    @Test func theLeavesKeepTheirColour() {
        for season in LiveSeason.allCases {
            let pixels = GreeneryTexture.bake(season: season), colours = ObjectPalette.colors(season: season)
            #expect(pixels.count == GreeneryTexture.width * GreeneryTexture.height * 4)
            for band in GreeneryTexture.Band.allCases {
                var sum = SIMD3<Float>.zero, least: UInt8 = 255, most: UInt8 = 0
                for row in band.rows { for column in 0..<GreeneryTexture.width {
                    let k = (row * GreeneryTexture.width + column) * 4
                    sum += SIMD3(Float(pixels[k]), Float(pixels[k + 1]), Float(pixels[k + 2])) / 255
                    least = min(least, pixels[k + 1]); most = max(most, pixels[k + 1])
                } }
                #expect(simd_reduce_max(simd_abs(sum / Float(band.rows.count * GreeneryTexture.width) - colours[band.colour])) < 0.09, "\(season) \(band)")
                #expect(most > least + 25)
            }
        }
        let bare = GreeneryTexture.bake(season: .summer), snowy = GreeneryTexture.bake(season: .summer, snow: 1)
        #expect(snowy[2] > bare[2])
    }
}
