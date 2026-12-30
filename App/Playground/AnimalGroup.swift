// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import SwiftUI
import simd
import ErgoLabKit

/// Wild animals beside the way and above it: a golden eagle, swallows, crows, foxes and hares. Where they are and how they move is in the Kit; here they are drawn.
@MainActor
final class AnimalGroup: SceneGroup {
    /// Switches (part of `PlaygroundModel.Settings`: a change builds the scene again).
    struct Settings: Equatable {
        var eagle = true, swallows = true, crows = true, fox = true, hare = true
    }

    private enum Kind: String, CaseIterable { case eagle, swallow, crow, fox, hare }

    /// A drawn animal: its mesh changes with its movement.
    private final class Body {
        let entity: ModelEntity, head: ModelEntity?
        var frame = 0, clear: Float = 0, fade: Float = 0
        /// How far the ground lies above where it was when the animal got its place (it is refined during the ride).
        var lift: Float = 0, liftWish: Float = 0
        init(_ entity: ModelEntity, head: ModelEntity? = nil) { self.entity = entity; self.head = head }
    }
    private struct Crows { var flock: FieldCrows.Flock, bodies: [Body] = [], start: Double? = nil, isGone = false }
    private struct FoxOne { var walk: Fox.Walk, state = Fox.State(), body: Body? = nil, isGone = false }
    private struct HareOne { var seat: Hare.Seat, state = Hare.State(), body: Body? = nil }
    private struct Flying { var swallow: Swallows.Swallow, body: Body? = nil }
    private struct Piece { var crows: Crows? = nil, fox: FoxOne? = nil, hare: HareOne? = nil, swallows: [Flying] = [], middle = SIMD3<Float>.zero }

    private let stage: SceneStage
    private var meshes: [Kind: [MeshResource]] = [:], loading = Set<Kind>(), problem: String?
    /// The animals by piece of the way (`WildAnimals`): decided once, kept until the rider is far away.
    private var pieces: [Int: Piece] = [:]
    /// Pieces whose heights were missing, and the number of tiles then.
    private var open: [Int: Int] = [:]
    private var eagles: [Int: [GoldenEagle.Eagle]] = [:], eagle: (piece: Int, one: GoldenEagle.Eagle, body: Body)?
    private var isBuilding = false, serial = 0, clock = 0.0, check = 0.0, slowest = 0.0

    init(stage: SceneStage) { self.stage = stage }

    private var settings: Settings { stage.settings.animalGroup }
    private var wishes: WildAnimals.Wishes {
        guard let environment = stage.environment else { return .init(crows: false, fox: false, hare: false, swallows: false) }
        let sun = environment.sunElevation, sky = environment.sky, falls = stage.precipitation, season = environment.season
        return .init(crows: settings.crows && FieldCrows.areOut(season: season, sunElevation: sun, sky: sky, precipitation: falls), fox: settings.fox && Fox.isOut(sunElevation: sun, precipitation: falls),
                     hare: settings.hare && Hare.isOut(sunElevation: sun, precipitation: falls), swallows: settings.swallows && Swallows.fly(season: season, sunElevation: sun, sky: sky, precipitation: falls))
    }
    private var eagleFlies: Bool { stage.environment.map { settings.eagle && GoldenEagle.flies(sunElevation: $0.sunElevation, sky: $0.sky, precipitation: stage.precipitation) } ?? false }

    // MARK: Steps

    func step(_ dt: Double) {
        clock += dt
        check -= dt
        if check <= 0 {
            check = 0.5
            look()
        }
        let rider = stage.rider
        for k in Array(pieces.keys) {
            // (Taken out and put back: no copies of what a piece holds.)
            guard var piece = pieces.removeValue(forKey: k) else { continue }
            stepCrows(&piece, dt, rider)
            stepFox(&piece, dt, rider)
            stepHare(&piece, dt, rider)
            stepSwallows(&piece, dt, rider)
            pieces[k] = piece
        }
        stepEagle(dt, rider)
    }

