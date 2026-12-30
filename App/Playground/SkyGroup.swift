// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import SwiftUI
import simd
import ErgoLabKit

/// What appears in the sky now and then: night-shining clouds, the shadow of the earth, lens clouds, satellites, sheet lightning.
/// Which of them there can be follows from the weather, the season and the hour, and all of these build the scene again; so each is made once after `clear`.
@MainActor
final class SkyGroup: SceneGroup {
    /// Switches (part of `PlaygroundModel.Settings`: a change builds the scene again).
    struct Settings: Equatable {
        var nightClouds = true, earthShadow = true, lensClouds = true, satellites = true, sheetLightning = true
    }

    /// The order in the sky, all behind the clouds (1), the rings and the shooting stars (0).
    private enum Order { static let shadow: Int32 = -6, nightClouds: Int32 = -5, satellite: Int32 = -4, bank: Int32 = -3, glow: Int32 = -2, lens: Int32 = -1 }

    private let stage: SceneStage
    init(stage: SceneStage) { self.stage = stage }

    /// Something wide that stays around the eye; it comes in softly when its picture is there.
    private struct Wide { var entity: ModelEntity, age = 0.0 }
    private struct Lens { var cloud: LensClouds.Cloud, entity: ModelEntity, clear: Float = 0 }

    private var isBuilt = false, builds = 0, problem: String?
    private var shadow: Wide?, ripples: [NightShiningClouds.Layer: Wide] = [:], shadowSight = SIMD3<Float>.zero, nightSight = SIMD3<Float>.zero
    private var driftClock = 0.0
    // Lens clouds: those of the piece of the way, and older ones that dissolve.
    private var lensDay = false, lensPiece: Int?, lensBusy = false, lensWanted: Set<LensClouds.Cloud.ID> = [], lenses: [Lens] = [], lensQuick = true
    // Satellites. (The clock begins in the middle of a crossing.)
    private var satellitesFly = false, satellite: ModelEntity?, satelliteClock = 200.0, satelliteSlot = Int.min, satelliteAhead = 0.0, satelliteSight: SIMD3<Float>?
    // Sheet lightning.
    private var stormStrength: Float = 0, stormBusy = false, stormDone = false, stormClock = 0.0, storms = 0, bank: Wide?, glows: [ModelEntity] = [], stormSight = SIMD3<Float>.zero
    private var check = 0.0

    func step(_ dt: Double) {
        guard let environment = stage.environment else { return }
        if !isBuilt { build(environment) }
        check -= dt
        if check <= 0 {
            check = 1
            lookForLenses(environment)
            lookForStorm(environment)
        }
        let eye = stage.eye, isOutside = stage.tunnelDark < 0.5
        driftClock += dt
        func place(_ wide: inout Wide?) {
            guard let entity = wide?.entity else { return }
            entity.position = eye
            entity.isEnabled = isOutside
            guard let age = wide?.age, age < 4 else { return }
            wide?.age = age + dt
            stage.setClear(entity, Float(min((age + dt) / 3, 1)))
        }
        place(&shadow)
        for layer in NightShiningClouds.Layer.allCases {
            place(&ripples[layer])
            ripples[layer]?.entity.orientation = simd_quatf(angle: NightShiningClouds.drift(layer, time: driftClock), axis: [0, 1, 0])
        }
        stepLenses(dt, eye: eye, isOutside: isOutside)
        stepSatellite(dt, eye: eye, isOutside: isOutside, environment)
        stepStorm(dt, eye: eye, isOutside: isOutside)
    }

    func clear() {
        builds += 1
        isBuilt = false
        problem = nil
        for one in [shadow?.entity, satellite].compactMap({ $0 }) + ripples.values.map(\.entity) + lenses.map(\.entity) { stage.remove(one) }
        clearStorm()
        shadow = nil
        ripples = [:]
        lenses = []
        lensDay = false
        lensPiece = nil
        lensBusy = false
        lensWanted = []
        lensQuick = true
        satellite = nil
        satellitesFly = false
        satelliteSight = nil
        stormStrength = 0
        check = 0
    }

