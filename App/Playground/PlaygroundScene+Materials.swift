// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: materials with haze, shadows, the sky in them, leaves and wind.
extension PlaygroundScene {
    // MARK: Soft shadows

    /// Whether the soft shadows are used, from the switch, the weather and the hour. Without the detail materials, which read them, the old shadow maps stay.
    func prepareSoftShadows(_ environment: LiveEnvironment) {
        let settings = model.settings
        softShadows = settings.render.contains(.softshadows) && shadowShare > 0 && settings.groundDetail && settings.roadDetail && settings.treeDetail
        guard softShadows else { return softMap = nil }
        if softMap == nil { softMap = SoftShadowMap() }
        guard let softMap, softMap.problem == nil, softProblem == nil else { return softShadows = false }
        softMap.reset(sun: environment.sunDirection)
        if !hasSunlitGraph() { sunlitMissed = true }
    }

    /// The material of the houses with soft shadows is loaded once, before the scene is built for them.
    func hasSunlitGraph() -> Bool {
        guard sunlitGraph == nil, softProblem == nil else { return true }
        guard !sunlitLoading else { return false }
        sunlitLoading = true
        Task {
            do { sunlitGraph = try await ShaderGraphMaterial(named: SunlitGraph.materialPath, from: Data(SunlitGraph.usda().utf8)) } catch { softProblem = String(describing: error) }
            sunlitLoading = false
            // (A scene that could not wait has houses without soft shadows.)
            if sunlitMissed { rebuildAll() }
            sunlitMissed = false
        }
        return false
    }

    /// Streets that are built before their material is there would keep a plain one, on which no soft shadow falls (not for long: it may never come).
    var waitsForRoads: Bool { softShadows && roadLoadingSince.map { Date().timeIntervalSince($0) < 4 } ?? false }

    func setSoftShadows(on material: inout ShaderGraphMaterial) throws {
        guard softShadows, let softMap, let environment else { return }
        let frame = ShadowRules.Frame(sun: environment.sunDirection)
        func set(_ input: ShadowRules.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        try set(.softMap, .textureResource(softMap.texture))
        try set(.softAcross, .simd3Float(frame.across))
        try set(.softAlong, .simd3Float(frame.along))
        try set(.softSun, .simd3Float(frame.sun))
        try set(.softSpread, .float(ShadowRules.spread(sky: environment.sky)))
        try set(.softWind, .float(model.settings.weather.grassSway))
        try set(.softDepth, .float(surfacesLit ? shadowShare : 1))
    }

    /// A lit material with a glow of its own that shows the soft shadows; `nil` without them.
    func sunlitMaterial(base: TextureResource, light: Float, glow: TextureResource, glowLight: Float) -> (any Material)? {
        guard softShadows, !surfacesLit, var material = sunlitGraph else { return nil }
        func set(_ input: SunlitGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        do {
            try set(.base, .textureResource(base))
            try set(.light, .float(light))
            try set(.glow, .textureResource(glow))
            try set(.glowLight, .float(glowLight))
            try setSoftShadows(on: &material)
            return material
        } catch {
            softProblem = String(describing: error)
            return nil
        }
    }

    /// Something that stands still throws a soft shadow and leaves the shadow maps of RealityKit.
    func castSoftly(_ entity: Entity, _ mesh: MeshData, isRigid: Bool = true) {
        guard softShadows, let softMap else { return }
        entity.components.set(DynamicLightShadowComponent(castsShadow: false))
        softMap.add(mesh, owner: entity, isRigid: isRigid)
    }

    /// Prepares the entity of a ground surface for the sun with shadows: it takes light from the sun only and casts no shadow itself
    /// (the shadows of the mountains are in the ground texture).
    func receiveShadows(_ entity: ModelEntity) {
        guard shadowShare > 0 else { return }
        entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: noEnvironment))
        entity.components.set(DynamicLightShadowComponent(castsShadow: false))
    }