    /// Twice a second: what comes, what goes, and where the ground is.
    private func look() {
        guard let route = stage.route else { return }
        let rider = stage.rider, wishes = wishes
        let wanted = wishes.isEmpty ? [] : WildAnimals.pieces(at: stage.distance, total: route.totalMeters)
        for (k, piece) in pieces where !wanted.contains(k) && simd_distance(piece.middle, rider) > 480 { remove(piece); pieces[k] = nil }
        open = open.filter { wanted.contains($0.key) }
        refreshGround()
        // (The map behind the place where a ride starts is never loaded: such a piece must not keep the others waiting.)
        if !wishes.isEmpty, !isBuilding { for k in wanted where pieces[k] == nil && open[k] != stage.tilesArrived { if build(k, route: route, wishes: wishes) { break } } }

        // The eagle: the nearest place with one, as long as it is in reach.
        let far = eagleFlies ? GoldenEagle.pieces(at: stage.distance, total: route.totalMeters) : []
        if let one = eagle, !far.contains(one.piece), one.body.clear < 0.01 || simd_distance(one.one.centre, rider) > GoldenEagle.range { stage.remove(one.body.entity); eagle = nil }
        eagles = eagles.filter { far.contains($0.key) }
        guard let sampler = stage.sampler, let environment = stage.environment else { return }
        for k in far where eagles[k] == nil {
            // (Cheap: some heights. Those of the wide land are enough.)
            func height(_ east: Double, _ north: Double) -> Double? { sampler.height(east: east, north: north) }
            let from = Double(k) * GoldenEagle.length, others = stage.settings.birds ? (Int(from / BirdFlight.spacing)...Int((from + GoldenEagle.length) / BirdFlight.spacing)).flatMap { BirdFlight.birds(piece: $0, route: route, heightAt: height) ?? [] } : []
            eagles[k] = GoldenEagle.eagle(piece: k, route: route, treeline: environment.treeline, others: others, heightAt: height)
        }
        if eagle == nil, let near = eagles.flatMap({ k, all in all.map { (k, $0) } }).filter({ simd_distance($0.1.centre, rider) < GoldenEagle.range }).min(by: { simd_distance($0.1.centre, rider) < simd_distance($1.1.centre, rider) }),
           let shapes = shapes(.eagle), let body = body(shapes[0]) { eagle = (near.0, near.1, body) }
    }

    /// Decides what lives on a piece of the way, on another thread, as soon as the land, the houses and the heights there are known. `false`: they are not yet.
    private func build(_ k: Int, route: LocalRoute, wishes: WildAnimals.Wishes) -> Bool {
        guard let land = stage.landCover, let sampler = stage.sampler, let environment = stage.environment else { return false }
        let start = Double(k) * WildAnimals.length, end = min(start + WildAnimals.length, route.totalMeters)
        guard stage.hasLand(from: start - 200, to: end + 200) else { return false }
        let indices = OSMDetails.indices(route: route, from: start - 200, to: end + 200), data = indices.map { stage.details($0) }
        guard !data.contains(where: { $0 == nil }) else { return false }
        // (Hives, hides and log piles stand at the edges of woods, where the fox walks. The land group finds their places from the same.)
        let woods = indices.compactMap { j in stage.details(j).map { (j, $0, [j - 1, j, j + 1].compactMap(stage.details)) } }, rivers = stage.rivers
        isBuilding = true
        let moment = stage.now, number = serial, tiles = stage.tilesArrived, way = stage.surfaces, falls = stage.precipitation, known = data.compactMap { $0 }
        let season = environment.season, treeline = environment.treeline, sun = environment.sunElevation, isSouth = environment.latitude < 0
        Task {
            let (made, seconds) = await Task.detached(priority: .utility) { () -> (WildAnimals.Piece?, Double) in
                let began = Date()
                let heightAt: (Double, Double) -> Double? = { east, north in sampler.nearHeight(east: east, north: north).map { $0 - way.trench(route: route, east: east, north: north) } }
                var wild = WildLand(route: route, from: start, to: end, season: season, treeline: treeline, sunElevation: sun, precipitation: falls, data: known, halfWidth: { way.width(at: $0) / 2 },
                                    landClass: { land.landClass(east: $0.x, north: $0.y) }, heightAt: heightAt)
                for (j, data, near) in woods {
                    let from = Double(j) * OSMDetails.length
                    wild.taken += LandLife.taken(route: route, from: from, to: from + OSMDetails.length, seed: 7, isSouth: isSouth,
                                                 on: .init(route: route, index: j, data: data, around: near, cover: land, rivers: rivers, halfWidth: { way.width(at: $0) / 2 }, isPath: { way.isPath(at: $0) }, heightAt: heightAt))
                }
                return (WildAnimals.piece(k, wishes: wishes, on: wild), Date().timeIntervalSince(began))
            }.value
            // (After `clear` or a jump this work belongs to nobody, and another may be under way.)
            guard moment == stage.now, number == serial else { return }
            isBuilding = false
            slowest = max(slowest, seconds)
            guard let made else { open[k] = tiles; return }
            open[k] = nil
            let p = route.point(at: (start + end) / 2), rider = stage.rider
            func away(_ place: SIMD3<Float>) -> Float { simd_distance(place, rider) }
            var piece = Piece()
            piece.middle = SIMD3(Float(p.x), rider.y, Float(-p.y))
            // What would turn up out of nothing beside the rider has left already.
            piece.crows = made.crows.map { Crows(flock: $0, isGone: away($0.middle) < FieldCrows.tooNear) }
            piece.fox = made.fox.map { FoxOne(walk: $0, isGone: away($0.track.places[0]) < Fox.tooNear) }
            piece.hare = made.hare.map { seat in var one = HareOne(seat: seat); one.state.isGone = away(seat.place) < Hare.tooNear; return one }
            piece.swallows = made.swallows.map { Flying(swallow: $0) }
            pieces[k] = piece
        }
        return true
    }

