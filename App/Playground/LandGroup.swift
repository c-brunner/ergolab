// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import SwiftUI
import simd
import ErgoLabKit

/// Things in the fields, at the edge of the woods and on the lakes.
@MainActor
final class LandGroup: SceneGroup {
    /// Switches (part of `PlaygroundModel.Settings`: a change builds the scene again).
    struct Settings: Equatable {
        /// Beehives with bees (`Beehives`), raised hides (`RaisedHide`), stacks of trunks (`LogPiles`), water lilies (`WaterLilies`), people on boards (`Paddlers`).
        var beehives = true, hides = true, logPiles = true, lilies = true, paddlers = true
    }

    /// What stands along a piece of the course (`OSMDetails`), and the bees there.
    private struct Land { var piece: LandLife.Piece, tiles: Int, isDone: Bool, stands: ModelEntity? = nil, bees: ModelEntity? = nil, clear: Float = 0 }
    private struct Lilies { var patch: WaterLilies.Patch, entity: ModelEntity? = nil, born = 0.0 }
    private struct Crew { var group: Paddlers.Group, people: [(entity: ModelEntity, wake: ModelEntity?)], born: Double, frames: [Int] }

    private let stage: SceneStage
    private var lands: [Int: Land] = [:], landCheck = 0.0, landBuilding = false
    private var lilies: [SIMD2<Int>: Lilies] = [:], crews: [SIMD2<Int>: Crew] = [:], lakeCheck = 0.0, lakeBuilding = false
    private var paddlerMeshes: [MeshResource] = [], paddlersLoading = false, wakeMaterial: UnlitMaterial?
    private var beeMaterial: ShaderGraphMaterial?, beesLoading = false, problem: String?
    private var clock = 0.0
    /// Where and with how much of the map the lakes were searched last: again only when that has changed.
    private struct Search: Equatable { var place: Int, tiles: Int, lakes: Int, pieces: Int }
    private var searched: Search?
    /// Goes up with every `clear`: work that began before it must not touch what is made after it.
    private var turn = 0

    init(stage: SceneStage) { self.stage = stage }
    private var wishes: Settings { stage.settings.landGroup }

    func step(_ dt: Double) {
        clock += dt
        stepLand(dt)
        stepLakes(dt)
    }

    func clear() {
        turn += 1
        for j in Array(lands.keys) { removeLand(j) }
        for cell in Array(lilies.keys) { removeLilies(cell) }
        for cell in Array(crews.keys) { removeCrew(cell) }
        (landBuilding, lakeBuilding, paddlersLoading, beesLoading) = (false, false, false, false)
        (landCheck, lakeCheck, problem) = (0, 0, nil)
        paddlerMeshes = []
        wakeMaterial = nil
        beeMaterial = nil
        searched = nil
    }

    func jumped() { (landCheck, lakeCheck, searched) = (0, 0, nil) }

    // MARK: Beehives, hides, log piles

    private func removeLand(_ j: Int) {
        guard let land = lands.removeValue(forKey: j) else { return }
        for entity in [land.stands, land.bees].compactMap({ $0 }) { stage.remove(entity) }
    }

