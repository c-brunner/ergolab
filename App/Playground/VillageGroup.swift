// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import SwiftUI
import simd
import ErgoLabKit

/// Life around the houses: cats, chickens, tables under parasols, televisions behind windows, strings of lights along the eaves.
@MainActor
final class VillageGroup: SceneGroup {
    /// Switches (part of `PlaygroundModel.Settings`: a change builds the scene again).
    struct Settings: Equatable {
        /// Cats beside houses (`HouseCat`), hens and a rooster beside farms (`Chickens`).
        var cats = true, chickens = true
        /// Tables with chairs and a parasol in summer (`GardenTables`).
        var parasols = true
        /// The light of televisions in the evening (`Televisions`), strings of lights along the eaves in winter (`EaveLights`).
        var televisions = true, eaveLights = true
    }

    /// The lights of a piece of the map. They belong to the houses as these were built, and are made again with them.
    private struct Lights {
        var homes: BuildingMesh.Homes, parts: [(kind: HouseLightGraph.Kind, entity: ModelEntity)] = [], clear: Float = 0
        var rooms: [Televisions.Room] = [], strings: [[SIMD3<Float>]] = []
    }
    /// What stands and lives beside the houses of a piece.
    private struct Yard { var yards: VillageYards, entity: ModelEntity?, clear: Float, tiles: Int, needsMesh: Bool }
    private struct CatOne { var cat: HouseCat, body: ModelEntity, head: ModelEntity, tail: ModelEntity, look = SIMD2<Float>(), shown = -1, tailShown = -1, born: Double, place = SIMD3<Float>() }
    private struct Flock { var chickens: Chickens, bodies: [ModelEntity], shown: [Int], born: Double, place: SIMD3<Float> }

    private let stage: SceneStage
    private var clock = 0.0, check = 0.0
    private var lights: [Int: Lights] = [:], yards: [Int: Yard] = [:], lightsBuilding = false, yardsBuilding = false
    private var graphs: [HouseLightGraph.Kind: ShaderGraphMaterial] = [:], graphsLoading: Set<HouseLightGraph.Kind> = [], problem: String?
    private var catMeshes: [Int: [MeshResource]] = [:], henMeshes: [Int: [MeshResource]] = [:], meshesLoading: Set<String> = []
    private var cats: [SIMD2<Int>: CatOne] = [:], flocks: [SIMD2<Int>: Flock] = [:]
    /// Seen for the first time when the rider was right there already: they stay hidden until the rider has gone.
    private var missed: [SIMD2<Int>: SIMD3<Float>] = [:]
    /// The scene has just been built or the rider put here: everything may appear, also near the rider.
    private var fresh = 0.0

    init(stage: SceneStage) { self.stage = stage }

    private var settings: Settings { stage.settings.villageGroup }

    func step(_ dt: Double) {
        clock += dt
        fresh += dt
        check -= dt
        fadeIn(Float(dt))
        if check <= 0 {
            check = 0.6
            updateLights()
            updateYards()
            chooseAnimals()
        }
        moveCats(dt)
        moveChickens(dt)
    }

    func clear() {
        for j in Array(lights.keys) { removeLights(j) }
        for j in Array(yards.keys) { removeYard(j) }
        clearAnimals()
        (catMeshes, henMeshes, meshesLoading) = ([:], [:], [])
        (lightsBuilding, yardsBuilding, check, fresh, problem) = (false, false, 0, 0, nil)
    }

    func jumped() {
        clearAnimals()
        (check, fresh) = (0, 0)
    }

    private func clearAnimals() {
        for cell in Array(cats.keys) { removeCat(cell) }
        for cell in Array(flocks.keys) { removeFlock(cell) }
        missed = [:]
    }
    private func removeLights(_ j: Int) { for part in lights.removeValue(forKey: j)?.parts ?? [] { stage.remove(part.entity) } }
    private func removeYard(_ j: Int) { if let entity = yards.removeValue(forKey: j)?.entity { stage.remove(entity) } }
    private func removeCat(_ cell: SIMD2<Int>) { if let one = cats.removeValue(forKey: cell) { stage.remove(one.body) } }
    private func removeFlock(_ cell: SIMD2<Int>) { for body in flocks.removeValue(forKey: cell)?.bodies ?? [] { stage.remove(body) } }

