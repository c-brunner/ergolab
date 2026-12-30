// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// Laundry beside houses, scarecrows on fields.
@Suite struct YardLifeTests {
    static let route = SkyAndShoreTests.long
    static let homes = (0..<80).map { k -> [SIMD2<Double>] in let x = 200 + Double(k) * 100; return [SIMD2(x, 18), SIMD2(x + 12, 18), SIMD2(x + 12, 27), SIMD2(x, 27)] }
    static func ground(_ land: LandClass, streets: [[SIMD2<Double>]] = [], rows: [[SIMD2<Double>]] = [], heightAt: @escaping (Double, Double) -> Double? = { _, _ in 500 }) -> YardLife.Ground {
        YardLife.Ground(landClass: { _ in land }, houses: homes, streets: streets, rows: rows, heightAt: heightAt)
    }

    @Test func laundryHangsBesideSomeHouses() {
        func lines(_ ground: YardLife.Ground) -> [YardLife.Line] { YardLife.lines(homes: Self.homes, route: Self.route, from: 0, to: 9000, on: ground) }
        let all = lines(Self.ground(.urban))
        #expect(all.count > 6 && all.count <= YardLife.limit)
        for line in all {
            for end in [line.a, line.b] {
                let p = SIMD2(Double(end.x), Double(-end.z))
                #expect(!Self.homes.contains { WaterBirds.isNear($0, p, 1.3) } && Self.route.distanceToRoute(east: p.x, north: p.y) > 6)
            }
            #expect(abs(simd_distance(line.a, line.b) - Float(YardLife.length)) < 0.01)
        }
        #expect(lines(Self.ground(.forest)).isEmpty && lines(Self.ground(.urban, heightAt: { _, _ in nil })).isEmpty)
        // On a slope only along it.
        #expect(lines(Self.ground(.urban, heightAt: { east, north in (east + north) * 0.4 })).allSatisfy { abs($0.a.y - $0.b.y) < 0.6 })
        // Not on a street: with one in front of the houses none hangs there.
        let street = lines(Self.ground(.urban, streets: [[SIMD2(0, 14), SIMD2(10_000, 14)]]))
        #expect(street.allSatisfy { abs($0.a.z + 14) > 4 && abs($0.b.z + 14) > 4 })
        let cloth = YardLife.laundry(all)
        #expect(cloth.triangleCount >= all.count * 3 * 2 * YardLife.columns * YardLife.rows && cloth.positions.allSatisfy { $0.y > 500.4 && $0.y < 502 } && cloth.positions == YardLife.laundry(all).positions)
        #expect(YardLife.hangsOut(season: .summer, sunElevation: 20, precipitation: .none) && !YardLife.hangsOut(season: .winter, sunElevation: 20, precipitation: .none) && !YardLife.hangsOut(season: .summer, sunElevation: 20, precipitation: .rain))
        #expect(LaundryGraph.usda().contains("<\(LaundryGraph.materialPath).inputs:light>"))
    }

    @Test func scarecrowsStandOnFieldsWithoutSprinklers() {
        func feet(_ ground: YardLife.Ground, _ season: LiveSeason = .summer) -> [SIMD3<Float>] { YardLife.scarecrows(route: Self.route, from: 0, to: 20_000, season: season, seed: 7, on: ground) }
        let free = YardLife.Ground(landClass: { _ in .farmland }) { _, _ in 500 }, all = feet(free)
        #expect(all.count > 8 && all.allSatisfy { abs($0.z) > 12.9 && abs($0.z) < 24.1 })
        #expect(feet(free, .winter).isEmpty && feet(YardLife.Ground(landClass: { _ in .meadow }) { _, _ in 500 }).isEmpty)
        #expect(feet(YardLife.Ground(landClass: { _ in .farmland }, rows: [[SIMD2(-10, -60), SIMD2(30_000, -60), SIMD2(30_000, 60), SIMD2(-10, 60)]]) { _, _ in 500 }).isEmpty)
        // On the same side none within the water of a sprinkler.
        let water = WaterJets.sprinklers(route: Self.route, from: 0, to: 20_000, seed: 7, isFree: { free.isField($0) }, heightAt: free.heightAt)
        #expect(!water.isEmpty && all.allSatisfy { one in water.allSatisfy { simd_distance($0, one) > Float(WaterJets.reach) } })
        var mesh = MeshData()
        YardLife.addScarecrow(at: .zero, facing: SIMD3(0, 0, -1), own: 1, into: &mesh)
        #expect(mesh.triangleCount < 1500 && mesh.positions.map(\.y).max()! < 2.15 && mesh.positions.map(\.y).max()! > 1.9)
    }

    @Test func aPieceIsOpenWhileHeightsAreMissing() {
        func piece(_ heightAt: @escaping (Double, Double) -> Double?) -> YardLife.Piece {
            YardLife.piece(route: Self.route, from: 0, to: 5000, season: .summer, seed: 7, wishes: .init(sprinklers: true, laundry: true, scarecrows: true), homes: Self.homes, on: YardLife.Ground(landClass: { $0.y < 10 ? .farmland : .urban }, houses: Self.homes, heightAt: heightAt))
        }
        let all = piece { _, _ in 500 }, none = piece { _, _ in nil }
        #expect(!all.isOpen && all.sprinklers > 0 && all.lines > 0 && all.scarecrows > 0 && !all.mesh.isEmpty && !all.water.isEmpty && !all.laundry.isEmpty)
        #expect(none.isOpen && none.sprinklers + none.lines + none.scarecrows == 0 && none.mesh.isEmpty)
    }
}