    private func stepLand(_ dt: Double) {
        for (j, land) in lands where land.clear < 1 && land.stands != nil {
            let clear = min(land.clear + Float(dt) / 1.5, 1)
            lands[j]?.clear = clear
            if let stands = land.stands { stage.setClear(stands, clear) }
            if let bees = land.bees { stage.setClear(bees, clear) }
        }
        landCheck -= dt
        guard landCheck <= 0, let route = stage.route, let environment = stage.environment else { return }
        landCheck = 0.6
        let wanted = OSMDetails.indices(route: route, from: stage.distance - 300, to: stage.distance + 900), wishes = wishes, current = OSMDetails.index(atDistance: stage.distance, route: route)
        for j in Array(lands.keys) where !wanted.contains(j) { removeLand(j) }
        guard wishes.beehives || wishes.hides || wishes.logPiles, !landBuilding, let sampler = stage.sampler, let cover = stage.landCover else { return }
        guard let j = wanted.first(where: { j in
            let start = Double(j) * OSMDetails.length
            // (The land and the houses have to be known first, also those of the next piece. After a jump the map behind the rider never comes.)
            return lands[j].map { !$0.isDone && $0.tiles != stage.tilesArrived } ?? true && stage.details(j) != nil && stage.hasLand(from: start - 100, to: start + OSMDetails.length + 100)
                && [j, j + 1].allSatisfy { !wanted.contains($0) || stage.details($0) != nil || $0 < current }
        }), let data = stage.details(j) else { return }
        landBuilding = true
        let mine = turn, moment = stage.now, tiles = stage.tilesArrived, way = stage.surfaces, near = [j - 1, j, j + 1].compactMap(stage.details)
        let houses = near.flatMap(\.buildings).map(\.ring), streets = near.flatMap(\.streets), lines = near.flatMap(\.railways).map(\.points) + stage.rivers, start = Double(j) * OSMDetails.length, box = OSMDetails.bounds(route: route, index: j, padding: 160)
        let isWinter = environment.season == .winter, snowLine = environment.snowLine, isSouth = environment.latitude < 0, rows = data.polygons.filter { $0.crop != nil }.map(\.ring)
        let fly = Beehives.fly(season: environment.season, sunElevation: environment.sunElevation, sky: environment.sky, precipitation: stage.precipitation)
        Task {
            let piece = await Task.detached(priority: .utility) {
                let yard = YardLife.Ground(landClass: { cover.landClass(east: $0.x, north: $0.y) }, houses: houses, streets: streets.map(\.points), rows: rows,
                                           heightAt: { east, north in sampler.nearHeight(east: east, north: north).map { $0 - way.trench(route: route, east: east, north: north) } })
                let trees = cover.trees.map(\.position).filter { $0.x > box.minEast && $0.x < box.maxEast && $0.y > box.minNorth && $0.y < box.maxNorth }
                let ground = WoodEdge.Ground(yard: yard, hasTrees: { cover.allowsGuessedTrees(east: $0.x, north: $0.y) }, trees: trees, tracks: streets.filter { $0.kind == .track }.map(\.points), lines: lines,
                                             halfWidth: { way.width(at: $0) / 2 }, isPath: { way.isPath(at: $0) })
                return LandLife.piece(route: route, from: start, to: start + OSMDetails.length, seed: 7, wishes: .init(hives: wishes.beehives, hides: wishes.hides, logs: wishes.logPiles), isSouth: isSouth, isWinter: isWinter, snowLine: snowLine, on: ground)
            }.value
            guard mine == turn else { return }
            defer { if mine == turn { landBuilding = false } }
            guard moment == stage.now else { return }
            // Where heights are missing it waits for them, or things would turn up beside the rider later; near the rider it takes what there is.
            let isDone = !piece.isOpen || start < stage.distance + 350
            guard isDone, !piece.mesh.isEmpty else {
                lands[j] = Land(piece: LandLife.Piece(), tiles: tiles, isDone: isDone)
                return
            }
            let stands = await stage.standing(piece.mesh, name: "land \(j)")
            var bees: ModelEntity?
            if fly, !piece.bees.isEmpty, mine == turn, moment == stage.now, let mesh = await stage.plain(piece.bees, name: "bees \(j)") {
                bees = ModelEntity(mesh: mesh, materials: [])
                bees?.model?.boundsMargin = Beehives.roam
                bees?.isEnabled = false
            }
            guard mine == turn, moment == stage.now, let stands else {
                if let stands { stage.remove(stands) }
                return
            }
            stage.setClear(stands, 0)
            if let bees { stage.add(bees); stage.setClear(bees, 0) }
            lands[j] = Land(piece: piece, tiles: tiles, isDone: true, stands: stands, bees: bees)
            if bees != nil { showBees() }
        }
    }

    /// The bees stay hidden until their material is there.
    private func showBees() {
        guard let beeMaterial else {
            guard !beesLoading, problem == nil else { return }
            beesLoading = true
            let mine = turn, light = stage.light
            Task {
                do {
                    var material = try await ShaderGraphMaterial(named: BeeGraph.materialPath, from: Data(BeeGraph.usda().utf8))
                    guard mine == turn else { return }
                    material.writesDepth = false
                    material.faceCulling = .none
                    try material.setParameter(name: BeeGraph.Input.light.rawValue, value: .float(light))
                    self.beeMaterial = material
                } catch { if mine == turn { problem = String(describing: error) } }
                guard mine == turn else { return }
                beesLoading = false
                if self.beeMaterial != nil { showBees() }
            }
            return
        }
        for land in lands.values {
            guard let bees = land.bees, !bees.isEnabled else { continue }
            bees.model?.materials = [beeMaterial]
            bees.isEnabled = true
        }
    }

    // MARK: Lilies and paddlers

    private func removeLilies(_ cell: SIMD2<Int>) { if let entity = lilies.removeValue(forKey: cell)?.entity { stage.remove(entity) } }
    private func removeCrew(_ cell: SIMD2<Int>) {
        for one in crews.removeValue(forKey: cell)?.people ?? [] {
            stage.remove(one.entity)
            if let wake = one.wake { stage.remove(wake) }
        }
    }
    private func away(_ place: SIMD3<Float>) -> Float { simd_distance(SIMD2(place.x, place.z), SIMD2(stage.rider.x, stage.rider.z)) }