    func jumped() {
        lensQuick = true
        satelliteSlot = Int.min
        clearStorm()
        check = 0
    }

    // MARK: Making things

    /// A picture on a mesh in the sky, made on another thread; `nil` when the scene was built again meanwhile.
    private func make(_ mesh: MeshData, _ name: String, width: Int, height: Int, order: Int32, mipmaps: Bool = false, pixels: @escaping @Sendable () -> [UInt8]) async -> ModelEntity? {
        let started = builds, moment = stage.now
        let rgba = await Task.detached(priority: .utility, operation: pixels).value
        guard started == builds, moment == stage.now else { return nil }
        guard let resource = await stage.plain(mesh, name: name), let texture = stage.texture(rgba: rgba, width: width, height: height, mipmaps: mipmaps, alpha: true) else { problem = "no \(name)"; return nil }
        guard started == builds, moment == stage.now else { return nil }
        let entity = ModelEntity(mesh: resource, materials: [stage.seeThrough(texture)])
        entity.components.set(ModelSortGroupComponent(group: stage.skyOrder, order: order))
        entity.isEnabled = false
        stage.add(entity)
        return entity
    }

    private func build(_ environment: LiveEnvironment) {
        isBuilt = true
        let settings = stage.settings.skyGroup, wet = stage.precipitation
        let dusk = settings.earthShadow ? EarthShadow.strength(environment: environment, precipitation: wet) : 0
        if dusk > 0.01 {
            let patch = EarthShadow.patch(environment: environment)
            shadowSight = patch.middle(elevation: 9)
            Task {
                guard let entity = await make(patch.mesh(), "shadow of the earth", width: EarthShadow.width, height: EarthShadow.height, order: Order.shadow, pixels: { EarthShadow.pixels(environment: environment, strength: dusk) }) else { return }
                shadow = Wide(entity: entity)
            }
        }
        let shine = settings.nightClouds ? NightShiningClouds.strength(environment: environment, precipitation: wet) : 0
        if shine > 0.01 {
            let patch = NightShiningClouds.patch(environment: environment)
            nightSight = patch.middle(elevation: 12)
            for layer in NightShiningClouds.Layer.allCases {
                Task {
                    guard let entity = await make(patch.mesh(), "night clouds", width: NightShiningClouds.width, height: NightShiningClouds.height, order: Order.nightClouds,
                                                  pixels: { NightShiningClouds.pixels(layer, environment: environment, strength: shine) }) else { return }
                    ripples[layer] = Wide(entity: entity)
                }
            }
        }
        satellitesFly = settings.satellites && Satellites.fly(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: wet)
        if satellitesFly {
            Task {
                guard let entity = await make(ShootingStars.mesh(), "satellite", width: Satellites.pixelSize, height: Satellites.pixelSize, order: Order.satellite, pixels: { Satellites.pixels() }) else { return }
                satellite = entity
            }
        }
        if settings.lensClouds, let origin = stage.frame?.origin {
            lensDay = LensClouds.stand(environment: environment, precipitation: wet, course: SIMD2(origin.latitude, origin.longitude))
        }
        stormStrength = settings.sheetLightning ? SheetLightning.strength(environment: environment, precipitation: wet) : 0
    }

    // MARK: Lens clouds

    private func lookForLenses(_ environment: LiveEnvironment) {
        let k = LensClouds.piece(at: stage.distance)
        guard lensDay, !lensBusy, lensPiece != k, let route = stage.route, let sampler = stage.sampler else { return }
        lensBusy = true
        let started = builds
        Task {
            let found = await Task.detached(priority: .utility) { LensClouds.clouds(piece: k, route: route) { sampler.height(east: $0, north: $1, zoom: 10) } }.value
            guard started == builds else { return }
            // (Not all heights are there yet: again in a second.)
            guard let found else { return lensBusy = false }
            lensWanted = Set(found.map(\.id))
            for cloud in found where !lenses.contains(where: { $0.cloud.id == cloud.id }) {
                let turn = LensClouds.facing(from: cloud.place, eye: stage.eye)
                guard let entity = await make(LensClouds.mesh(), "lens cloud", width: LensClouds.width, height: LensClouds.height, order: Order.lens, mipmaps: true,
                                              pixels: { LensClouds.pixels(cloud, environment: environment, turn: turn) }) else { if started == builds { lensBusy = false; lensPiece = k }; return }
                entity.position = cloud.place
                entity.scale = SIMD3(repeating: cloud.width)
                lenses.append(Lens(cloud: cloud, entity: entity))
            }
            lensPiece = k
            lensBusy = false
        }
    }

