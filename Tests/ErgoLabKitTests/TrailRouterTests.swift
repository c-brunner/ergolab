// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
@testable import ErgoLabKit

@Suite struct TrailRouterTests {
    private let a = GeoPoint(latitude: 47.0, longitude: 12.0)
    private let b = GeoPoint(latitude: 47.0, longitude: 12.010)
    private let middle = GeoPoint(latitude: 47.003, longitude: 12.005)

    /// A residential street of about 760 m from A to B and a path from A over a point 330 m to the north to B (about 1010 m).
    private func graph(_ profile: TrailProfile, detour: GeoPoint? = nil) -> TrailGraph {
        let street = TrailWay(tags: ["highway": "residential"], points: [a, b])
        let path = TrailWay(tags: ["highway": "path"], points: [a, detour ?? middle, b])
        return TrailGraph(ways: [street, path], profile: profile)
    }

    @Test func runnersTakeTheTrailAndRidersTheStreet() throws {
        let foot = try #require(graph(.foot).route(from: a, to: b))
        #expect(foot.contains { $0.latitude > 47.0025 })
        let bike = try #require(graph(.bike).route(from: a, to: b))
        #expect(bike.allSatisfy { abs($0.latitude - 47.0) < 1e-6 })
        #expect(CourseMath.totalDistance(foot) > CourseMath.totalDistance(bike) + 200)
    }

    @Test func aTrailThatIsMuchLongerIsNotWorthIt() throws {
        let far = GeoPoint(latitude: 47.006, longitude: 12.005)
        let line = try #require(graph(.foot, detour: far).route(from: a, to: b))
        #expect(line.allSatisfy { abs($0.latitude - 47.0) < 1e-6 })
    }

    @Test func thePointsAreMovedOntoTheNearestWay() throws {
        let tapped = GeoPoint(latitude: 47.0002, longitude: 12.003)
        let line = try #require(graph(.bike).route(from: tapped, to: b))
        #expect(abs(line[0].latitude - 47.0) < 1e-6)
        #expect(abs(line[0].longitude - 12.003) < 1e-5)
        // A second leg that starts where the first one ended starts at the same place.
        let again = try #require(graph(.bike).route(from: line[0], to: a))
        #expect(CourseMath.distance(again[0], line[0]) < 0.5)
    }

    @Test func farFromEveryWayThereIsNoRoute() {
        #expect(graph(.foot).route(from: GeoPoint(latitude: 47.01, longitude: 12.005), to: b) == nil)
    }

    @Test func separateNetworksAreNotConnected() {
        let island = TrailWay(tags: ["highway": "path"], points: [GeoPoint(latitude: 47.02, longitude: 12.0), GeoPoint(latitude: 47.02, longitude: 12.01)])
        let street = TrailWay(tags: ["highway": "residential"], points: [a, b])
        let both = TrailGraph(ways: [street, island], profile: .foot)
        #expect(both.route(from: a, to: GeoPoint(latitude: 47.02, longitude: 12.01)) == nil)
    }

    @Test func twoPointsOnOneSegmentAreJoinedDirectly() throws {
        let street = TrailWay(tags: ["highway": "track"], points: [a, b])
        let graph = TrailGraph(ways: [street], profile: .foot)
        let line = try #require(graph.route(from: GeoPoint(latitude: 47.0, longitude: 12.002), to: GeoPoint(latitude: 47.0001, longitude: 12.008)))
        #expect(line.count == 2)
        #expect(abs(CourseMath.totalDistance(line) - 455) < 15)
    }

    @Test func aRouteVisitsTheNodesWhereWaysMeet() throws {
        // A Y: two paths share the node X and reach C and D from there.
        let x = GeoPoint(latitude: 47.001, longitude: 12.002), c = GeoPoint(latitude: 47.003, longitude: 12.004), d = GeoPoint(latitude: 47.0, longitude: 12.005)
        let first = TrailWay(tags: ["highway": "path"], points: [a, x, c])
        let second = TrailWay(tags: ["highway": "path"], points: [x, d])
        let line = try #require(TrailGraph(ways: [first, second], profile: .foot).route(from: a, to: d))
        #expect(line.contains { abs($0.latitude - x.latitude) < 1e-7 && abs($0.longitude - x.longitude) < 1e-7 })
        #expect(abs(line.last!.latitude - d.latitude) < 1e-6)
    }