    private func stepLakes(_ dt: Double) {
        lakeCheck -= dt
        if lakeCheck <= 0 {
            lakeCheck = 1.5
            checkLakes()
        }
        for one in lilies.values {
            guard let entity = one.entity else { continue }
            let clear = WaterLilies.clear(away: away(one.patch.centre)) * Float(min((clock - one.born) / 2, 1))
            if entity.isEnabled != (clear > 0.005) { entity.isEnabled = clear > 0.005 }
            guard clear > 0.005 else { continue }
            entity.position = one.patch.centre + WaterLilies.drift(one.patch, time: clock)
            stage.setClear(entity, clear)
        }
        for (cell, crew) in crews {
            let born = Float(min((clock - crew.born) / 2.5, 1))
            for (n, person) in crew.people.enumerated() {
                let boat = crew.group.boats[n], pose = LakeBoats.pose(boat, time: clock), clear = Paddlers.clear(away: away(pose.position)) * born
                if person.entity.isEnabled != (clear > 0.005) { person.entity.isEnabled = clear > 0.005; person.wake?.isEnabled = clear > 0.005 }
                guard clear > 0.005 else { continue }
                person.entity.position = pose.position
                person.entity.orientation = pose.orientation
                stage.setClear(person.entity, clear)
                person.wake?.position = boat.centre + SIMD3(0, BoatWake.lift, 0)
                person.wake?.orientation = BoatWake.turn(boat, time: clock)
                if let wake = person.wake { stage.setClear(wake, clear * 0.4) }
                let frame = crew.group.looks[n] * Paddlers.frames + Paddlers.frame(time: clock, own: Double(boat.start) * 3)
                if frame != crew.frames[n] {
                    crews[cell]?.frames[n] = frame
                    person.entity.model?.mesh = paddlerMeshes[frame]
                }
            }
        }
    }

    private func checkLakes() {
        guard let route = stage.route, let environment = stage.environment else { return }
        let lakes = stage.lakes
        // What is there keeps its place whatever a lake that is built again says; it takes the level of the water, and goes when it is out of sight.
        for (cell, one) in Array(lilies) {
            if away(one.patch.centre) > WaterLilies.range { removeLilies(cell) } else { lilies[cell]?.patch.centre.y = LakeLife.level(of: one.patch.lake, in: lakes, before: one.patch.centre.y) }
        }
        for (cell, crew) in Array(crews) {
            if away(crew.group.boats[0].centre) > Paddlers.range + 40 { removeCrew(cell); continue }
            let level = LakeLife.level(of: crew.group.lake, in: lakes, before: crew.group.boats[0].centre.y)
            for n in crew.group.boats.indices { crews[cell]?.group.boats[n].centre.y = level }
        }
        let grows = wishes.lilies && WaterLilies.grow(dayOfYear: environment.dayOfYear, season: environment.season, latitude: environment.latitude)
        let paddles = wishes.paddlers && Paddlers.areOut(season: environment.season, sunElevation: environment.sunElevation, sky: environment.sky, precipitation: stage.precipitation)
        guard grows || paddles, !lakes.isEmpty, !lakeBuilding, let sampler = stage.sampler else { return }
        let pieces = OSMDetails.indices(route: route, from: stage.distance - 1200, to: stage.distance + 1200), known = pieces.compactMap(stage.details), current = OSMDetails.index(atDistance: stage.distance, route: route)
        let search = Search(place: Int(stage.distance / 40), tiles: stage.tilesArrived, lakes: lakes.count, pieces: known.count)
        guard search != searched else { return }
        lakeBuilding = true
        let all = LakeLife.Surroundings(route: route, lakes: lakes, rivers: stage.rivers, birds: stage.lakeBirds, herons: stage.lakeHerons, houses: known.flatMap(\.buildings).map(\.ring), piers: known.flatMap(\.piers).map(\.points), missing: pieces.filter { $0 >= current && stage.details($0) == nil })
        let here = SIMD2(Double(stage.rider.x), Double(-stage.rider.z)), mine = turn, moment = stage.now, blooms = WaterLilies.bloom(season: environment.season)
        let old = Set(lilies.keys), room = WaterLilies.limit - lilies.count
        Task {
            let (found, meshes) = await Task.detached(priority: .utility) {
                let found = LakeLife.find(all, around: here, lilies: grows, paddlers: paddles) { sampler.height(east: $0, north: $1) }
                return (found, found.lilies.filter { !old.contains($0.cell) }.prefix(max(room, 0)).map { ($0, WaterLilies.mesh($0, blooms: blooms)) })
            }.value
            guard mine == turn else { return }
            defer { if mine == turn { lakeBuilding = false } }
            guard moment == stage.now else { return }
            for (patch, mesh) in meshes {
                guard let entity = await stage.standing(mesh, name: "lilies") else { continue }
                guard mine == turn, moment == stage.now else { stage.remove(entity); return }
                entity.isEnabled = false
                entity.position = patch.centre
                lilies[patch.cell] = Lilies(patch: patch, entity: entity, born: clock)
            }
            for group in found.paddlers where crews[group.cell] == nil && crews.count < Paddlers.limit { add(group) }
            // (The first paddlers wait for their meshes.)
            if found.paddlers.isEmpty || !paddlersLoading { searched = search }
        }
    }