    /// Colour tables for the distance bands of fog. Without fog every band uses the normal material.
    func buildHazeMaterials(_ environment: LiveEnvironment, base: UnlitMaterial) {
        hazeAmounts = environment.sky.objectHazeAmounts()
        hazeColour = SkyBaker.horizonColor(sunElevation: environment.sunElevation, sky: environment.sky)
        roadMaterials = [:]
        wallMaterials = [:]
        hazeObjectMaterials = []
        plantMaterials = [:]
        guard environment.sky.hasObjectHaze else { return }
        let palette = colourTable(environment)
        for amount in hazeAmounts {
            guard let texture = try? makeTexture(rgba: HazeTint.apply(rgba: palette, colour: hazeColour, amount: amount),
                                                 width: ObjectPalette.count, height: ObjectPalette.shadeRows, mipmaps: false) else {
                hazeObjectMaterials.append(base)
                continue
            }
            var material = base
            material.color = .init(tint: .white, texture: .init(texture))
            hazeObjectMaterials.append(material)
        }
    }

    /// Loads the mirror material; what is drawn already is built again with it.
    func loadMirror() {
        guard mirror == nil, !mirrorLoading, mirrorProblem == nil else { return }
        mirrorLoading = true
        Task {
            do { mirror = try await ShaderGraphMaterial(named: ReflectionGraph.materialPath, from: Data(ReflectionGraph.usda().utf8)) } catch {
                mirrorProblem = String(describing: error)
            }
            mirrorLoading = false
            if mirror != nil, hasMirror { rebuildAll() }
        }
    }