    @Test func theCostsFollowTheSport() {
        func foot(_ tags: [String: String]) -> Double? { TrailCost.factor(tags, profile: .foot) }
        func bike(_ tags: [String: String]) -> Double? { TrailCost.factor(tags, profile: .bike) }
        #expect(foot(["highway": "path"]) == 1.0)
        #expect(foot(["highway": "residential"]) == 1.6)
        #expect(foot(["highway": "steps"]) == 1.5)
        #expect(foot(["highway": "motorway"]) == nil)
        #expect(foot(["highway": "trunk"]) == nil && foot(["highway": "trunk", "foot": "yes"]) == 5)
        #expect(foot(["highway": "path", "access": "private"]) == nil)
        #expect(foot(["highway": "path", "access": "private", "foot": "yes"]) == 1.0)
        #expect(foot(["highway": "path", "foot": "no"]) == nil)
        #expect(foot(["highway": "path", "sac_scale": "mountain_hiking"]) == 1.15)
        #expect(foot(["highway": "path", "sac_scale": "demanding_alpine_hiking"]) == nil)
        #expect(foot(["highway": "path", "trail_visibility": "no"]) == nil)
        #expect(foot(["highway": "path", "trail_visibility": "bad"]) == 2.0)
        #expect(bike(["highway": "cycleway"]) == 0.9)
        #expect(bike(["highway": "path"]) == 1.9 && bike(["highway": "path", "bicycle": "designated"]) == 1.1)
        #expect(bike(["highway": "steps"]) == nil && bike(["highway": "footway"]) == nil && bike(["highway": "footway", "bicycle": "yes"]) == 1.3)
        #expect(bike(["highway": "track", "tracktype": "grade4"]) == 1.9)
        #expect(bike(["highway": "path", "mtb:scale": "3"]) == nil)
        #expect(abs((bike(["highway": "track", "mtb:scale": "1"]) ?? 0) - 1.43) < 1e-9)
        #expect(bike(["highway": "primary"]) == 2.4 && bike(["highway": "path", "bicycle": "no"]) == nil)
        #expect(TrailCost.factor([:], profile: .foot) == nil)
    }

    @Test func theSportPicksTheProfile() {
        #expect(TrailProfile(sport: .running) == .foot)
        #expect(TrailProfile(sport: .cycling) == .bike)
    }

    @Test func theBoxCoversTheLegWithAMarginOnTheGrid() throws {
        let box = try #require(TrailQuery.box(from: a, to: b))
        #expect(box.south <= 46.99 + 1e-9 && box.north >= 47.01 - 1e-9)
        #expect(box.west <= 11.99 + 1e-9 && box.east >= 12.02 - 1e-9)
        for value in [box.south, box.west, box.north, box.east] { #expect(abs(value / TrailQuery.grid - (value / TrailQuery.grid).rounded()) < 1e-6) }
        #expect(TrailQuery.box(from: a, to: GeoPoint(latitude: 47.5, longitude: 12.0)) == nil)
        #expect(TrailQuery.key(box).hasPrefix("trail-"))
        #expect(TrailQuery.query(box).contains("out geom"))
    }

    @Test func theParserReadsWaysWithTheirTags() {
        let json = """
        {"elements":[
          {"type":"way","id":1,"tags":{"highway":"path","sac_scale":"hiking"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.001,"lon":12.001}]},
          {"type":"way","id":2,"tags":{"name":"no highway"},"geometry":[{"lat":47.0,"lon":12.0},{"lat":47.001,"lon":12.001}]},
          {"type":"way","id":3,"tags":{"highway":"track"},"geometry":[{"lat":47.0,"lon":12.0}]},
          {"type":"node","id":4,"lat":47.0,"lon":12.0}
        ]}
        """
        let ways = TrailQuery.parse(Data(json.utf8))
        #expect(ways.count == 1)
        #expect(ways.first?.tags["sac_scale"] == "hiking" && ways.first?.points.count == 2)
        #expect(TrailQuery.parse(Data("nothing".utf8)).isEmpty)
    }

    @Test func theHeapGivesTheSmallestFirst() {
        var heap = MinHeap()
        for (priority, value) in [(5.0, 5), (1.0, 1), (3.0, 3), (2.0, 2), (4.0, 4), (0.5, 0)] { heap.push(priority, value) }
        var out: [Int] = []
        while let (_, value) = heap.pop() { out.append(value) }
        #expect(out == [0, 1, 2, 3, 4, 5])
    }
}