    /// New pieces come in softly.
    private func fadeIn(_ dt: Float) {
        for (j, piece) in lights where piece.clear < 1 && piece.parts.allSatisfy({ $0.entity.isEnabled }) {
            let clear = min(piece.clear + dt / 1.5, 1)
            lights[j]?.clear = clear
            for part in piece.parts { stage.setClear(part.entity, clear) }
        }
        for (j, yard) in yards where yard.clear < 1 {
            guard let entity = yard.entity else { continue }
            let clear = min(yard.clear + dt / 1.5, 1)
            yards[j]?.clear = clear
            stage.setClear(entity, clear)
        }
    }

    private func wanted(_ route: LocalRoute) -> [Int] { OSMDetails.indices(route: route, from: stage.distance - 300, to: stage.distance + 900) }

    // MARK: Lights

    private func updateLights() {
        guard let route = stage.route, let environment = stage.environment else { return }
        let pieces = wanted(route), share = settings.televisions ? Televisions.share(solarHour: environment.solarHour, sunElevation: environment.sunElevation) : 0
        let hasStrings = settings.eaveLights && EaveLights.shine(season: environment.season, solarHour: environment.solarHour, sunElevation: environment.sunElevation)
        for j in Array(lights.keys) where !pieces.contains(j) || stage.homes(j) == nil { removeLights(j) }
        guard share > 0 || hasStrings, !lightsBuilding, let j = pieces.first(where: { j in stage.homes(j).map { $0 !== lights[j]?.homes } ?? false }), let homes = stage.homes(j) else { return }
        lightsBuilding = true
        let started = stage.now, from = Double(j) * OSMDetails.length, to = from + OSMDetails.length
        Task {
            let made = await Task.detached(priority: .utility) {
                let rooms = share > 0 ? Televisions.rooms(homes: homes.all, route: route, from: from, to: to, share: share) : [], strings = hasStrings ? EaveLights.lamps(homes: homes.all, route: route, from: from, to: to) : []
                return (rooms: rooms, strings: strings, panes: Televisions.mesh(rooms), lamps: EaveLights.mesh(strings.flatMap { $0 }))
            }.value
            var parts: [(kind: HouseLightGraph.Kind, entity: ModelEntity)] = []
            for (kind, mesh) in [(HouseLightGraph.Kind.television, made.panes), (.eaves, made.lamps)] where !mesh.isEmpty {
                guard let resource = await stage.plain(mesh, name: "\(kind.rawValue) \(j)") else { continue }
                let entity = ModelEntity(mesh: resource, materials: [])
                entity.model?.boundsMargin = kind == .eaves ? 2 : 0
                parts.append((kind, entity))
            }
            guard started == stage.now else { return }
            lightsBuilding = false
            // (Those of the houses as they were before go at the same moment, and what was seen already does not fade in again.)
            let clear = lights[j]?.clear ?? 0
            removeLights(j)
            for part in parts {
                stage.add(part.entity)
                show(part.kind, on: part.entity)
                stage.setClear(part.entity, clear)
                load(part.kind)
            }
            lights[j] = Lights(homes: homes, parts: parts, clear: clear, rooms: made.rooms, strings: made.strings)
        }
    }

    private func show(_ kind: HouseLightGraph.Kind, on entity: ModelEntity) {
        entity.isEnabled = false
        guard var material = graphs[kind], let environment = stage.environment else { return }
        do {
            // (The televisions shine fully as soon as the lamps in the other windows do.)
            try material.setParameter(name: HouseLightGraph.Input.light.rawValue, value: .float(Float(min(stage.lamps * (kind == .television ? 1.3 : 1), 1))))
            try material.setParameter(name: HouseLightGraph.Input.fog.rawValue, value: .float(environment.sky.hasObjectHaze ? Float(environment.sky.fog) : 0))
            try material.setParameter(name: HouseLightGraph.Input.closing.rawValue, value: .float(Float(1 / environment.sky.hazeLength)))
            entity.model?.materials = [material]
            entity.isEnabled = true
        } catch { problem = String(describing: error) }
    }

    private func load(_ kind: HouseLightGraph.Kind) {
        guard graphs[kind] == nil, problem == nil, graphsLoading.insert(kind).inserted else { return }
        Task {
            do {
                var material = try await ShaderGraphMaterial(named: HouseLightGraph.materialPath, from: Data(HouseLightGraph.usda(kind).utf8))
                material.writesDepth = false
                material.faceCulling = .none
                graphs[kind] = material
                for part in lights.values.flatMap(\.parts) where part.kind == kind { show(kind, on: part.entity) }
            } catch { problem = String(describing: error) }
            graphsLoading.remove(kind)
        }
    }