    private func add(_ group: Paddlers.Group) {
        guard paddlerMeshes.count == Paddlers.looks * Paddlers.frames else {
            guard !paddlersLoading, problem == nil else { return }
            paddlersLoading = true
            let mine = turn
            Task {
                let made = await stage.meshes("paddler") { (0..<Paddlers.looks).flatMap { look in (0..<Paddlers.frames).map { Paddlers.mesh(frame: $0, look: look) } } }
                guard mine == turn else { return }
                if let made { paddlerMeshes = made } else { problem = "no meshes for the paddlers" }
                paddlersLoading = false
            }
            return
        }
        if wakeMaterial == nil, let environment = stage.environment, let texture = stage.texture(rgba: BoatWake.pixels(light: SunLight.unlitFactor(elevation: environment.sunElevation)), width: BoatWake.columns, height: BoatWake.rows, alpha: true) {
            wakeMaterial = stage.seeThrough(texture)
        }
        let people = group.boats.enumerated().compactMap { n, boat -> (entity: ModelEntity, wake: ModelEntity?)? in
            guard let entity = stage.body(paddlerMeshes[group.looks[n] * Paddlers.frames]) else { return nil }
            entity.isEnabled = false
            return (entity, nil)
        }
        guard people.count == group.boats.count else { for one in people { stage.remove(one.entity) }; return }
        crews[group.cell] = Crew(group: group, people: people, born: clock, frames: group.boats.map { _ in -1 })
        guard let wakeMaterial else { return }
        let mine = turn, moment = stage.now
        Task {
            for (n, boat) in group.boats.enumerated() {
                guard let mesh = await stage.plain(BoatWake.mesh(boat), name: "wake"), mine == turn, moment == stage.now, crews[group.cell]?.people.indices.contains(n) == true, crews[group.cell]?.people[n].wake == nil else { return }
                let wake = ModelEntity(mesh: mesh, materials: [wakeMaterial])
                wake.isEnabled = crews[group.cell]?.people[n].entity.isEnabled ?? false
                stage.setClear(wake, 0)
                stage.add(wake)
                crews[group.cell]?.people[n].wake = wake
            }
        }
    }

    // MARK: Report

    var report: String {
        func count(_ isOn: Bool, _ things: KeyPath<LandLife.Piece, [SIMD3<Float>]>) -> String { isOn ? "\(lands.values.map { $0.piece[keyPath: things].count }.reduce(0, +))" : "off" }
        let triangles = lands.values.map(\.piece.mesh.triangleCount).reduce(0, +)
        return "In the fields and on the lakes: \(problem.map { $0 + ", " } ?? "")rows of beehives \(count(wishes.beehives, \.hives)), bees at \(lands.values.count { $0.bees?.isEnabled == true }) pieces, hides \(count(wishes.hides, \.hides)), log piles \(count(wishes.logPiles, \.logs)) (\(triangles) triangles, \(lands.values.count(where: \.isDone)) of \(lands.count) pieces done), water lilies \(wishes.lilies ? "\(lilies.count) patches" : "off"), paddlers \(wishes.paddlers ? "\(crews.values.map(\.people.count).reduce(0, +))" : "off")"
    }
    var sights: [SceneSight] {
        lands.values.flatMap { land in
            land.piece.hives.map { SceneSight(name: "beehives", place: $0, away: 7) } + land.piece.hides.map { SceneSight(name: "hide", place: $0, away: 12) } + land.piece.logs.map { SceneSight(name: "logs", place: $0, away: 9) }
        } + lilies.values.map { SceneSight(name: "lilies", place: $0.patch.centre, away: 9) } + crews.values.flatMap(\.people).filter(\.entity.isEnabled).map { SceneSight(name: "paddler", place: $0.entity.position + SIMD3(0, 0.9, 0), away: 6) }
    }
}

/// The switches of the group on the Playground screen.
struct LandGroupToggles: View {
    @Binding var settings: LandGroup.Settings
    var body: some View {
        Toggle("Beehives", isOn: $settings.beehives)
        Toggle("Raised hides at the woods", isOn: $settings.hides)
        Toggle("Log piles", isOn: $settings.logPiles)
        Toggle("Water lilies", isOn: $settings.lilies)
        Toggle("Paddlers on the lakes", isOn: $settings.paddlers)
    }
}
