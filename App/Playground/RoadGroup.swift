// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import SwiftUI
import simd
import ErgoLabKit

/// What belongs to the road: snow poles, the shine of the marker posts, parked cars, and the orange lights of the plough. (The plough itself, the timber lorry and
/// the coach drive with the other oncoming vehicles in `updateCars`.)
@MainActor
final class RoadGroup: SceneGroup {
    /// Switches (part of `PlaygroundModel.Settings`: a change builds the scene again).
    struct Settings: Equatable {
        var snowPoles = true, reflectors = true, snowPlough = true, timberLorry = true, coaches = true, parkedCars = true
    }

    /// The poles and the parked cars along a piece of the way (`OSMDetails.length`).
    private struct Piece {
        var poles: ModelEntity?, cars: ModelEntity?
        var polePlaces: [SIMD3<Float>], carPlaces: [SIMD3<Float>]
        var tiles: Int, way: RouteSurfaces, isOpen: Bool, clear: Float
    }

    private let stage: SceneStage
    private var pieces: [Int: Piece] = [:], isBuilding = false, serial = 0, pieceCheck = 0.0
    /// The marker posts ahead, and the discs of light that are used again and again.
    private var posts: [RoadPosts.Post] = [], postCheck = 0.0, shines: [ModelEntity] = [], shineMaterial: UnlitMaterial?
    private var beacons: [ModelEntity] = [], beaconMaterial: UnlitMaterial?, clock = 0.0
    init(stage: SceneStage) { self.stage = stage }

    func step(_ dt: Double) {
        clock += dt
        updatePieces(dt)
        updateShines(dt)
        updateBeacons()
    }

    func clear() {
        for j in Array(pieces.keys) { removePiece(j) }
        for entity in shines + beacons { stage.remove(entity) }
        shines = []
        beacons = []
        shineMaterial = nil
        beaconMaterial = nil
        posts = []
        // (What is being made now is thrown away when it comes back.)
        serial += 1
        isBuilding = false
        (pieceCheck, postCheck) = (0, 0)
    }

    func jumped() {
        posts = []
        (pieceCheck, postCheck) = (0, 0)
    }

    // MARK: Poles and parked cars

    private func removePiece(_ j: Int) {
        guard let piece = pieces.removeValue(forKey: j) else { return }
        for entity in [piece.poles, piece.cars].compactMap({ $0 }) { stage.remove(entity) }
    }

    private func updatePieces(_ dt: Double) {
        for (j, piece) in pieces where piece.clear < 1 {
            let clear = min(piece.clear + Float(dt) / 1.5, 1)
            pieces[j]?.clear = clear
            for entity in [piece.poles, piece.cars].compactMap({ $0 }) { stage.setClear(entity, clear) }
        }
        pieceCheck -= dt
        guard pieceCheck <= 0, !isBuilding, let route = stage.route, let sampler = stage.sampler, let environment = stage.environment, let land = stage.landCover else { return }
        pieceCheck = 0.6
        let switches = stage.settings.roadGroup, season = environment.season, hasPoles = switches.snowPoles && season == .winter, hasCars = switches.parkedCars
        let wanted = OSMDetails.indices(route: route, from: stage.distance - 300, to: stage.distance + 900), way = stage.surfaces, tiles = stage.tilesArrived
        for j in Array(pieces.keys) where !wanted.contains(j) { removePiece(j) }
        guard hasPoles || hasCars else { return }
        guard let j = wanted.first(where: { j in
            let start = Double(j) * OSMDetails.length, end = min(start + OSMDetails.length, route.totalMeters)
            guard stage.details(j) != nil, stage.hasLand(from: start + 1, to: end - 1) else { return false }
            guard let piece = pieces[j] else { return true }
            return piece.isOpen && piece.tiles != tiles || piece.way != way && piece.way.differs(from: way, from: start, to: end)
        }), let data = stage.details(j) else { return }
        isBuilding = true
        let started = serial, now = stage.now, isSnowing = stage.settings.weather.precipitation == .snow, snowLine = environment.snowLine, start = Double(j) * OSMDetails.length, end = start + OSMDetails.length
        // (Houses and streets of the next piece can stand near too.)
        let around = [j - 1, j, j + 1].compactMap { stage.details($0) }
        Task {
            let made = await Task.detached(priority: .utility) {
                var isOpen = false
                let heightAt: (Double, Double) -> Double? = { east, north in
                    let h = sampler.nearHeight(east: east, north: north)
                    if h == nil { isOpen = true }
                    return h
                }
                let drawnAt: (Double, Double) -> Double? = { east, north in heightAt(east, north).map { $0 - way.trench(route: route, east: east, north: north) } }
                let buildings = around.flatMap(\.buildings), barriers = around.flatMap(\.barriers).map(\.points)
                var poles: [RoadPosts.Post] = [], spots: [ParkedCars.Spot] = []
                if hasPoles {
                    let levels = RoadLevels.make(route: route, landCover: land, from: start, to: end) { sampler.height(east: $0, north: $1) }
                    poles = RoadPosts.poles(route: route, from: start, to: end, season: season, snowLine: snowLine, surfaces: way, levels: levels,
                                            on: .init(landClass: { land.landClass(east: $0.x, north: $0.y) }, houses: buildings.map(\.ring), streets: around.flatMap(\.streets), barriers: barriers, heightAt: heightAt))
                }
                if hasCars {
                    spots = ParkedCars.spots(route: route, from: start, to: end, data: data, around: around, landClass: { land.landClass(east: $0.x, north: $0.y) }, heightAt: heightAt, drawnAt: drawnAt)
                }
                return (poles: poles, poleMesh: RoadPosts.mesh(poles: poles), spots: spots, carMesh: ParkedCars.mesh(spots) { season == .winter && (isSnowing || $0 > snowLine) }, isOpen: isOpen)
            }.value
            // (The poles last: they are in the scene at once, and must not be seen before they fade in.)
            let carMesh = made.carMesh.isEmpty ? nil : await stage.meshes("parked cars \(j)") { [made.carMesh] }?.first, poles = await stage.standing(made.poleMesh, name: "snow poles \(j)")
            guard started == serial else { if let poles { stage.remove(poles) }; return }
            isBuilding = false
            guard now == stage.now else { if let poles { stage.remove(poles) }; return }
            // (One that is made again does not fade in again.)
            let clear = pieces[j]?.clear ?? 0
            removePiece(j)
            let piece = Piece(poles: poles, cars: carMesh.flatMap { stage.body($0) }, polePlaces: made.poles.map(\.foot), carPlaces: made.spots.map(\.place), tiles: tiles, way: way, isOpen: made.isOpen, clear: clear)
            for entity in [piece.poles, piece.cars].compactMap({ $0 }) { stage.setClear(entity, clear) }
            pieces[j] = piece
        }
    }