    // MARK: Beside the houses

    private func updateYards() {
        guard let route = stage.route, let sampler = stage.sampler, let environment = stage.environment, let land = stage.landCover else { return }
        let pieces = wanted(route), precipitation = stage.precipitation
        for j in Array(yards.keys) where !pieces.contains(j) { removeYard(j) }
        let wishes = VillageYards.Wishes(cats: settings.cats && HouseCat.isOut(sunElevation: environment.sunElevation, precipitation: precipitation),
                                         chickens: settings.chickens && Chickens.areOut(sunElevation: environment.sunElevation, season: environment.season, precipitation: precipitation),
                                         tables: settings.parasols && GardenTables.standOutside(season: environment.season, precipitation: precipitation), areOpen: GardenTables.areOpen(sunElevation: environment.sunElevation))
        guard wishes.cats || wishes.chickens || wishes.tables, !yardsBuilding else { return }
        // (The land, the houses and what is known of the next pieces, whose houses can stand near too.)
        guard let j = pieces.first(where: { j in
            guard yards[j].map({ $0.needsMesh || ($0.yards.isOpen && $0.tiles != stage.tilesArrived) }) ?? true, stage.homes(j) != nil else { return false }
            let start = Double(j) * OSMDetails.length
            return stage.hasLand(from: start + 1, to: start + OSMDetails.length - 1)
        }), let data = stage.details(j), let homes = stage.homes(j) else { return }
        yardsBuilding = true
        let started = stage.now, tiles = stage.tilesArrived, way = stage.surfaces, around = [j - 1, j, j + 1].compactMap { stage.details($0) }, snowLine = environment.snowLine
        let from = Double(j) * OSMDetails.length, to = from + OSMDetails.length, streams = stage.waterways(from: from, to: to)
        Task {
            let made = await Task.detached(priority: .utility) {
                let houses = around.flatMap(\.buildings).map(\.ring), heightAt: (Double, Double) -> Double? = { east, north in sampler.nearHeight(east: east, north: north).map { $0 - way.trench(route: route, east: east, north: north) } }
                var places = VillagePlaces(landClass: { land.landClass(east: $0.x, north: $0.y) }, houses: houses, route: route, wayWidth: { way.width(at: $0) }, heightAt: heightAt)
                places.streets = around.flatMap(\.streets)
                places.streams = streams
                places.barriers = around.flatMap(\.barriers).map(\.points)
                places.rails = around.flatMap(\.railways).map(\.points)
                places.crops = around.flatMap(\.polygons).filter { $0.crop != nil }.map(\.ring)
                places.things = land.trees.map { ($0.position, 1.2) } + around.flatMap(\.furniture).map { ($0.position, 1.2) } + around.flatMap(\.landmarks).map { ($0.position, 2.5) }
                // (As `PlaygroundScene.updateYards` hangs it.)
                let ground = YardLife.Ground(landClass: places.landClass, houses: houses, streets: data.streets.map(\.points), rows: data.polygons.filter { $0.crop != nil }.map(\.ring), heightAt: heightAt)
                places.laundry = YardLife.lines(homes: data.buildings.filter(\.isHome).map(\.ring), route: route, from: from, to: to, on: ground)
                // (Where `RoadGroup` parks cars, whether they are switched on or not.)
                let parked = ParkedCars.spots(route: route, from: from, to: to, data: data, around: around, landClass: places.landClass, heightAt: { sampler.nearHeight(east: $0, north: $1) }, drawnAt: heightAt)
                places.things += parked.map { (SIMD2(Double($0.place.x), Double(-$0.place.z)), 2.9) }
                return VillageYards.make(homes: homes.all, farms: data.buildings.filter(\.isFarm), from: from, to: to, snowLine: snowLine, wishes: wishes, places: places)
            }.value
            let entity = made.mesh.isEmpty ? nil : await stage.standing(made.mesh, name: "tables \(j)")
            guard started == stage.now else { if let entity { stage.remove(entity) }; return }
            yardsBuilding = false
            let clear = yards[j]?.clear ?? 0
            removeYard(j)
            if let entity { stage.setClear(entity, clear) }
            yards[j] = Yard(yards: made, entity: entity, clear: clear, tiles: tiles, needsMesh: entity == nil && !made.mesh.isEmpty)
        }
    }

    // MARK: Animals