    /// The heights get finer while the rider comes near: the animals go up or down with the ground.
    private func refreshGround() {
        func ground(_ place: SIMD3<Float>) -> Float? { stage.drawnGround(east: Double(place.x), north: Double(-place.z)).map { Float($0) - place.y } }
        for piece in pieces.values {
            if let crows = piece.crows, crows.start == nil { for (bird, body) in zip(crows.flock.birds, crows.bodies) { if let d = ground(bird.home) { body.liftWish = d } } }
            if let fox = piece.fox, let body = fox.body, let d = ground(fox.walk.track.place(fox.state.way)) { body.liftWish = d }
            if let hare = piece.hare, let body = hare.body, let d = ground(Hare.pose(hare.state, hare.seat, time: clock, away: 0).position) { body.liftWish = d }
        }
    }

    // MARK: The animals

    private func count(_ has: (Piece) -> Bool) -> Int { pieces.values.count(where: has) }

    private func stepCrows(_ piece: inout Piece, _ dt: Double, _ rider: SIMD3<Float>) {
        guard var crows = piece.crows, !crows.isGone else { return }
        defer { piece.crows = crows }
        let away = simd_distance(crows.flock.middle, rider)
        if crows.bodies.isEmpty {
            guard away < FieldCrows.range, count({ !($0.crows?.bodies.isEmpty ?? true) }) < FieldCrows.limit, let shapes = shapes(.crow) else { return }
            crows.bodies = crows.flock.birds.compactMap { _ in body(shapes[0]) }
        }
        if crows.start == nil, away < FieldCrows.shy { crows.start = clock }
        if away > FieldCrows.range + 20 || crows.start.map({ clock - $0 > FieldCrows.gone }) ?? false {
            for one in crows.bodies { stage.remove(one.entity) }
            crows.bodies = []
            crows.isGone = crows.start != nil
            return
        }
        for (bird, body) in zip(crows.flock.birds, crows.bodies) {
            let pose = FieldCrows.pose(bird, of: crows.flock, time: clock, flying: crows.start.map { clock - $0 }, away: away)
            show(body, .crow, pose.position, pose.orientation, pose.frame, pose.clear, dt)
        }
    }

    private func stepFox(_ piece: inout Piece, _ dt: Double, _ rider: SIMD3<Float>) {
        guard var fox = piece.fox, !fox.isGone else { return }
        defer { piece.fox = fox }
        let away = simd_distance(fox.walk.track.place(fox.state.way), rider)
        guard let body = fox.body else {
            guard away < Fox.range, count({ $0.fox?.body != nil }) < Fox.limit, let shapes = shapes(.fox), let head = body(shapes[Fox.frames])?.entity else { return }
            guard let made = self.body(shapes[0], head: head) else { return stage.remove(head) }
            head.position = Fox.neck
            made.entity.addChild(head)
            head.isEnabled = true
            fox.body = made
            return
        }
        let before = Fox.pose(fox.state, fox.walk, away: away)
        Fox.step(&fox.state, fox.walk, dt: dt, away: away, bearing: Fox.bearing(from: before, to: rider))
        if fox.state.mood == .isGone || away > Fox.range + 20 {
            stage.remove(body.entity)
            fox.body = nil
            fox.isGone = fox.state.mood == .isGone
            return
        }
        let pose = Fox.pose(fox.state, fox.walk, away: away)
        show(body, .fox, pose.position, pose.orientation, pose.frame, pose.clear, dt)
        body.head?.orientation = pose.head
    }

