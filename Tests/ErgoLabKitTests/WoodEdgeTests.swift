// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
import simd
@testable import ErgoLabKit

/// Beehives, raised hides and log piles at the edges of woods.
@Suite struct WoodEdgeTests {
    static let route = SkyAndShoreTests.long          // (20 km to the east)
    static func ground(land: @escaping (SIMD2<Double>) -> LandClass, houses: [[SIMD2<Double>]] = [], tracks: [[SIMD2<Double>]] = [], isPath: Bool = false, heightAt: @escaping (Double, Double) -> Double? = { _, _ in 500 }) -> WoodEdge.Ground {
        WoodEdge.Ground(yard: .init(landClass: land, houses: houses, heightAt: heightAt), hasTrees: { land($0) == .forest }, tracks: tracks, isPath: { _ in isPath })
    }
    static func at(_ p: SIMD3<Float>) -> SIMD2<Double> { SIMD2(Double(p.x), Double(-p.z)) }
    static func all(_ ground: WoodEdge.Ground, isSouth: Bool = false, isWinter: Bool = false, wishes: LandLife.Wishes = .init(hives: true, hides: true, logs: true)) -> [LandLife.Piece] {
        (0..<20).map { LandLife.piece(route: route, from: Double($0) * 1000, to: Double($0 + 1) * 1000, seed: 7, wishes: wishes, isSouth: isSouth, isWinter: isWinter, snowLine: 2900, on: ground) }
    }
    /// A meadow of 40 m on both sides, then wood.
    static let meadow: @Sendable (SIMD2<Double>) -> LandClass = { abs($0.y) < 40 ? .meadow : .forest }

    @Test func hivesStandAtTheSunnyEdge() {
        let pieces = Self.all(Self.ground(land: Self.meadow)), hives = pieces.flatMap(\.hives)
        #expect(hives.count > 12 && pieces.allSatisfy { $0.hives.count <= 3 && !$0.isOpen })
        // The wood in the north has the sun in front of it; south of the equator the other one.
        #expect(hives.allSatisfy { let p = Self.at($0); return p.y > 25 && p.y < 40 })
        #expect(Self.all(Self.ground(land: Self.meadow), isSouth: true).flatMap(\.hives).allSatisfy { Self.at($0).y < -25 })
        #expect(pieces.allSatisfy { $0.bees.isEmpty == $0.hives.isEmpty && $0.bees.normals.allSatisfy { $0.z > 0.8 } })
        for row in Beehives.rows(route: Self.route, from: 0, to: 20_000, isSouth: false, on: Self.ground(land: Self.meadow)) {
            #expect((3...8).contains(row.count))
            var mesh = MeshData()
            Beehives.add(row, hasSnow: true, into: &mesh)
            #expect(mesh.positions.allSatisfy { $0.y > 499.6 && $0.y < 501.4 } && mesh.triangleCount < 1500)
        }
        // Not beside a railway or a stream.
        var beside = Self.ground(land: Self.meadow)
        beside.lines = [[SIMD2(-10, 32), SIMD2(25_000, 32)]]
        #expect(Beehives.rows(route: Self.route, from: 0, to: 20_000, isSouth: false, on: beside).isEmpty)
        #expect(Self.all(Self.ground(land: { _ in .forest })).allSatisfy(\.hives.isEmpty) && Self.all(Self.ground(land: { _ in .meadow })).allSatisfy { $0.mesh.isEmpty })
        let sky = WeatherChoice.partlyCloudy.conditions
        #expect(Beehives.fly(season: .summer, sunElevation: 40, sky: sky, precipitation: .none) && !Beehives.fly(season: .winter, sunElevation: 20, sky: sky, precipitation: .none) && !Beehives.fly(season: .summer, sunElevation: 40, sky: sky, precipitation: .rain) && !Beehives.fly(season: .summer, sunElevation: -5, sky: sky, precipitation: .none))
    }

    @Test func hidesLookOverTheMeadow() {
        let land: (SIMD2<Double>) -> LandClass = { abs($0.y) < 70 ? .meadow : .forest }, hides = RaisedHide.hides(route: Self.route, from: 0, to: 20_000, on: Self.ground(land: land))
        #expect(hides.count > 8 && hides.count <= 29 && Set(hides.map(\.isBox)).count == 2)
        for hide in hides {
            #expect(abs(hide.place.y) > 58 && abs(hide.place.y) < 68 && hide.facing.y * hide.place.y < 0)
            var mesh = MeshData()
            RaisedHide.add(hide, hasSnow: false, into: &mesh)
            #expect(mesh.positions.allSatisfy { $0.y > 499.4 && $0.y < 505.6 } && mesh.positions.map(\.y).max()! > 503.4 && mesh.triangleCount < 900)
        }
        // Not near the way, not near a house, not where the wood begins at once.
        #expect(RaisedHide.hides(route: Self.route, from: 0, to: 20_000, on: Self.ground(land: { abs($0.y) < 20 ? .meadow : .forest })).isEmpty)
        let houses = (0..<200).map { k -> [SIMD2<Double>] in let x = Double(k) * 100; return [SIMD2(x, 50), SIMD2(x + 10, 50), SIMD2(x + 10, 58), SIMD2(x, 58)] }
        #expect(RaisedHide.hides(route: Self.route, from: 0, to: 20_000, on: Self.ground(land: land, houses: houses)).allSatisfy { $0.place.y < 0 })
    }