    private func meshes(_ kind: String, _ look: Int, into kept: ReferenceWritableKeyPath<VillageGroup, [Int: [MeshResource]]>, _ make: @escaping @Sendable () -> [MeshData]) {
        let name = "\(kind) \(look)"
        guard self[keyPath: kept][look] == nil, meshesLoading.insert(name).inserted else { return }
        let started = stage.now
        Task {
            let made = await stage.meshes(kind, make)
            guard started == stage.now else { return }
            self[keyPath: kept][look] = made
            meshesLoading.remove(name)
        }
    }

    /// Which cats and flocks are drawn: the nearest ones, and those that are there already as long as they can be seen.
    private func chooseAnimals() {
        let rider = stage.rider
        func away(_ p: SIMD3<Float>) -> Float { simd_distance(p, rider) }
        for (cell, place) in missed where away(place) > 60 { missed[cell] = nil }
        var knownCats: [SIMD2<Int>: HouseCat] = [:], knownYards: [SIMD2<Int>: Chickens.Yard] = [:]
        for j in yards.keys.sorted() {
            for cat in yards[j]?.yards.cats ?? [] where knownCats[cat.cell] == nil && away(cat.middle) < HouseCat.range { knownCats[cat.cell] = cat }
            for flock in yards[j]?.yards.flocks ?? [] where knownYards[flock.cell] == nil && away(flock.centre) < Chickens.range { knownYards[flock.cell] = flock }
        }
        for (cell, one) in Array(cats) { if let cat = HouseCat.after(one.cat, next: knownCats[cell], away: away(one.cat.middle)) { cats[cell]?.cat = cat } else { removeCat(cell) } }
        for (cell, one) in Array(flocks) where !Chickens.stays(one.chickens.yard, next: knownYards[cell], away: away(one.chickens.yard.centre)) { removeFlock(cell) }

        /// (Out of nothing only right after the start or a jump.)
        func mayCome(_ cell: SIMD2<Int>, _ place: SIMD3<Float>, _ tooNear: Float) -> Bool {
            if missed[cell] != nil { return false }
            if fresh > 12, away(place) < tooNear { missed[cell] = place; return false }
            return true
        }
        for (cell, cat) in knownCats.sorted(by: { away($0.value.middle) < away($1.value.middle) }) where cats[cell] == nil && cats.count < HouseCat.limit && mayCome(cell, cat.middle, HouseCat.tooNear) {
            let look = cat.look
            meshes("cat", look, into: \.catMeshes) { HouseCat.bodies(look: look) + [HouseCat.head(look: look)] + HouseCat.tails(look: look) }
            guard let all = catMeshes[look], let body = stage.body(all[0]), let head = stage.body(all[HouseCat.headMesh]), let tail = stage.body(all[HouseCat.headMesh + 1]) else { continue }
            body.isEnabled = false
            body.addChild(head)
            body.addChild(tail)
            cats[cell] = CatOne(cat: cat, body: body, head: head, tail: tail, born: clock)
        }
        for (cell, yard) in knownYards.sorted(by: { away($0.value.centre) < away($1.value.centre) }) where flocks[cell] == nil && flocks.count < Chickens.limit && mayCome(cell, yard.centre, Chickens.tooNear) {
            let chickens = Chickens(yard: yard), looks = Set(chickens.birds.map(\.look))
            for look in looks { meshes("hen", look, into: \.henMeshes) { Chickens.meshes(look: look) } }
            guard looks.allSatisfy({ henMeshes[$0] != nil }) else { continue }
            let bodies = chickens.birds.compactMap { bird in henMeshes[bird.look].flatMap { stage.body($0[0]) } }
            guard bodies.count == chickens.birds.count else { for body in bodies { stage.remove(body) }; continue }
            for body in bodies { body.isEnabled = false }
            flocks[cell] = Flock(chickens: chickens, bodies: bodies, shown: bodies.map { _ in 0 }, born: clock, place: yard.centre)
        }
    }