    private func stepHare(_ piece: inout Piece, _ dt: Double, _ rider: SIMD3<Float>) {
        guard var hare = piece.hare, !hare.state.isGone else { return }
        defer { piece.hare = hare }
        let away = simd_distance(hare.seat.place, rider)
        guard let body = hare.body else {
            guard away < Hare.range, count({ $0.hare?.body != nil }) < Hare.limit, let shapes = shapes(.hare) else { return }
            hare.body = self.body(shapes[0])
            return
        }
        Hare.step(&hare.state, hare.seat, dt: dt, time: clock, away: away)
        if hare.state.isGone || away > Hare.range + 20, hare.state.running == nil || hare.state.isGone {
            stage.remove(body.entity)
            hare.body = nil
            return
        }
        let pose = Hare.pose(hare.state, hare.seat, time: clock, away: hare.state.running == nil ? away : 0)
        show(body, .hare, pose.position, pose.orientation, pose.frame, pose.clear, dt)
    }

    private func stepSwallows(_ piece: inout Piece, _ dt: Double, _ rider: SIMD3<Float>) {
        for n in piece.swallows.indices {
            let one = piece.swallows[n], pose = Swallows.pose(one.swallow, time: clock), away = simd_distance(pose.position, rider)
            guard let body = one.body else {
                // (They are fast and small: beside the rider they only come in while nobody can see where from.)
                guard away < Swallows.range, away > Swallows.tooNear, swallowCount < Swallows.limit, let shapes = shapes(.swallow) else { continue }
                piece.swallows[n].body = self.body(shapes[0])
                swallowCount += piece.swallows[n].body == nil ? 0 : 1
                continue
            }
            if away > Swallows.range + 60 {
                stage.remove(body.entity)
                piece.swallows[n].body = nil
                swallowCount -= 1
                continue
            }
            show(body, .swallow, pose.position, pose.orientation, pose.frame, stage.tunnelDark < 0.5 ? Swallows.clear(away: away) : 0, dt)
        }
    }
    private var swallowCount = 0

    private func stepEagle(_ dt: Double, _ rider: SIMD3<Float>) {
        guard let eagle else { return }
        let pose = GoldenEagle.pose(eagle.one, time: clock)
        show(eagle.body, .eagle, pose.position, pose.orientation, pose.frame, stage.tunnelDark < 0.5 ? GoldenEagle.clear(away: simd_distance(pose.position, rider)) : 0, dt)
    }

    // MARK: Drawing

    /// The meshes of a kind; `nil` until they are made.
    private func shapes(_ kind: Kind) -> [MeshResource]? {
        if let made = meshes[kind] { return made }
        guard problem == nil, loading.insert(kind).inserted else { return nil }
        let moment = stage.now
        Task {
            let made = await stage.meshes("wild \(kind.rawValue)") {
                switch kind {
                case .eagle: (0..<GoldenEagle.frames).map { GoldenEagle.mesh(frame: $0) }
                case .swallow: (0..<Swallows.frames).map { Swallows.mesh(frame: $0) }
                case .crow: (0..<FieldCrows.frames).map { FieldCrows.mesh(frame: $0) }
                case .fox: (0..<Fox.frames).map { Fox.body(frame: $0) } + [Fox.head()]
                case .hare: (0..<Hare.frames).map { Hare.mesh(frame: $0) }
                }
            }
            // (`clear` has forgotten what was being made.)
            guard moment == stage.now else { return }
            loading.remove(kind)
            if let made { meshes[kind] = made } else { problem = "no \(kind.rawValue)" }
        }
        return nil
    }

    private func body(_ mesh: MeshResource, head: ModelEntity? = nil) -> Body? {
        guard let entity = stage.body(mesh) else { return nil }
        entity.isEnabled = false
        return Body(entity, head: head)
    }