    // MARK: Light

    private func disc(_ colour: UIColor, _ picture: [UInt8], _ size: Int) -> UnlitMaterial? {
        guard let texture = stage.texture(rgba: picture, width: size, height: size, alpha: true) else { return nil }
        var material = stage.seeThrough(texture)
        material.color.tint = colour
        return material
    }
    private func show(_ entity: ModelEntity, at place: SIMD3<Float>, size: Float, clear: Float, eye: SIMD3<Float>) {
        let to = eye - place, away = simd_length(to)
        guard clear > 0.01, away > 0.4 else { if entity.isEnabled { entity.isEnabled = false }; return }
        // (Turned to the eye, and a little in front of the thing that shines.)
        entity.position = place + to / away * 0.12
        entity.orientation = simd_quatf(angle: atan2(to.x, to.z), axis: [0, 1, 0]) * simd_quatf(angle: -asin(min(max(to.y / away, -1), 1)), axis: [1, 0, 0])
        entity.scale = SIMD3(repeating: size)
        stage.setClear(entity, min(clear, 0.99))
        if !entity.isEnabled { entity.isEnabled = true }
    }
    private func makeDisc(_ material: UnlitMaterial) -> ModelEntity {
        let entity = ModelEntity(mesh: .generatePlane(width: 1, height: 1), materials: [material])
        entity.isEnabled = false
        stage.add(entity)
        return entity
    }

    /// The reflectors that the light of the bike or of a car meets.
    private func updateShines(_ dt: Double) {
        let lamps = Float(stage.lamps), isOn = stage.settings.roadGroup.reflectors && stage.settings.nightLights && lamps > 0.05
        guard isOn, let route = stage.route, let sampler = stage.sampler else { for one in shines where one.isEnabled { one.isEnabled = false }; return }
        postCheck -= dt
        if postCheck <= 0 {
            postCheck = 0.7
            posts = RoadPosts.markers(route: route, from: stage.distance - 5, to: stage.distance + 260, surfaces: stage.surfaces, levels: stage.roadLevels) { sampler.nearHeight(east: $0, north: $1) }.filter { stage.isBuilt(at: $0.along) }
        }
        if shineMaterial == nil {
            shineMaterial = disc(UIColor(red: 1, green: 0.66, blue: 0.42, alpha: 1), RoadPosts.glow(), RoadPosts.glowSize)
            guard let shineMaterial else { return }
            shines = (0..<RoadPosts.shines).map { _ in makeDisc(shineMaterial) }
        }
        let forward = stage.forward, own = stage.rider + SIMD3(0, 0.95, 0) + forward * 0.6, eye = stage.eye, hasOwn = stage.hasBikeLight
        typealias Lamp = (place: SIMD3<Float>, forward: SIMD3<Float>, clear: Float)
        let reach = stage.distance + 320, up = SIMD3<Float>(0, 0.7, 0), ahead = SIMD3<Float>(0, 0, -1)
        var cars: [Lamp] = []
        for one in stage.oncoming where !one.car.isBike && one.car.along < reach { cars.append((one.position + up, one.orientation.act(ahead), one.car.clear)) }
        var lit: [(place: SIMD3<Float>, light: Float)] = []
        for post in posts {
            let place = post.foot + SIMD3<Float>(0, RoadPosts.reflector, 0)
            var light: Float = hasOwn ? RoadPosts.shine(at: place, lamp: own, forward: forward, reach: RoadPosts.bikeReach) : 0
            let near = RoadPosts.carShare(away: simd_distance(place, own))
            for car in cars where near > 0 { light = max(light, RoadPosts.shine(at: place, lamp: car.place, forward: car.forward, reach: RoadPosts.carReach) * near * car.clear) }
            light *= lamps * (1 - Float(stage.haze(Double(simd_distance(place, eye)))))
            if light > 0.01 { lit.append((place, light)) }
        }
        if lit.count > shines.count { lit.sort { $0.light > $1.light } }
        for (n, entity) in shines.enumerated() {
            guard n < lit.count else { if entity.isEnabled { entity.isEnabled = false }; continue }
            show(entity, at: lit[n].place, size: RoadPosts.size(away: simd_distance(lit[n].place, eye)), clear: lit[n].light, eye: eye)
        }
    }