    private func moveCats(_ dt: Double) {
        let rider = stage.rider
        for cell in cats.keys {
            guard var one = cats[cell], let all = catMeshes[one.cat.look] else { continue }
            let clear = HouseCat.clear(away: simd_distance(one.cat.middle, rider)) * Float(min((clock - one.born) / 2, 1)), shows = clear > 0.005
            if one.body.isEnabled != shows { one.body.isEnabled = shows }
            guard shows else { continue }
            let pose = one.cat.pose(time: clock)
            one.look = HouseCat.follow(one.look, one.cat.gaze(pose, rider: rider, time: clock), dt: dt)
            if pose.body != one.shown { one.shown = pose.body; one.body.model?.mesh = all[pose.body] }
            if pose.tail != one.tailShown { one.tailShown = pose.tail; one.tail.model?.mesh = all[HouseCat.headMesh + 1 + pose.tail] }
            one.place = pose.position
            one.body.position = pose.position
            one.body.orientation = pose.heading
            one.head.position = pose.neck
            one.head.orientation = simd_quatf(angle: one.look.x, axis: [0, 1, 0]) * simd_quatf(angle: one.look.y, axis: [1, 0, 0])
            one.tail.position = pose.root
            one.tail.orientation = simd_quatf(angle: one.cat.sway(pose, time: clock), axis: pose.rise > 0.5 ? [0, 0, 1] : [0, 1, 0])
            stage.setClear(one.body, clear)
            cats[cell] = one
        }
    }

    private func moveChickens(_ dt: Double) {
        let rider = stage.rider
        for cell in flocks.keys {
            guard var one = flocks[cell] else { continue }
            let clear = Chickens.clear(away: simd_distance(one.chickens.yard.centre, rider)) * Float(min((clock - one.born) / 2, 1)), shows = clear > 0.005
            one.chickens.step(dt, rider: rider)
            for (n, bird) in one.chickens.birds.enumerated() {
                let body = one.bodies[n]
                if body.isEnabled != shows { body.isEnabled = shows }
                guard shows else { continue }
                if bird.frame != one.shown[n], let mesh = henMeshes[bird.look]?[bird.frame] { one.shown[n] = bird.frame; body.model?.mesh = mesh }
                body.position = one.chickens.position(bird)
                body.orientation = simd_quatf(angle: bird.heading, axis: [0, 1, 0])
                stage.setClear(body, clear)
            }
            flocks[cell] = one
        }
    }

    // MARK: Report

    var report: String {
        let all = yards.values.map(\.yards), lit = Array(lights.values)
        func shown(_ isOn: Bool, _ text: String) -> String { isOn ? text : "off" }
        return "Around the houses: cats \(shown(settings.cats, "\(cats.count) of \(all.map(\.cats.count).reduce(0, +))")), chickens \(shown(settings.chickens, "\(flocks.values.map(\.bodies.count).reduce(0, +)) in \(flocks.count) of \(all.map(\.flocks.count).reduce(0, +)) flocks")) (\(all.map(\.farms).reduce(0, +)) farms), parasols \(shown(settings.parasols, "\(all.map(\.tables.count).reduce(0, +))")), televisions \(shown(settings.televisions, "\(lit.map(\.rooms.count).reduce(0, +))")), lights along eaves \(shown(settings.eaveLights, "\(lit.flatMap(\.strings).map(\.count).reduce(0, +)) at \(lit.map(\.strings.count).reduce(0, +)) houses"))\(problem.map { ", \($0)" } ?? "")"
    }

    var sights: [SceneSight] {
        cats.values.filter(\.body.isEnabled).map { SceneSight(name: "cat", place: $0.place + SIMD3(0, 0.2, 0), away: 1.6) }
            + flocks.values.filter { $0.bodies.first?.isEnabled == true }.map { SceneSight(name: "chickens", place: $0.place + SIMD3(0, 0.2, 0), away: 5) }
            + yards.values.filter { $0.entity != nil }.flatMap(\.yards.tables).map { SceneSight(name: "parasol", place: $0.foot + SIMD3(0, 1.2, 0), away: 6) }
            + lights.values.flatMap(\.rooms).map { SceneSight(name: "television", place: $0.windows[0].centre, away: 9) }
            + lights.values.flatMap(\.strings).map { SceneSight(name: "lights", place: $0[$0.count / 4], away: 16) }
    }
}

/// The switches of the group on the Playground screen.
struct VillageGroupToggles: View {
    @Binding var settings: VillageGroup.Settings
    var body: some View {
        Toggle("Cats beside houses", isOn: $settings.cats)
        Toggle("Chickens beside farms", isOn: $settings.chickens)
        Toggle("Tables under parasols in summer", isOn: $settings.parasols)
        Toggle("Televisions behind windows in the evening", isOn: $settings.televisions)
        Toggle("Lights along the eaves in winter", isOn: $settings.eaveLights)
    }
}