    private func show(_ body: Body, _ kind: Kind, _ position: SIMD3<Float>, _ orientation: simd_quatf, _ frame: Int, _ clear: Float, _ dt: Double) {
        // (One that comes late, because the meshes or the map were late, comes in softly.)
        body.fade = min(body.fade + Float(dt) / 1.5, 1)
        body.lift += (body.liftWish - body.lift) * (body.fade < 0.1 ? 1 : min(Float(dt) * 3, 1))
        let clear = clear * body.fade
        if body.entity.isEnabled != (clear > 0.005) { body.entity.isEnabled = clear > 0.005 }
        body.entity.position = position + SIMD3(0, body.lift, 0)
        guard clear > 0.005 else { body.clear = 0; return }
        body.entity.orientation = orientation
        if frame != body.frame, let shapes = meshes[kind], frame < shapes.count { body.frame = frame; body.entity.model?.mesh = shapes[frame] }
        if clear != body.clear {
            body.clear = clear
            stage.setClear(body.entity, clear)
        }
    }

    private func remove(_ piece: Piece) {
        for body in (piece.crows?.bodies ?? []) + [piece.fox?.body, piece.hare?.body].compactMap({ $0 }) + piece.swallows.compactMap(\.body) { stage.remove(body.entity) }
        swallowCount -= piece.swallows.count { $0.body != nil }
    }

    private func removeAll() {
        for piece in pieces.values { remove(piece) }
        if let eagle { stage.remove(eagle.body.entity) }
        (pieces, open, eagles, eagle, swallowCount) = ([:], [:], [:], nil, 0)
        isBuilding = false
        serial += 1
        check = 0
    }

    func clear() {
        removeAll()
        meshes = [:]
        loading = []
        problem = nil
        slowest = 0
    }

    func jumped() { removeAll() }

    // MARK: Report

    var report: String {
        let wishes = wishes, all = pieces.values
        func text(_ isOn: Bool, _ isTime: Bool, _ count: Int) -> String { !isOn ? "off" : isTime ? "\(count)" : "none now" }
        return "Wild animals: \(problem.map { $0 + ", " } ?? "")eagle \(text(settings.eagle, eagleFlies, eagle == nil ? 0 : 1)), swallows \(text(settings.swallows, wishes.swallows, swallowCount)), crows \(text(settings.crows, wishes.crows, all.reduce(0) { $0 + ($1.crows?.bodies.count ?? 0) }))"
            + ", foxes \(text(settings.fox, wishes.fox, all.count { $0.fox?.body != nil })), hares \(text(settings.hare, wishes.hare, all.count { $0.hare?.body != nil })); \(pieces.count) pieces, \(open.count) wait for heights, slowest \(Int(slowest * 1000)) ms"
            + (all.compactMap { $0.fox?.body == nil ? nil : $0.fox?.state.mood }.map { ", fox \($0)" }.joined())
    }

    var sights: [SceneSight] {
        func sight(_ name: String, _ body: Body?, _ up: Float, _ away: Float) -> SceneSight? { body.flatMap { $0.clear > 0.02 ? SceneSight(name: name, place: $0.entity.position + SIMD3(0, up, 0), away: away) : nil } }
        return pieces.values.flatMap { piece in
            (piece.crows?.bodies ?? []).compactMap { sight("crow", $0, 0.15, 2.2) } + [sight("fox", piece.fox?.body, 0.3, 2.6), sight("hare", piece.hare?.body, 0.2, 1.7)].compactMap { $0 } + piece.swallows.compactMap { sight("swallow", $0.body, 0, 1.6) }
        } + [sight("eagle", eagle?.body, 0, 6)].compactMap { $0 }
    }
}

/// The switches of the group on the Playground screen.
struct AnimalGroupToggles: View {
    @Binding var settings: AnimalGroup.Settings
    var body: some View {
        Toggle("Golden eagle over high ground", isOn: $settings.eagle)
        Toggle("Swallows over the meadows", isOn: $settings.swallows)
        Toggle("Crows on the fields", isOn: $settings.crows)
        Toggle("Fox at dusk and by night", isOn: $settings.fox)
        Toggle("Hares in the morning and evening", isOn: $settings.hare)
    }
}