    /// The turning lights on the cab of the plough (there is never more than one).
    private func updateBeacons() {
        guard let plough = stage.oncoming.first(where: { $0.car.kind == .plough }) else { for one in beacons where one.isEnabled { one.isEnabled = false }; return }
        if beaconMaterial == nil {
            beaconMaterial = disc(UIColor(red: 1, green: 0.55, blue: 0.08, alpha: 1), RoadTraffic.shine(), RoadTraffic.shineSize)
            guard let beaconMaterial else { return }
            beacons = HeavyVehicles.beacons.map { _ in makeDisc(beaconMaterial) }
        }
        let eye = stage.eye
        for (n, entity) in beacons.enumerated() {
            let place = plough.position + plough.orientation.act(HeavyVehicles.beacons[n]), away = simd_distance(place, eye)
            show(entity, at: place, size: 1.3 + min(away, 300) * 0.006, clear: HeavyVehicles.beacon(n, time: clock) * plough.car.clear * (1 - Float(stage.haze(Double(away))) * 0.8), eye: eye)
        }
    }

    // MARK: Report

    var report: String {
        let switches = stage.settings.roadGroup, heavy = stage.oncoming.map(\.car.kind)
        var poles = 0, cars = 0
        for piece in pieces.values { poles += piece.polePlaces.count; cars += piece.carPlaces.count }
        func count(_ isOn: Bool, _ n: Int) -> String { isOn ? "\(n)" : "off" }
        func driving(_ isOn: Bool, _ kind: RoadTraffic.Kind) -> String { count(isOn, heavy.count { $0 == kind }) }
        return "At the road: snow poles \(count(switches.snowPoles, poles)), parked cars \(count(switches.parkedCars, cars)) in \(pieces.count) pieces, "
            + "reflectors \(count(switches.reflectors, shines.count(where: \.isEnabled))) of \(posts.count) posts, "
            + "plough \(driving(switches.snowPlough, .plough)), timber lorry \(driving(switches.timberLorry, .timber)), coach \(driving(switches.coaches, .coach))"
    }
    var sights: [SceneSight] {
        var all: [SceneSight] = []
        for piece in pieces.values {
            all += piece.polePlaces.map { SceneSight(name: "pole", place: $0 + SIMD3<Float>(0, 1.1, 0), away: 5) }
            all += piece.carPlaces.map { SceneSight(name: "parked", place: $0 + SIMD3<Float>(0, 0.7, 0), away: 9) }
        }
        for shine in shines where shine.isEnabled { all.append(SceneSight(name: "reflector", place: shine.position, away: 6)) }
        for one in stage.oncoming where one.car.kind.isHeavy {
            all.append(SceneSight(name: one.car.kind == .plough ? "plough" : one.car.kind == .timber ? "timber" : "coach", place: one.position + SIMD3<Float>(0, 1.4, 0), away: 13))
        }
        return all
    }
}

/// The switches of the group on the Playground screen.
struct RoadGroupToggles: View {
    @Binding var settings: RoadGroup.Settings
    var body: some View {
        Toggle("Snow poles beside the road", isOn: $settings.snowPoles)
        Toggle("Reflectors shine in the light", isOn: $settings.reflectors)
        Toggle("Snow plough", isOn: $settings.snowPlough)
        Toggle("Timber lorry", isOn: $settings.timberLorry)
        Toggle("Coach", isOn: $settings.coaches)
        Toggle("Parked cars", isOn: $settings.parkedCars)
    }
}