    private func stepLenses(_ dt: Double, eye: SIMD3<Float>, isOutside: Bool) {
        guard !lenses.isEmpty else { return }
        // They form and dissolve slowly; only at the start and after a jump they are there soon.
        let rate = Float(dt / (lensQuick ? 3 : 40))
        // (New ones wait until the old ones are gone: never more than three.)
        let hasOld = lenses.contains { !lensWanted.contains($0.cloud.id) && $0.clear > 0 }
        for n in lenses.indices.reversed() {
            let isWanted = lensWanted.contains(lenses[n].cloud.id)
            let clear = min(max(lenses[n].clear + (!isWanted ? -rate : hasOld ? 0 : rate), 0), 1)
            if !isWanted, clear <= 0 { stage.remove(lenses.remove(at: n).entity); continue }
            let entity = lenses[n].entity
            if clear != lenses[n].clear { stage.setClear(entity, clear); lenses[n].clear = clear }
            entity.isEnabled = isOutside && clear > 0
            entity.orientation = LensClouds.facing(from: lenses[n].cloud.place, eye: eye)
        }
        if lensQuick, !lensBusy, lensPiece == LensClouds.piece(at: stage.distance), lenses.allSatisfy({ $0.clear >= 1 }) { lensQuick = false }
    }

    // MARK: Satellites

    /// The direction the ride looks in (degrees clockwise from north).
    private var ahead: Double { let f = stage.forward; return Double(atan2(f.x, -f.z)) * 180 / .pi }

    private func stepSatellite(_ dt: Double, eye: SIMD3<Float>, isOutside: Bool, _ environment: LiveEnvironment) {
        guard satellitesFly, let satellite else { return }
        satelliteClock += dt
        let slot = Satellites.number(time: satelliteClock)
        if slot != satelliteSlot {
            satelliteSlot = slot
            satelliteAhead = ahead
        }
        let sight = Satellites.sight(time: satelliteClock, ahead: satelliteAhead, sun: environment.sunDirection)
        satelliteSight = sight?.direction
        satellite.isEnabled = sight != nil && isOutside
        guard let sight else { return }
        satellite.position = eye + sight.direction * SkyPatch.radius
        satellite.orientation = LensClouds.facing(from: satellite.position, eye: eye)
        satellite.scale = SIMD3(repeating: SkyPatch.radius * Satellites.size * 2)
        stage.setClear(satellite, sight.light)
    }

    // MARK: Sheet lightning

    private func clearStorm() {
        storms += 1
        for one in glows + [bank?.entity].compactMap({ $0 }) { stage.remove(one) }
        bank = nil
        glows = []
        stormBusy = false
        stormDone = false
    }

