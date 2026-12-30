// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

/// What did not hold in a long loop: how often, by line. (`#expect` for every frame would take minutes.)
private struct Broken { var lines: [Int: Int] = [:]; mutating func unless(_ holds: Bool, _ line: Int = #line) { if !holds { lines[line, default: 0] += 1 } } }

/// The golden eagle, swallows, crows, fox and hare.
@Suite struct WildAnimalTests {
    static let route = SkyAndShoreTests.long
    static let clear = SkyConditions(cloudCover: 0.2, fog: 0), fog = SkyConditions(cloudCover: 0.9, fog: 0.85)
    /// The way runs along y = 0. Houses every 200 m on one side, a wood beyond 45 m on both sides, a slope across it.
    static let houses = (0..<60).map { k -> [SIMD2<Double>] in let x = 100 + Double(k) * 200; return [SIMD2(x, 15), SIMD2(x + 14, 15), SIMD2(x + 14, 25), SIMD2(x, 25)] }
    static func land(_ kind: LandClass, _ season: LiveSeason, wood: Double = 45, houses: [[SIMD2<Double>]] = houses, lines: [(points: [SIMD2<Double>], half: Double)] = [], heightAt: @escaping (Double, Double) -> Double? = { 500 + $0 * 0.01 + $1 * 0.08 }) -> WildLand {
        WildLand(route: route, season: season, treeline: 1900, ground: YardLife.Ground(landClass: { abs($0.y) > wood ? .forest : kind }, houses: houses, heightAt: heightAt), lines: lines)
    }
    static func flat(_ p: SIMD3<Float>) -> SIMD2<Double> { SIMD2(Double(p.x), Double(-p.z)) }
    static func ground(_ p: SIMD3<Float>) -> Float { let q = flat(p); return Float(500 + q.x * 0.01 + q.y * 0.08) }
    static func ahead(_ q: simd_quatf) -> SIMD3<Float> { q.act(SIMD3(0, 0, -1)) }

    @Test func theyHaveTheirSeasonsHoursAndWeather() {
        func crows(_ s: LiveSeason, _ sun: Double = 20, _ p: PrecipitationKind = .none, _ sky: SkyConditions = Self.clear) -> Bool { FieldCrows.areOut(season: s, sunElevation: sun, sky: sky, precipitation: p) }
        #expect(crows(.autumn) && crows(.winter) && crows(.spring) && !crows(.summer) && !crows(.autumn, -2) && !crows(.winter, 20, .snow) && !crows(.autumn, 20, .none, Self.fog))
        func swallows(_ s: LiveSeason, _ sun: Double = 20, _ p: PrecipitationKind = .none) -> Bool { Swallows.fly(season: s, sunElevation: sun, sky: Self.clear, precipitation: p) }
        #expect(swallows(.spring) && swallows(.summer) && !swallows(.autumn) && !swallows(.winter) && !swallows(.summer, 1) && !swallows(.summer, 20, .rain))
        #expect(GoldenEagle.flies(sunElevation: 10, sky: Self.clear, precipitation: .none) && !GoldenEagle.flies(sunElevation: 1, sky: Self.clear, precipitation: .none) && !GoldenEagle.flies(sunElevation: 10, sky: Self.fog, precipitation: .none))
        #expect(!GoldenEagle.flies(sunElevation: 10, sky: Self.clear, precipitation: .rain) && !GoldenEagle.flies(sunElevation: 10, sky: Self.clear, precipitation: .snow))
        #expect(Fox.isOut(sunElevation: 2, precipitation: .none) && Fox.isOut(sunElevation: -40, precipitation: .snow) && !Fox.isOut(sunElevation: 8, precipitation: .none) && !Fox.isOut(sunElevation: -10, precipitation: .rain))
        #expect(Hare.isOut(sunElevation: 8, precipitation: .none) && Hare.isOut(sunElevation: -5, precipitation: .none) && !Hare.isOut(sunElevation: 30, precipitation: .none) && !Hare.isOut(sunElevation: -20, precipitation: .none) && !Hare.isOut(sunElevation: 8, precipitation: .rain))
    }

    @Test func aTrackIsFollowedEvenly() {
        let circle = WildTrack((0..<90).map { let a = Float($0) / 90 * 2 * .pi; return SIMD3(cos(a) * 20, 5, -sin(a) * 20) }, step: 1, isClosed: true)
        #expect(abs(circle.length - 40 * .pi) < 0.5 && simd_distance(circle.place(3), circle.place(3 + circle.length)) < 0.01)
        for k in 0..<200 {
            let s = Float(k) * 0.7, d = simd_distance(circle.place(s), circle.place(s + 0.5))
            // (Against the clock, so to the left.)
            #expect(abs(d - 0.5) < 0.03 && abs(circle.bend(s, reach: 3) - 0.05) < 0.01)
        }
        let line = WildTrack([SIMD3(0, 0, 0), SIMD3(10, 0, 0)], step: 1)
        #expect(line.place(-3) == SIMD3(0, 0, 0) && line.place(40) == SIMD3(10, 0, 0) && simd_distance(line.place(4.5), SIMD3(4.5, 0, 0)) < 0.001 && simd_distance(Self.ahead(WildTrack.orientation(line.ahead(5, reach: 1))), SIMD3(1, 0, 0)) < 0.001)
    }

    // MARK: Crows

    @Test func crowsPeckOnFieldsAndFlyAway() {
        var broken = Broken()
        defer { #expect(broken.lines == [:]) }
        let pieces = 0..<60, all = pieces.compactMap { FieldCrows.flock(piece: $0, on: Self.land(.farmland, .autumn)) }
        let flocks = all.flatMap { $0 }
        #expect(all.count == 60 && flocks.count > 25 && flocks.allSatisfy { (4...7).contains($0.birds.count) })
        #expect(flocks == pieces.compactMap { FieldCrows.flock(piece: $0, on: Self.land(.farmland, .autumn)) }.flatMap { $0 })
        #expect(pieces.allSatisfy { FieldCrows.flock(piece: $0, on: Self.land(.meadow, .autumn)) == [] && FieldCrows.flock(piece: $0, on: Self.land(.farmland, .summer)) == [] })
        #expect(pieces.contains { FieldCrows.flock(piece: $0, on: Self.land(.farmland, .autumn, heightAt: { _, _ in nil })) == nil })
        for flock in flocks {
            for bird in flock.birds {
                var frames = Set<Int>()
                for k in 0..<400 {
                    let pose = FieldCrows.pose(bird, of: flock, time: Double(k) * 0.1, flying: nil, away: 50), p = Self.flat(pose.position)
                    // On the ground, on the field, not on the way and not in a house.
                    broken.unless(abs(pose.position.y - Self.ground(pose.position)) < 0.02 && abs(p.y) > 6.5 && !Self.houses.contains { PolygonTriangulator.contains($0, p) } && pose.frame < FieldCrows.walk + FieldCrows.peck && pose.clear == 1)
                    frames.insert(pose.frame)
                }
                broken.unless(frames.count > FieldCrows.walk)
                var before = FieldCrows.pose(bird, of: flock, time: 90, flying: 0, away: 30)
                for k in 1...900 {
                    let t = Double(k) / 60, pose = FieldCrows.pose(bird, of: flock, time: 90 + t, flying: t, away: 30), step = pose.position - before.position
                    // No jump, never into the ground, and it looks where it flies.
                    broken.unless(simd_length(step) < 0.35 && pose.position.y > Self.ground(pose.position) - 0.02)
                    if t > bird.delay + 2 { broken.unless(simd_dot(simd_normalize(step), Self.ahead(pose.orientation)) > 0.9 && abs(Self.flat(pose.position).y) > 6) }
                    before = pose
                }
                let end = FieldCrows.pose(bird, of: flock, time: 90 + FieldCrows.gone, flying: FieldCrows.gone, away: 30)
                broken.unless(end.clear == 0 && end.position.y > Self.ground(end.position) + 12)
            }
        }
    }

    // MARK: Fox

    @Test func theFoxLooksAndTrotsIntoTheWood() {
        var broken = Broken()
        defer { #expect(broken.lines == [:]) }
        let walks = (0..<40).compactMap { Fox.walk(piece: $0, on: Self.land(.meadow, .summer)) }.flatMap { $0 }
        #expect(walks.count > 8 && (0..<40).allSatisfy { Fox.walk(piece: $0, on: Self.land(.meadow, .summer, wood: 400)) == [] })
        for walk in walks {
            #expect(walk.track.places.allSatisfy { abs(Self.flat($0).y) > Fox.wayOff - 0.5 && abs($0.y - Self.ground($0)) < 0.01 } && abs(Self.flat(walk.track.places.last!).y) > 45 && walk.edge < walk.track.length - 8)
            // Slow and fast riders, and one that stands.
            for speed: Float in [0, 2, 8, 17] {
                var state = Fox.State(), moods: [Fox.Mood] = [.walks], rider = Self.flat(walk.track.places[0]).x - 240, away: Float = 999, before = Fox.pose(state, walk, away: 100)
                for _ in 0..<(60 * 130) {
                    rider += Double(speed) / 60
                    let place = SIMD3(Float(rider), walk.track.places[0].y, 0)
                    away = simd_distance(place, before.position)
                    Fox.step(&state, walk, dt: 1.0 / 60, away: away, bearing: Fox.bearing(from: before, to: place))
                    let pose = Fox.pose(state, walk, away: away), step = pose.position - before.position
                    broken.unless(simd_length(step) < 0.08 && pose.frame < Fox.frames)
                    if simd_length(step) > 0.02 { broken.unless(simd_dot(simd_normalize(step), Self.ahead(pose.orientation)) > 0.85) }
                    if state.mood == .looks, state.since > 1.2, abs(Fox.bearing(from: pose, to: place)) < 1.3 { broken.unless(simd_dot(simd_normalize((place - pose.position) * SIMD3(1, 0, 1)), Self.ahead(pose.orientation * simd_quatf(angle: state.side, axis: [0, 1, 0]))) > 0.94) }
                    if state.mood != moods.last { moods.append(state.mood) }
                    before = pose
                }
                if speed == 0 { broken.unless(state == Fox.State() || state.way == 0) } else { broken.unless(moods.suffix(3) == [.looks, .trots, .isGone] && before.clear == 0) }
            }
        }
    }

    /// It never stops with a paw in the air.
    @Test func theFoxStandsOnFourPaws() {
        let walk = (0..<40).lazy.compactMap { Fox.walk(piece: $0, on: Self.land(.meadow, .summer))?.first }.first!
        var state = Fox.State(), still = 0
        for _ in 0..<(60 * 60) {
            let before = state.way
            Fox.step(&state, walk, dt: 1.0 / 60, away: 120, bearing: 0)
            if state.mood == .sniffs, state.way == before { still += 1; #expect(abs(state.phase * 4 - (state.phase * 4).rounded()) < 0.02) }
        }
        #expect(still > 300 && state.way <= walk.edge + 0.2)
    }

    // MARK: Hare

    @Test func theHareRunsInZigzags() {
        var broken = Broken()
        defer { #expect(broken.lines == [:]) }
        let fence = [(points: [SIMD2(0.0, -30.0), SIMD2(9000, -30)], half: 0.3)]
        let seats = (0..<60).compactMap { Hare.seat(piece: $0, on: Self.land(.meadow, .summer)) }.flatMap { $0 }, far = (0..<60).compactMap { Hare.seat(piece: $0, on: Self.land(.meadow, .summer, wood: 900)) }.flatMap { $0 }
        #expect(seats.count > 20 && seats.allSatisfy(\.hides) && far.count > 20 && far.allSatisfy { !$0.hides && $0.track.length > 70 })
        // Nobody runs through a fence.
        #expect((0..<30).compactMap { Hare.seat(piece: $0, on: Self.land(.meadow, .summer, lines: fence)) }.flatMap { $0 }.allSatisfy { $0.track.places.allSatisfy { Self.flat($0).y > -29.4 } })
        for seat in seats + far {
            #expect(seat.track.places.allSatisfy { p in abs(Self.flat(p).y) > 8 && !Self.houses.contains { PolygonTriangulator.contains($0, Self.flat(p)) } })
            var state = Hare.State()
            for k in 0..<600 { Hare.step(&state, seat, dt: 1.0 / 60, time: Double(k) / 60, away: 100) }
            #expect(state.running == nil && state.raise < 0.8)
            for k in 0..<60 { Hare.step(&state, seat, dt: 1.0 / 60, time: Double(k) / 60, away: 50) }
            #expect(state.running == nil && state.raise > 0.9)
            var before = Hare.pose(state, seat, time: 0, away: 24), turns = Set<Bool>()
            for k in 0..<1500 where !state.isGone {
                // (It runs on when the rider has gone past.)
                Hare.step(&state, seat, dt: 1.0 / 60, time: Double(k) / 60, away: k == 0 ? 24 : 90)
                let pose = Hare.pose(state, seat, time: 0, away: 0), step = pose.position - before.position
                broken.unless(simd_length(step) < 0.25)
                if let running = state.running, running > 0.6, !state.isGone, simd_length(step) > 0.05 {
                    broken.unless(simd_dot(simd_normalize(step), Self.ahead(pose.orientation)) > 0.8)
                    let bend = seat.track.bend(Hare.way(running), reach: 1.6)
                    if abs(bend) > 0.05 { turns.insert(bend > 0) }
                }
                before = pose
            }
            #expect(state.isGone && before.clear < 0.05 && turns.count == 2)
        }
    }

    // MARK: Swallows and the eagle

    @Test func swallowsFlyPastEverything() {
        var broken = Broken()
        defer { #expect(broken.lines == [:]) }
        let all = (0..<40).compactMap { Swallows.swallows(piece: $0, on: Self.land(.meadow, .summer)) }, birds = all.flatMap { $0 }
        #expect(all.count == 40 && birds.count > 40 && all.allSatisfy { $0.count != 1 && $0.count <= 5 })
        for bird in birds {
            var frames = Set<Int>(), low = Float.infinity
            for k in 0..<1500 {
                let t = Double(k) / 60, pose = Swallows.pose(bird, time: t), next = Swallows.pose(bird, time: t + 0.02), p = Self.flat(pose.position), way = next.position - pose.position
                let over = pose.position.y - Self.ground(pose.position)
                broken.unless(over > 1.0 && over < 6.5 && abs(p.y) > Swallows.way - 0.2 && !Self.houses.contains { WaterBirds.isNear($0, p, 1) })
                broken.unless(simd_dot(simd_normalize(way), Self.ahead(pose.orientation)) > 0.95 && simd_length(way) / 0.02 < 14)
                low = min(low, over)
                frames.insert(pose.frame)
                // It leans into the curve: its right wing points up when it turns to the left.
                let bend = bird.loop.bend(Float((t * Double(bird.speed) + Double(bird.own) * 500).truncatingRemainder(dividingBy: Double(bird.loop.length))), reach: 3)
                if abs(bend) > 0.08 { broken.unless((pose.orientation.act(SIMD3(1, 0, 0)).y > 0) == (bend > 0)) }
            }
            #expect(frames.count == Swallows.frames && low < 3)
        }
        #expect((0..<20).contains { Swallows.swallows(piece: $0, on: Self.land(.meadow, .summer, heightAt: { _, _ in nil })) == nil })
    }

    @Test func theEagleCirclesOverHighGround() {
        var broken = Broken()
        defer { #expect(broken.lines == [:]) }
        func eagles(_ base: Double, others: [BirdFlight.Bird] = []) -> [GoldenEagle.Eagle] { (0..<12).compactMap { GoldenEagle.eagle(piece: $0, route: Self.route, treeline: 1900, others: others, heightAt: { base + $0 * 0.01 + $1 * 0.5 }) }.flatMap { $0 } }
        #expect(eagles(900).isEmpty && eagles(2000).count > 4)
        #expect((0..<12).contains { GoldenEagle.eagle(piece: $0, route: Self.route, treeline: 1900, heightAt: { _, _ in nil }) == nil })
        for eagle in eagles(2000) {
            var beats = 0
            for k in 0..<6000 {
                let t = Double(k) / 10, pose = GoldenEagle.pose(eagle, time: t), way = GoldenEagle.pose(eagle, time: t + 0.1).position - pose.position, p = Self.flat(pose.position)
                // High over the slope, on every side of its circle.
                broken.unless(Double(pose.position.y) > 2000 + p.x * 0.01 + p.y * 0.5 + 20 && simd_length(way) > 0.7 && simd_length(way) < 1.6)
                broken.unless(simd_dot(simd_normalize(way), Self.ahead(pose.orientation)) > 0.98 && (pose.orientation.act(SIMD3(1, 0, 0)).y > 0) == (eagle.side > 0))
                if pose.frame > 0 { beats += 1 }
            }
            #expect(beats > 0 && beats < 300)
            let other = BirdFlight.Bird(centre: eagle.centre, radius: 20, start: 0, turn: 0.4, own: 0, size: 1.5)
            #expect(!eagles(2000, others: [other]).contains(eagle))
        }
    }

    // MARK: All together, and their meshes

    @Test func aPieceKeepsThemApart() {
        let all = WildAnimals.Wishes(crows: true, fox: true, hare: true, swallows: true)
        var seen = 0
        for k in 0..<40 {
            let piece = WildAnimals.piece(k, wishes: all, on: Self.land(.farmland, .autumn))!
            #expect(piece == WildAnimals.piece(k, wishes: all, on: Self.land(.farmland, .autumn)))
            if let crows = piece.crows, let hare = piece.hare { seen += 1; #expect(simd_distance(crows.middle, hare.place) > Float(FieldCrows.radius)) }
            if let crows = piece.crows, let fox = piece.fox { #expect(fox.track.places.allSatisfy { simd_distance($0, crows.middle) > Float(FieldCrows.radius) }) }
        }
        #expect(seen > 3 && WildAnimals.piece(3, wishes: .init(crows: false, fox: false, hare: false, swallows: false), on: Self.land(.farmland, .autumn)) == WildAnimals.Piece())
        #expect(WildAnimals.pieces(at: 0, total: 5000) == [0, 1, 2] && WildAnimals.pieces(at: 5000, total: 5000).last == 17 && WildAnimals.pieces(at: 10, total: 0).isEmpty)
        // Nothing turns up near the rider, and what stands far away cannot be seen.
        #expect(FieldCrows.tooNear > FieldCrows.shy && Hare.tooNear > Hare.shy && Hare.alert > Hare.shy && Fox.starts > Fox.looks && Double(FieldCrows.range) < WildAnimals.ahead)
    }

    /// Cows, bales and sprinklers have their places already.
    @Test func theyKeepAwayFromWhatStandsThere() {
        func land(_ season: LiveSeason) -> WildLand {
            WildLand(route: Self.route, from: 0, to: 6000, season: season, treeline: 1900, sunElevation: 30, precipitation: .none, data: [], halfWidth: { _ in 3 }, landClass: { _ in .meadow }, heightAt: { _, _ in 500 })
        }
        let summer = land(.summer)
        #expect(!summer.taken.isEmpty && land(.winter).taken.isEmpty)
        for seat in (0..<20).compactMap({ Hare.seat(piece: $0, on: summer) }).flatMap({ $0 }) { #expect(seat.track.places.allSatisfy { p in !summer.taken.contains { simd_distance($0.middle, Self.flat(p)) < $0.radius } }) }
    }

    @Test func theyWalkAroundHivesHidesAndLogs() {
        let all = WildAnimals.Wishes(crows: true, fox: true, hare: true, swallows: false), bare = Self.land(.meadow, .summer)
        let edge = WoodEdge.Ground(yard: bare.ground, hasTrees: { abs($0.y) > 45 })
        let things = (0..<11).flatMap { LandLife.taken(route: Self.route, from: Double($0) * 1000, to: Double($0 + 1) * 1000, seed: 7, isSouth: false, on: edge) }
        #expect(things.count > 10)
        // One pile more in the middle of every way that a fox would take.
        let inTheWay = (0..<39).compactMap { Fox.walk(piece: $0, on: bare)?.first?.track }.map { (middle: Self.flat($0.place($0.length * 0.4)), radius: 4.0, isTall: false) }
        func clashes(_ land: WildLand) -> Int {
            (0..<39).compactMap { WildAnimals.piece($0, wishes: all, on: land) }.reduce(0) { sum, piece in
                let places = (piece.fox?.track.places ?? []) + (piece.hare.map { [$0.place] } ?? [])
                return sum + places.count { p in (things + inTheWay).contains { simd_distance($0.middle, Self.flat(p)) < $0.radius } }
            }
        }
        var land = bare
        land.add(things + inTheWay)
        let without = clashes(bare), with = clashes(land)
        #expect(without > 0)
        #expect(with == 0)
        #expect((0..<39).count { WildAnimals.piece($0, wishes: all, on: land)?.fox != nil } > 5)
        // Swallows fly round a raised hide, not only a little higher.
        let birds = (0..<12).flatMap { Swallows.swallows(piece: $0, on: bare) ?? [] }, posts = birds.map { (middle: Self.flat($0.loop.places[0]), radius: 2.5, isTall: true) }
        var tall = bare
        tall.add(posts)
        let others = (0..<12).flatMap { Swallows.swallows(piece: $0, on: tall) ?? [] }
        #expect(!birds.isEmpty && !others.isEmpty && others.allSatisfy { $0.loop.places.allSatisfy { p in posts.allSatisfy { simd_distance($0.middle, Self.flat(p)) > 1.5 } } })
    }

    @Test func theyAreWhereTheRiderSeesThem() {
        // A dam 12 m off the way on both sides hides what is behind it; a house hides it as well.
        let open = Self.land(.meadow, .autumn, houses: []), dam = Self.land(.meadow, .autumn, houses: [], heightAt: { abs(abs($1) - 12) < 3 ? 503 : 500 })
        let fields = Self.land(.farmland, .autumn, houses: [], heightAt: { abs(abs($1) - 12) < 3 ? 503 : 500 })
        let p = SIMD2(1000.0, 30), house = Self.land(.meadow, .autumn, houses: [[SIMD2(970, 8), SIMD2(995, 8), SIMD2(995, 22), SIMD2(970, 22)]])
        #expect(open.isSeen(p, along: 1000) == true && dam.isSeen(p, along: 1000) == false && house.isSeen(p, along: 1000) == false)
        #expect(Self.land(.meadow, .autumn, heightAt: { _, _ in nil }).isSeen(p, along: 1000) == nil)
        // (Crows on top of the dam are in full view.)
        #expect((0..<30).allSatisfy { Fox.walk(piece: $0, on: dam) == [] })
        #expect((0..<30).compactMap { FieldCrows.flock(piece: $0, on: fields) }.flatMap { $0 }.allSatisfy { abs(Self.flat($0.middle).y) < 15 })
    }

    @Test func theirMeshesAreSmallAndStandOnTheGround() {
        func check(_ mesh: MeshData, _ most: Int, low: ClosedRange<Float>, high: ClosedRange<Float>) {
            let y = mesh.positions.map(\.y)
            #expect(mesh.triangleCount < most && low.contains(y.min()!) && high.contains(y.max()!) && mesh.positions.count == mesh.normals.count && mesh.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
        }
        for f in 0..<Fox.frames { check(Fox.body(frame: f), 750, low: -0.03...0.02, high: 0.45...0.6) }
        for f in 0..<Hare.frames { check(Hare.mesh(frame: f), 900, low: -0.045...0.08, high: 0.3...0.75) }
        for f in 0..<FieldCrows.walk + FieldCrows.peck { check(FieldCrows.mesh(frame: f), 500, low: -0.06...0.02, high: 0.25...0.5) }
        for f in FieldCrows.walk + FieldCrows.peck..<FieldCrows.frames { check(FieldCrows.mesh(frame: f), 400, low: -0.6 ... -0.03, high: 0.03...0.6) }
        for f in 0..<GoldenEagle.frames { check(GoldenEagle.mesh(frame: f), 500, low: -1 ... -0.1, high: 0.1...1.1) }
        for f in 0..<Swallows.frames { check(Swallows.mesh(frame: f), 400, low: -0.35 ... -0.02, high: 0.02...0.35) }
        #expect(Fox.head().triangleCount < 400)
        // Broad wings: about 3.3 m from tip to tip.
        let x = GoldenEagle.mesh(frame: 0).positions.map(\.x)
        #expect(x.max()! - x.min()! > 3 && x.max()! - x.min()! < 3.6)
        // None of their colours turns white in winter.
        let summer = ObjectPalette.colors(season: .summer), winter = ObjectPalette.colors(season: .winter)
        for mesh in [Fox.body(frame: 0), Fox.head(), Hare.mesh(frame: 0), Hare.mesh(frame: Hare.sits), FieldCrows.mesh(frame: 0), FieldCrows.mesh(frame: FieldCrows.frames - 1), GoldenEagle.mesh(frame: 0)] {
            for index in Set(mesh.uvs.map { Int($0.x * Float(ObjectPalette.count)) }) { #expect(summer[index] == winter[index]) }
        }
    }
}