    /// The mirror material over a texture for a fog band; `nil` when it is switched off or cannot be used.
    private func mirrorMaterial(_ look: ReflectionGraph.Look, base: TextureResource, light: Float, band: Int) -> (any Material)? {
        guard hasMirror, var material = mirror, let mirrorSky, let environment else { return nil }
        let isFeature = model.settings.render.contains(.mirror), isWater = look == .water
        // (Ice does not mirror like water.)
        if isFeature, isWater, !WaterMirror.isOpen(season: environment.season) { return nil }
        let ripple = isFeature && isWater ? WaterMirror.ripple(cloudCover: environment.sky.cloudCover, precipitation: model.settings.weather.precipitation, isStorm: model.settings.weather.hasLightning) : look.ripple
        let fogged = environment.sky.hasObjectHaze && band < hazeAmounts.count
        func set(_ input: ReflectionGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        do {
            try set(.base, .textureResource(base))
            try set(.sky, .textureResource(mirrorSky.sky))
            try set(.clouds, .textureResource(mirrorSky.clouds ?? mirrorSky.sky))
            try set(.cloudShare, .float(mirrorSky.clouds == nil ? 0 : 1))
            try set(.cloudTurn, .float(Float(cloudAngle / (2 * .pi))))
            try set(.tint, .float(look.tint * light))
            try set(.strength, .float(look.strength))
            try set(.ripple, .float(ripple))
            try set(.land, .textureResource(mirrorSky.sky))          // (until there is one)
            try set(.rippleScale, .float(look.rippleScale))
            try set(.puddles, .float(look.puddles))
            try set(.haze, .float(fogged ? hazeAmounts[band] : 0))
            try set(.hazeColour, .color(CGColor(srgbRed: CGFloat(hazeColour.x), green: CGFloat(hazeColour.y), blue: CGFloat(hazeColour.z), alpha: 1)))
        } catch {
            mirrorProblem = String(describing: error)
            return nil
        }
        return material
    }

    /// The land on its head in the nearest lake. Not on ice, and not in thick fog, where there is no land to be seen.
    func updateMirror(dt: Double) {
        guard model.settings.render.contains(.mirror), mirror != nil, mirrorProblem == nil, isShown, let environment, let skyNormalMaterial,
              WaterMirror.isOpen(season: environment.season), environment.sky.fog < 0.6 else {
            landMirror = nil
            return
        }
        if landMirror == nil, !landMirrorMaking {
            landMirrorMaking = true
            Task {
                do {
                    landMirror = try MirrorRender()
                    landMirror?.onWork = { [weak self] in self?.workDone.append(("land in the water", $0)) }
                } catch { mirrorProblem = String(describing: error) }
                landMirrorMaking = false
            }
        }
        let clouds = cloudSky.isEnabled ? cloudNormalMaterial : nil
        landMirror?.step(.init(camera: camera, fieldOfView: camera.camera.fieldOfViewInDegrees, lakes: { [self] in ringLakes.keys.sorted().flatMap { ringLakes[$0] ?? [] } },
                               ground: terrainRoot, scenery: sceneryRoot,
                               left: { [self] in Set((Array(waterEntities.values) + Array(streamEntities.values)).map { ObjectIdentifier($0) } + grassPieces.values.compactMap(\.entity).map { ObjectIdentifier($0) }) },
                               skies: [(sky, skyNormalMaterial)] + (clouds.map { [(cloudSky, $0)] } ?? []), sun: shadowShare > 0 ? sun : nil, skyLight: surfacesLit ? skyLight : nil, water: Array(waterEntities.values)), dt: dt)
    }

    /// Water for a fog band: with the sky in it, or the plain colour of the table.
    func waterMaterial(band: Int) -> (any Material)? {
        if let cached = waterMaterials[band] {
            // (The newest picture of the land: a lake that changes its band would show none for a moment.)
            guard let landMirror, var material = cached as? ShaderGraphMaterial else { return cached }
            landMirror.put(on: &material)
            return material
        }
        let plain = environment?.sky.hasObjectHaze == true && band < hazeObjectMaterials.count ? hazeObjectMaterials[band] : objectMaterial
        let material = mirrorColours.flatMap { mirrorMaterial(.water, base: $0, light: 1, band: band) } ?? plain
        waterMaterials[band] = material
        return material
    }

    /// Running water for a fog band; with the reflections on, the sky in its streaks (they stand still then, the ripples of the mirror move).
    func streamMaterial(band: Int, prepared: TextureResource? = nil) -> (any Material)? {
        guard let environment else { return nil }
        let isFogged = environment.sky.hasObjectHaze && band < hazeAmounts.count, key = isFogged ? band : 0
        if let cached = streamMaterials[key] { return cached }
        let light = SunLight.unlitFactor(elevation: environment.sunElevation)
        var material: (any Material)?
        if hasMirror, let plain = prepared ?? texture(streamPicture(band: band, isPlain: true)) { material = mirrorMaterial(.water, base: plain, light: SunLight.linear(light), band: key) }
        if material == nil, let texture = (hasMirror ? nil : prepared) ?? texture(streamPicture(band: band, isPlain: false)) {
            material = groundMaterial(tint: light, texture: .init(texture))
        }
        streamMaterials[key] = material
        return material
    }

    /// `isPlain`: without the fog (the material that mirrors has its own).
    private func streamPicture(band: Int, isPlain: Bool) -> Picture {
        let season = environment?.season ?? .summer, colour = hazeColour
        let amount = !isPlain && environment?.sky.hasObjectHaze == true && band < hazeAmounts.count ? hazeAmounts[band] : 0
        return Picture(width: StreamTexture.width, height: StreamTexture.height) { HazeTint.apply(rgba: StreamTexture.bake(season: season), colour: colour, amount: amount) }
    }

    /// A picture that can be worked out on any thread.
    struct Picture: Sendable {
        var width: Int, height: Int, alpha = false
        var bake: @Sendable () -> [UInt8]
    }

    func texture(_ picture: Picture) -> TextureResource? {
        try? makeTexture(rgba: picture.bake(), width: picture.width, height: picture.height, mipmaps: true, alpha: picture.alpha)
    }

    /// Makes the materials of streets, walls and streams that a job is about to need, one after the other: their pictures on another thread. On the spot they
    /// took up to 12 ms each. (What is still missing then is made there.)
    func prepare(roads: Set<RoadLook> = [], walls: [Int] = [], streams: Bool = false, priority: TaskPriority = .utility) async {
        let isFogged = environment?.sky.hasObjectHaze == true && !hazeAmounts.isEmpty
        func load(_ picture: Picture) async -> TextureResource? {
            let serial = lookSerial, pixels = await Task.detached(priority: priority, operation: picture.bake).value
            let made = try? await loadTexture(rgba: pixels, width: picture.width, height: picture.height, mipmaps: true, alpha: picture.alpha)
            return serial == lookSerial ? made : nil
        }
        // (In fog each distance has its own.)
        for band in isFogged ? Array(hazeAmounts.indices) : [0] {
            for look in roads where roadMaterials[RoadKey(look: look, band: band)] == nil {
                if let made = await load(roadPicture(look, band: band, isPlain: roadIsWetMirror(look))) { _ = roadMaterial(look, band: band, prepared: made) }
            }
            for index in walls where wallMaterials[band * 100 + index] == nil {
                if let made = await load(wallPicture(index, band: band)) { _ = wallMaterial(index, band: band, prepared: made) }
            }
            if streams, streamMaterials[band] == nil, let made = await load(streamPicture(band: band, isPlain: hasMirror)) { _ = streamMaterial(band: band, prepared: made) }
        }
    }

    /// The relief that a wall colour shows (not under the snow of a roof).
    func relief(ofWall index: Int) -> WallRelief.Baked? {
        index != GreeneryTexture.wallIndex && model.settings.render.contains(.normals) && !(WallPattern.pattern(forPalette: index).isRoof && environment?.season == .winter) ? wallRelief : nil
    }

    private func wallPicture(_ index: Int, band: Int) -> Picture {
        // With a relief: its normals where the sun and the sky light the walls, else colours with the light from above in them.
        let relief = relief(ofWall: index), coloured = (surfacesLit ? relief?.colours : relief?.shaded)?[index], season = environment?.season ?? .summer
        let size = coloured == nil ? WallTexture.size(palette: index) : WallRelief.colourSize, snow = SettlingSnow.share(palette: index) * SettlingSnow.amount(step: snowStep)
        let colour = hazeColour, amount = environment?.sky.hasObjectHaze == true && band < hazeAmounts.count ? hazeAmounts[band] : 0
        if index == GreeneryTexture.wallIndex {
            let settled = SettlingSnow.amount(step: snowStep)
            return Picture(width: GreeneryTexture.width, height: GreeneryTexture.height) { HazeTint.apply(rgba: GreeneryTexture.bake(season: season, snow: settled), colour: colour, amount: amount) }
        }
        // (Roofs have snow in winter, walls look the same all year.)
        return Picture(width: size, height: size) {
            let pixels = HazeTint.apply(rgba: coloured ?? WallTexture.bake(palette: index, size: size, season: season), colour: SettlingSnow.colour(light: 1), amount: snow)
            return HazeTint.apply(rgba: pixels, colour: colour, amount: amount)
        }
    }

    /// Lets the rivers and streams run (not in winter: they are frozen).
    func updateStreams(dt: Double) {
        guard !streamEntities.isEmpty, let environment, environment.season != .winter, isShown else { return }
        streamClock += dt
        let flow = MaterialParameterTypes.TextureCoordinateTransform(offset: SIMD2(0, StreamTexture.offset(seconds: streamClock)))
        for entity in streamEntities.values {
            guard let material = entity.model?.materials.first else { continue }
            if var plain = material as? UnlitMaterial {
                plain.textureCoordinateTransform = flow
                entity.model?.materials = [plain]
            } else if var lit = material as? PhysicallyBasedMaterial {
                lit.textureCoordinateTransform = flow
                entity.model?.materials = [lit]
            }
        }
    }

    /// The material of the ride's way for a fog band. Paths have ragged edges: the transparent part of the texture is cut out (no blending, so
    /// that nothing has to be sorted).
    func roadMaterial(_ look: RoadLook, band: Int, prepared: TextureResource? = nil) -> (any Material)? {
        guard let environment else { return nil }
        let fogged = environment.sky.hasObjectHaze && !hazeAmounts.isEmpty
        let key = RoadKey(look: look, band: fogged ? min(band, hazeAmounts.count - 1) : 0)
        if let cached = roadMaterials[key] { return cached }
        let isMirror = roadIsWetMirror(look)
        if isMirror, let texture = prepared ?? texture(roadPicture(look, band: key.band, isPlain: true)),
           let material = mirrorMaterial(.wetRoad, base: texture, light: SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation)), band: key.band) {
            roadMaterials[key] = material
            return material
        }
        let ragged = look.surface.isNatural
        guard let texture = (isMirror ? nil : prepared) ?? texture(roadPicture(look, band: key.band, isPlain: false)) else { return nil }
        if let detailed = detailedRoad(look, texture, band: key.band) {
            roadMaterials[key] = detailed
            return detailed
        }
        var material = groundMaterial(tint: SunLight.unlitFactor(elevation: environment.sunElevation), texture: .init(texture))
        if ragged, var plain = material as? UnlitMaterial {
            plain.blending = .transparent(opacity: .init(floatLiteral: 1))          // (the alpha comes with the colour)
            plain.opacityThreshold = 0.5
            material = plain
        } else if ragged, var lit = material as? PhysicallyBasedMaterial {
            lit.blending = .transparent(opacity: .init(floatLiteral: 1))          // (the alpha comes with the colour)
            lit.opacityThreshold = 0.5
            material = lit
        }
        roadMaterials[key] = material
        return material
    }

    /// A wet road that mirrors the sky by a material of its own.
    private func roadIsWetMirror(_ look: RoadLook) -> Bool {
        model.settings.weather.precipitation == .rain && !look.surface.isNatural && !(roadMirrors && model.settings.roadDetail)
    }

    /// `isPlain`: without the fog (the material that mirrors has its own).
    private func roadPicture(_ look: RoadLook, band: Int, isPlain: Bool) -> Picture {
        // Wet in rain, whitened in snowfall.
        let precipitation = model.settings.weather.precipitation, season = environment?.season ?? .summer, colour = hazeColour
        var wet = precipitation.roadTint
        if snowSettles { wet.amount = SettlingSnow.road(amount: SettlingSnow.amount(step: snowStep)) }
        let amount = !isPlain && environment?.sky.hasObjectHaze == true && band < hazeAmounts.count ? hazeAmounts[band] : 0
        let isFine = look.surface == .asphalt && model.settings.roadDetail
        let width = look.isStreets ? StreetTexture.width : (isFine ? 512 : 128), height = look.isStreets ? StreetTexture.height : (look.surface.isPath || isFine ? 512 : 256)
        return Picture(width: width, height: height, alpha: !isPlain && look.surface.isNatural) { [wet] in
            let pixels = look.isStreets ? StreetTexture.pixels
                : RoadTextureBaker.bake(surface: look.surface, width: width, height: height, snowy: look.snowy, season: season, wet: precipitation == .rain)
            return HazeTint.apply(rgba: HazeTint.apply(rgba: pixels, colour: wet.colour, amount: wet.amount), colour: colour, amount: amount)
        }
    }

    /// The material of a textured wall colour for a fog band (made on demand: the texture is baked on the CPU, tinted by the fog like the road).
    func wallMaterial(_ index: Int, band: Int, prepared: TextureResource? = nil) -> (any Material)? {
        guard let environment else { return nil }
        let fogged = environment.sky.hasObjectHaze && !hazeAmounts.isEmpty
        let band = fogged ? min(band, hazeAmounts.count - 1) : 0
        let key = band * 100 + index
        if let cached = wallMaterials[key] { return cached }
        guard let texture = prepared ?? texture(wallPicture(index, band: band)) else { return nil }
        let pattern = WallPattern.pattern(forPalette: index), hasRelief = relief(ofWall: index) != nil
        let light = SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation))
        var material = sunlitMaterial(base: texture, light: light, glow: texture, glowLight: light * (1 - shadowShare))
            ?? groundMaterial(tint: SunLight.unlitFactor(elevation: environment.sunElevation), texture: .init(texture), lit: surfacesLit)
        if surfacesLit, var lit = material as? PhysicallyBasedMaterial {
            if finish.contains(.roughness) {
                let values = index == GreeneryTexture.wallIndex ? .dull : MaterialTable.wall(pattern, snowy: environment.season == .winter)
                lit.roughness = .init(floatLiteral: values.roughness)
                lit.metallic = .init(floatLiteral: values.metalness)
                lit.specular = .init(floatLiteral: values.specular)
            }
            if hasRelief, let map = wallReliefMaps[pattern] { lit.normal = .init(texture: .init(map)) }
            material = lit
        }
        wallMaterials[key] = material
        return material
    }

    func registerHaze(_ entity: ModelEntity, kind: HazeKind) {
        if roadLoadingSince != nil, case .road(let look) = kind { plainRoads.append((entity, look)) }
        if shadowShare > 0 {
            var takesSky = surfacesLit
            if case .road = kind { takesSky = false }
            entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: takesSky ? skyLight : noEnvironment))
        }
        guard environment?.sky.hasObjectHaze == true else { return }
        var target = HazeTarget(entity: entity, kind: kind)
        applyHaze(&target)
        hazeTargets[ObjectIdentifier(entity)] = target
    }

    /// Horizontal distance from the rider to the nearest point of an entity's bounds.
    func distanceToRider(_ entity: ModelEntity) -> Double {
        let bounds = entity.visualBounds(relativeTo: sceneryRoot)
        let p = rider.position(relativeTo: sceneryRoot)
        let dx = max(bounds.min.x - p.x, 0, p.x - bounds.max.x)
        let dz = max(bounds.min.z - p.z, 0, p.z - bounds.max.z)
        return Double((dx * dx + dz * dz).squareRoot())
    }

    func applyHaze(_ target: inout HazeTarget) {
        let band = SkyConditions.hazeBand(distance: distanceToRider(target.entity))
        guard band != target.band else { return }
        target.band = band
        switch target.kind {
        case .palette:
            if band < hazeObjectMaterials.count { target.entity.model?.materials = [hazeObjectMaterials[band]] }
        case .plants:
            if let material = plantMaterial(band: band) { target.entity.model?.materials = [material] }
        case .water:
            if let material = waterMaterial(band: band) { target.entity.model?.materials = [material] }
        case .stream:
            if let material = streamMaterial(band: band) { target.entity.model?.materials = [material] }
        case .road(let look):
            if let material = roadMaterial(look, band: band) { target.entity.model?.materials = [material] }
        case .wall(let index):
            if let material = wallMaterial(index, band: band) { target.entity.model?.materials = [material] }
        }
    }

    /// Moves scenery that the rider has come closer to (or left behind) into the matching fog band.
    func updateHaze() {
        guard environment?.sky.hasObjectHaze == true else {
            hazeTargets = [:]
            return
        }
        for key in Array(hazeTargets.keys) {
            guard var target = hazeTargets[key] else { continue }
            if target.entity.parent == nil { hazeTargets[key] = nil; continue }
            applyHaze(&target)
            hazeTargets[key] = target
        }
    }

    // MARK: Leaves and wind

    func loadPlantMaterials() {
        guard plantGraphs == nil, plantLoadingSince == nil, plantProblem == nil else { return }
        plantLoadingSince = Date()
        let soft = softShadows
        Task {
            do {
                let pixels = await Task.detached { PlantDetail.pattern() }.value
                let unlit = try await ShaderGraphMaterial(named: PlantGraph.materialPath, from: Data(PlantGraph.usda().utf8))
                let lit = try await ShaderGraphMaterial(named: PlantGraph.materialPath, from: Data(PlantGraph.usda(lit: true, soft: soft).utf8))
                plantTextures = (try makeTexture(rgba: PlantDetail.kinds(), width: ObjectPalette.count, height: 1, mipmaps: false, isData: true),
                                 try makeTexture(rgba: pixels, width: PlantDetail.size, height: PlantDetail.size, mipmaps: true, isData: true))
                guard soft == softShadows else { plantLoadingSince = nil; return loadPlantMaterials() }
                plantGraphs = (unlit, lit)
            } catch { plantProblem = String(describing: error) }
            plantLoadingSince = nil
        }
    }

    /// The material of the plants for a fog band (-1: without fog); `nil` when it is switched off, not there yet or cannot be used.
    func plantMaterial(band: Int) -> (any Material)? {
        guard model.settings.treeDetail, let plantGraphs, let plantTextures, plantProblem == nil, let environment else { return nil }
        let fogged = band >= 0 && band < hazeAmounts.count && environment.sky.hasObjectHaze, key = fogged ? band : -1
        if let cached = plantMaterials[key] { return cached }
        let isLit = shadowShare > 0 && !fogged
        var material = isLit ? plantGraphs.lit : plantGraphs.unlit
        let table = colourTable(environment)
        func set(_ input: PlantGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        func row(_ pixels: [UInt8]) throws -> MaterialParameters.Value {
            .textureResource(try makeTexture(rgba: Array(pixels.prefix(ObjectPalette.count * 4)), width: ObjectPalette.count, height: 1, mipmaps: false))
        }
        do {
            if isLit {
                // (The second row of both tables: things that the sun lights.)
                let tables = ObjectPalette.shadowTable(table, share: surfacesLit ? 1 : shadowShare), second = ObjectPalette.count * 4
                try set(.colours, row(Array(tables.sunlit.dropFirst(second))))
                try set(.glow, row(Array(tables.glow.dropFirst(second))))
            } else {
                try set(.colours, row(fogged ? HazeTint.apply(rgba: table, colour: hazeColour, amount: hazeAmounts[band]) : table))
            }
            try set(.kinds, .textureResource(plantTextures.kinds))
            try set(.pattern, .textureResource(plantTextures.pattern))
            try set(.strength, .float(fogged ? 1 - hazeAmounts[band] : 1))
            try set(.wind, .float(model.settings.weather.grassSway))
            try setCloudShade(on: &material)
            if isLit { try setSoftShadows(on: &material) }
        } catch {
            plantProblem = String(describing: error)
            return nil
        }
        plantMaterials[key] = material
        return material
    }
}