    private func lookForStorm(_ environment: LiveEnvironment) {
        // (Up on the pass it has faded out: when the ride comes down again it is placed anew.)
        guard SheetLightning.warmth(altitude: Double(stage.eye.y)) > 0 else { if stormDone { clearStorm() }; return }
        guard stormStrength > 0.01, !stormBusy, !stormDone, let sampler = stage.sampler else { return }
        stormBusy = true
        let eye = stage.eye, ahead = ahead, strength = stormStrength, started = storms
        let avoid = stage.settings.skyGroup.nightClouds && NightShiningClouds.strength(environment: environment, precipitation: stage.precipitation) > 0.01 ? NightShiningClouds.patch(environment: environment).azimuth : nil
        Task {
            let found = await Task.detached(priority: .utility) {
                SheetLightning.place(ahead: ahead, avoid: avoid) { azimuth in
                    SheetLightning.horizon(azimuth: azimuth, east: Double(eye.x), north: -Double(eye.z), eye: Double(eye.y)) { sampler.height(east: $0, north: $1, zoom: 12) ?? sampler.height(east: $0, north: $1, zoom: 10) }
                }
            }.value
            guard started == storms else { return }
            guard let found else { return stormBusy = false }
            stormDone = true
            let patch = SheetLightning.patch(azimuth: found.azimuth, horizon: found.horizon)
            guard let dark = await make(patch.mesh(), "bank of clouds", width: SheetLightning.width, height: SheetLightning.height, order: Order.bank,
                                        pixels: { SheetLightning.bankPixels(environment: environment, patch: patch, horizon: found.horizon, strength: strength) }) else { return }
            guard started == storms else { return stage.remove(dark) }
            bank = Wide(entity: dark)
            for part in 0...1 {
                guard let glow = await make(patch.mesh(), "sheet lightning", width: SheetLightning.width, height: SheetLightning.height, order: Order.glow,
                                            pixels: { SheetLightning.glowPixels(part: part, patch: patch, horizon: found.horizon, strength: strength) }) else { return }
                guard started == storms else { return stage.remove(glow) }
                glows.append(glow)
            }
            stormSight = patch.middle(elevation: min(max(found.horizon, 1), 9) + 3)
        }
    }

    private func stepStorm(_ dt: Double, eye: SIMD3<Float>, isOutside: Bool) {
        guard let dark = bank?.entity, let age = bank?.age else { return }
        let warmth = SheetLightning.warmth(altitude: Double(eye.y))
        bank?.age = age + dt
        dark.position = eye
        dark.isEnabled = isOutside && warmth > 0
        stage.setClear(dark, warmth * Float(min((age + dt) / 3, 1)))
        guard glows.count == 2 else { return }
        stormClock += dt
        let now = SheetLightning.glow(time: stormClock)
        for (part, glow) in glows.enumerated() {
            let light = part == now.part && isOutside ? now.light * warmth : 0
            glow.isEnabled = light > 0.004
            guard light > 0.004 else { continue }
            glow.position = eye
            stage.setClear(glow, light)
        }
    }

    // MARK: Report

    var report: String {
        let settings = stage.settings.skyGroup
        func text(_ isOn: Bool, _ there: Bool, _ words: String) -> String { !isOn ? "off" : there ? words : "none now" }
        return "More in the sky: \(problem.map { $0 + ", " } ?? "")night-shining clouds \(text(settings.nightClouds, !ripples.isEmpty, "on")), shadow of the earth \(text(settings.earthShadow, shadow != nil, "on")), "
            + "lens clouds \(text(settings.lensClouds, lenses.contains { $0.clear > 0 }, "\(lenses.count { $0.clear > 0 })")), satellites \(text(settings.satellites, satellitesFly, satelliteSight == nil ? "now and then" : "one in sight")), "
            + "sheet lightning \(text(settings.sheetLightning, bank != nil, "now and then"))"
    }

    var sights: [SceneSight] {
        let eye = stage.eye
        func far(_ name: String, _ direction: SIMD3<Float>) -> SceneSight { SceneSight(name: name, place: eye + direction * 1000, away: 0) }
        var list = lenses.filter { lensWanted.contains($0.cloud.id) }.map { SceneSight(name: "lenscloud", place: $0.cloud.place, away: 0) }
        if !ripples.isEmpty { list.append(far("nightclouds", nightSight)) }
        if shadow != nil { list.append(far("earthshadow", shadowSight)) }
        if let satelliteSight { list.append(far("satellite", satelliteSight)) }
        if glows.count == 2 { list.append(far("sheetlightning", stormSight)) }
        return list
    }
}

/// The switches of the group on the Playground screen.
struct SkyGroupToggles: View {
    @Binding var settings: SkyGroup.Settings
    var body: some View {
        Group {
            Toggle("Night-shining clouds in summer", isOn: $settings.nightClouds)
            Toggle("Shadow of the earth at dusk and dawn", isOn: $settings.earthShadow)
            Toggle("Lens clouds over high mountains", isOn: $settings.lensClouds)
            Toggle("Satellites", isOn: $settings.satellites)
            Toggle("Sheet lightning far away", isOn: $settings.sheetLightning)
        }
    }
}