    @Test func logsNeverLieOnTheWay() {
        func piles(_ land: @escaping (SIMD2<Double>) -> LandClass, isPath: Bool = false, tracks: [[SIMD2<Double>]] = []) -> [LogPiles.Pile] { LogPiles.piles(route: Self.route, from: 0, to: 20_000, on: Self.ground(land: land, tracks: tracks, isPath: isPath)) }
        // In the wood they lie on the strip beside the road that has no trees, at its edge on the grass.
        let inside = piles { _ in .forest }, edge = piles { abs($0.y) < 12 ? .meadow : .forest }
        #expect(inside.count > 20 && edge.count > 20)
        for pile in inside + edge {
            let across = LogPiles.width(pile.wide) / 2
            #expect(abs(pile.place.y) - across > 3 + LogPiles.besideRoad - 0.01 && abs(pile.along.x) > 0.99)
            var mesh = MeshData()
            LogPiles.add(pile, hasSnow: false, into: &mesh)
            #expect(mesh.positions.allSatisfy { abs($0.z) > 3.8 && $0.y > 499.5 && $0.y < 502.2 } && mesh.triangleCount < 1850)
        }
        #expect(inside.allSatisfy { abs($0.place.y) + LogPiles.width($0.wide) / 2 < 6.7 })
        #expect(piles({ _ in .meadow }).isEmpty && piles({ _ in .forest }, isPath: true).isEmpty)
        // At a track in the meadow beside a wood.
        let track = (0...100).map { SIMD2(Double($0) * 200, 30.0) }, atTrack = piles({ $0.y > 38 ? .forest : .meadow }, tracks: [track])
        #expect(!atTrack.isEmpty && atTrack.allSatisfy { abs($0.place.y - 30) > 3 })
        // A slope is too steep.
        #expect(LogPiles.piles(route: Self.route, from: 0, to: 20_000, on: Self.ground(land: { _ in .forest }, heightAt: { $1 * 0.7 + $0 * 0 })).isEmpty)
    }

    @Test func aSwitchMovesNothingAndSnowOnlyCovers() {
        let ground = Self.ground(land: { abs($0.y) < 45 ? .meadow : .forest }), all = Self.all(ground), winter = Self.all(ground, isWinter: true), hives = Self.all(ground, wishes: .init(hives: true, hides: false, logs: false))
        #expect(all.map(\.hives) == winter.map(\.hives) && all.map(\.hides) == winter.map(\.hides) && all.map(\.logs) == winter.map(\.logs) && all.map(\.hives) == hives.map(\.hives) && hives.allSatisfy { $0.hides.isEmpty && $0.logs.isEmpty })
        let snow = ObjectPalette.uv(ObjectPalette.Index.snow)
        #expect(winter.contains { $0.mesh.uvs.contains(snow) } && !all.contains { $0.mesh.uvs.contains(snow) })
        #expect(all.map(\.mesh) == Self.all(ground).map(\.mesh))
        for piece in all { for a in piece.hives { for b in piece.logs + piece.hides { #expect(simd_distance(a, b) > 5) } } }
        // Nothing without heights; it is tried again.
        let unknown = Self.all(Self.ground(land: { abs($0.y) < 45 ? .meadow : .forest }, heightAt: { _, _ in nil }))
        #expect(unknown.allSatisfy { $0.mesh.isEmpty } && unknown.contains(where: \.isOpen))
    }

    @Test func theGraphOfTheBeesIsWhole() {
        let text = BeeGraph.usda()
        var defined: Set<String> = [], node = ""
        for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("def Shader") { node = "/" + line.split(separator: "\"")[1] }
            let words = line.split(separator: " ")
            if !line.contains(".connect"), words.count >= 2, words[1].hasPrefix("outputs:") || (node.isEmpty && words[1].hasPrefix("inputs:")) { defined.insert(BeeGraph.materialPath + node + "." + words[1]) }
        }
        let targets = text.components(separatedBy: ".connect = <").dropFirst().map { String($0.prefix { $0 != ">" }) }
        #expect(targets.count > 50 && targets.allSatisfy(defined.contains) && targets.contains("\(BeeGraph.materialPath).inputs:light"))
    }
}
