// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: ground and road from close by, settled snow, grass.
extension PlaygroundScene {
    // MARK: The road from close by

    func loadRoadMaterials() {
        guard roadGraphs == nil, roadLoadingSince == nil, roadProblem == nil else { return }
        roadLoadingSince = Date()
        let finish = finish, mirrors = roadMirrors, soft = softShadows
        Task {
            do {
                let wantsRelief = finish.contains(.relief) && roadRelief == nil
                let (pixels, relief) = await Task.detached { SurfaceRelief.road(relief: wantsRelief) }.value
                if let relief { roadRelief = try await reliefTextures(relief) }
                let unlit = try await ShaderGraphMaterial(named: RoadGraph.materialPath, from: Data(RoadGraph.usda(finish: finish, mirrors: mirrors).utf8))
                let lit = try await ShaderGraphMaterial(named: RoadGraph.materialPath, from: Data(RoadGraph.usda(lit: true, finish: finish, mirrors: mirrors, soft: soft).utf8))
                let ragged = try? await ShaderGraphMaterial(named: RoadGraph.materialPath, from: Data(RoadGraph.usda(lit: soft, ragged: true, finish: finish, soft: soft).utf8))
                // (Another finish was chosen meanwhile.)
                guard finish == self.finish, mirrors == roadMirrors, soft == softShadows else { roadLoadingSince = nil; return loadRoadMaterials() }
                raggedRoad = ragged
                roadPattern = try await loadTexture(rgba: pixels, width: RoadDetail.size, height: RoadDetail.size, mipmaps: true, isData: true)
                roadGraphs = (unlit, lit)
                roadMaterials = [:]
                await prepare(roads: Set(plainRoads.filter { $0.0.parent != nil }.map { $0.1 }))
                for (entity, look) in plainRoads where entity.parent != nil {
                    if let material = roadMaterial(look, band: max(hazeTargets[ObjectIdentifier(entity)]?.band ?? 0, 0)) { entity.model?.materials = [material] }
                }
            } catch { roadProblem = String(describing: error) }
            plainRoads = []
            roadLoadingSince = nil
        }
    }

    /// The material of a road with chippings, cracks and rings of the rain over its picture; `nil` when it is switched off, not there yet or does not suit.
    func detailedRoad(_ look: RoadLook, _ texture: TextureResource, band: Int) -> (any Material)? {
        let surface = look.surface
        guard model.settings.roadDetail, let roadGraphs, let roadPattern, roadProblem == nil, let environment else { return nil }
        // (Natural paths have no chippings and no cracks; they need the graph only for the shadows of clouds, the light in trodden snow, the mud and the shine.)
        let suits = RoadDetail.suits(surface)
        guard suits || softShadows || ((cloudShadeAmount > 0 || finish.contains(.noise) || finish.contains(.roughness) || (look.snowy && finish.contains(.snowGlow))) && shadowShare == 0) else { return nil }
        guard var material = !suits ? raggedRoad : shadowShare > 0 ? roadGraphs.lit : roadGraphs.unlit else { return nil }
        let clear = environment.sky.hasObjectHaze && band < hazeAmounts.count ? 1 - hazeAmounts[band] : 1, shares = suits ? RoadDetail.shares(surface, snowy: look.snowy) * clear : .zero
        func set(_ input: RoadGraph.Input, _ value: Float) throws { try material.setParameter(name: input.rawValue, value: .float(value)) }
        do {
            try material.setParameter(name: RoadGraph.Input.base.rawValue, value: .textureResource(texture))
            try material.setParameter(name: RoadGraph.Input.pattern.rawValue, value: .textureResource(roadPattern))
            try set(.light, SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation)))
            try set(.chips, shares.x)
            try set(.cracks, shares.y)
            try set(.stones, shares.z)
            try set(.rain, suits && model.settings.weather.precipitation == .rain ? 1 : 0)
            if shadowShare > 0 { try set(.glow, 1 - shadowShare) }
            try setFinish(on: &material, kind: surface.finishCode, snowy: look.snowy)
            try setRoughness(on: &material, look: look, clear: clear)
            try setCloudShade(on: &material)
            if roadMirrors, suits { try setWetSky(on: &material) }
            try setSoftShadows(on: &material)
            return material
        } catch {
            roadProblem = String(describing: error)
            return nil
        }
    }

    /// The pictures of the sky for a wet road with its details.
    private func setWetSky(on material: inout ShaderGraphMaterial) throws {
        guard let mirrorSky else { return }
        func set(_ input: ReflectionGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: ReflectionGraph.wetRoadPrefix + input.rawValue, value: value) }
        try set(.sky, .textureResource(mirrorSky.sky))
        try set(.clouds, .textureResource(mirrorSky.clouds ?? mirrorSky.sky))
        try set(.cloudShare, .float(mirrorSky.clouds == nil ? 0 : 1))
        try set(.cloudTurn, .float(Float(cloudAngle / (2 * .pi))))
    }

    // MARK: The ground from close by

    func loadGroundMaterials() {
        guard groundMaterials == nil, !groundLoading, groundProblem == nil else { return }
        groundLoading = true
        let finish = finish, soft = softShadows
        Task {
            do {
                let wantsRelief = finish.contains(.relief) && groundRelief == nil
                let (pixels, relief) = await Task.detached { SurfaceRelief.ground(relief: wantsRelief) }.value
                if let relief { groundRelief = try await reliefTextures(relief) }
                let unlit = try await ShaderGraphMaterial(named: GroundGraph.materialPath, from: Data(GroundGraph.usda(finish: finish).utf8))
                let lit = try await ShaderGraphMaterial(named: GroundGraph.materialPath, from: Data(GroundGraph.usda(lit: true, finish: finish, soft: soft).utf8))
                guard finish == self.finish, soft == softShadows else { groundLoading = false; return loadGroundMaterials() }
                groundPattern = try makeTexture(rgba: pixels, width: GroundDetail.size, height: GroundDetail.size, mipmaps: true, isData: true)
                groundMaterials = (unlit, lit)
                for (id, entity) in terrainEntities { if let material = detailedGround(id) { entity.model?.materials = [material] } }
            } catch { groundProblem = String(describing: error) }
            groundLoading = false
        }
    }

    /// The material of a fine tile with grain, stones and rock layers; `nil` when it is switched off, not there yet or cannot be used.
    func detailedGround(_ id: TileID) -> (any Material)? {
        guard model.settings.groundDetail, let groundMaterials, let groundPattern, let textures = groundTextures[id], groundProblem == nil else { return nil }
        var material = shadowShare > 0 ? groundMaterials.lit : groundMaterials.unlit
        let centre = TileMath.coordinate(pixelX: Double(id.x * 256 + 128), pixelY: Double(id.y * 256 + 128), zoom: id.zoom)
        let repeats = GroundDetail.repeats(tileMeters: 256 * TileMath.metersPerPixel(latitude: centre.latitude, zoom: id.zoom))
        func set(_ input: GroundGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        do {
            try set(.base, .textureResource(textures.base))
            try set(.mask, .textureResource(textures.mask))
            try set(.pattern, .textureResource(groundPattern))
            try set(.flatRepeats, .float(repeats.flat))
            try set(.faceRepeats, .float(repeats.face))
            try set(.strength, .float(1))
            if shadowShare > 0 { try set(.glow, .float(1 - shadowShare)) }
            try setFinish(on: &material, kind: 0)
            try setRoughness(on: &material, look: nil)
            if let sky = environment?.sky, let ring = Self.rings[id.zoom] {
                try set(.fog, .float(sky.hasObjectHaze ? Float(sky.fog) : 0))
                try set(.fogLength, .float(Float(sky.hazeLength)))
                try set(.fogBaked, .float(min(sky.haze(base: ring.haze), 0.9)))
                try set(.fogColour, .simd3Float(hazeColour))
            }
            try setSnow(on: &material)
            try setCloudShade(on: &material)
            if shadowShare > 0 { try setSoftShadows(on: &material) }
            return material
        } catch {
            groundProblem = String(describing: error)
            return nil
        }
    }

    // MARK: Snow that settles

    /// Only with the material of the ground that can show it; in winter there is snow already.
    var snowSettles: Bool {
        guard let environment else { return false }
        return model.settings.settlingSnow && model.settings.groundDetail && groundMaterials != nil && groundProblem == nil
            && model.settings.weather.precipitation == .snow && environment.season != .winter && environment.sky.hasObjectHaze
    }

    private func setSnow(on material: inout ShaderGraphMaterial, linear: Bool = false) throws {
        guard snowStep > 0, let environment else { return }
        let colour = SettlingSnow.colour(light: SunLight.unlitFactor(elevation: environment.sunElevation))
        if linear {
            try material.setParameter(name: GrassGraph.snowInput, value: .float(SettlingSnow.amount(step: snowStep)))
            try material.setParameter(name: GrassGraph.snowColourInput, value: .color(CGColor(srgbRed: CGFloat(colour.x), green: CGFloat(colour.y), blue: CGFloat(colour.z), alpha: 1)))
        } else {
            try material.setParameter(name: GroundGraph.Input.snow.rawValue, value: .float(SettlingSnow.amount(step: snowStep)))
            try material.setParameter(name: GroundGraph.Input.snowColour.rawValue, value: .simd3Float(colour))
        }
    }

    /// A coarse tile with snow on it (the material of the fine ones without its detail) or with shadows of clouds; `nil` when it has neither.
    func coarseGround(_ id: TileID) -> (any Material)? {
        if snowStep == 0, cloudShadeAmount > 0, var far = farGraph, farProblem == nil, let picture = coarseMaterials[id]?.color.texture?.resource {
            do {
                try far.setParameter(name: FarGroundGraph.Input.base.rawValue, value: .textureResource(picture))
                try setCloudShade(on: &far)
                return far
            } catch { farProblem = String(describing: error) }
        }
        guard snowStep > 0, let groundMaterials, let groundPattern, let picture = coarseMaterials[id]?.color.texture?.resource else { return nil }
        if plainMask == nil { plainMask = try? makeTexture(rgba: [128, 0, 0, 255], width: 1, height: 1, mipmaps: false, isData: true) }
        guard let plainMask else { return nil }
        var material = groundMaterials.unlit
        do {
            try material.setParameter(name: GroundGraph.Input.base.rawValue, value: .textureResource(picture))
            try material.setParameter(name: GroundGraph.Input.mask.rawValue, value: .textureResource(plainMask))
            try material.setParameter(name: GroundGraph.Input.pattern.rawValue, value: .textureResource(groundPattern))
            try material.setParameter(name: GroundGraph.Input.strength.rawValue, value: .float(0))
            if let sky = environment?.sky, let ring = Self.rings[id.zoom] {
                // (The fog of the picture is under the snow now, so the snow needs its own.)
                try material.setParameter(name: GroundGraph.Input.fog.rawValue, value: .float(Float(sky.fog)))
                try material.setParameter(name: GroundGraph.Input.fogLength.rawValue, value: .float(Float(sky.hazeLength)))
                try material.setParameter(name: GroundGraph.Input.fogBaked.rawValue, value: .float(min(sky.haze(base: ring.haze), 0.9)))
                try material.setParameter(name: GroundGraph.Input.fogColour.rawValue, value: .simd3Float(hazeColour))
            }
            try setSnow(on: &material)
            try setCloudShade(on: &material)
            return material
        } catch { return nil }
    }

    /// The next step of the snow. Everything that is drawn gets its new material bit by bit, some of it in each frame.
    func updateSnow(dt: Double) {
        guard isShown, snowSettles else { return }
        snowClock += dt
        let step = SettlingSnow.step(seconds: snowClock)
        guard step > snowStep, let environment, let base = objectMaterial as? UnlitMaterial else { return }
        snowStep = step
        let started = generation
        enqueue("snow") { [self] in if started == generation { buildHazeMaterials(environment, base: base) } }
        for id in Array(terrainEntities.keys) {
            enqueue("snow") { [self] in
                guard started == generation, let entity = terrainEntities[id], entity.model != nil, let material = id.zoom == 14 ? detailedGround(id) : coarseGround(id) else { return }
                entity.model?.materials = [material]
            }
        }
        for key in Array(hazeTargets.keys) {
            enqueue("snow") { [self] in
                guard started == generation, var target = hazeTargets[key], target.entity.parent != nil else { return }
                target.band = -1
                applyHaze(&target)
                hazeTargets[key] = target
            }
        }
        for k in Array(grassPieces.keys) {
            enqueue("snow") { [self] in
                guard started == generation, let entity = grassPieces[k]?.entity, var material = entity.model?.materials.first as? ShaderGraphMaterial else { return }
                try? setSnow(on: &material, linear: true)
                entity.model?.materials = [material]
            }
        }
    }

    // MARK: Grass beside the way

    private func loadGrassMaterials() {
        guard grassMaterials == nil, !grassLoading, grassProblem == nil else { return }
        grassLoading = true
        let soft = softShadows
        Task {
            do {
                var unlit = try await ShaderGraphMaterial(named: GrassGraph.materialPath, from: Data(GrassGraph.usda().utf8))
                var lit = try await ShaderGraphMaterial(named: GrassGraph.materialPath, from: Data(GrassGraph.usda(lit: true, soft: soft).utf8))
                unlit.faceCulling = .none
                lit.faceCulling = .none
                guard soft == softShadows else { grassLoading = false; return loadGrassMaterials() }
                grassMaterials = (unlit, lit)
            } catch { grassProblem = String(describing: error) }
            grassLoading = false
        }
    }

    private func grassMaterial(_ texture: TextureResource) -> any Material {
        if let grassMaterials {
            var material = shadowShare > 0 ? grassMaterials.lit : grassMaterials.unlit
            do {
                try material.setParameter(name: GrassGraph.textureInput, value: .textureResource(texture))
                try material.setParameter(name: GrassGraph.windInput, value: .float(model.settings.weather.grassSway))
                if shadowShare > 0 { try material.setParameter(name: GrassGraph.glowInput, value: .float(1 - shadowShare)) }
                try setSnow(on: &material, linear: true)
                try setCloudShade(on: &material)
                if shadowShare > 0 { try setSoftShadows(on: &material) }
                return material
            } catch { grassProblem = String(describing: error) }
        }
        let still = groundMaterial(tint: 1, texture: .init(texture, sampler: Self.edgeSampler))
        if var plain = still as? UnlitMaterial { plain.faceCulling = .none; return plain }
        if var lit = still as? PhysicallyBasedMaterial { lit.faceCulling = .none; return lit }
        return still
    }

    /// Keeps the pieces near the rider, builds one more when one is missing or out of date (the old one stays until the new one is ready).
    func updateGrass() {
        guard model.settings.denseGrass, let route, let frame, let sampler, let environment else { return }
        loadGrassMaterials()
        guard !grassLoading else { return }
        let first = Int(max(0, distance - GrassMesh.behind) / GrassMesh.length)
        let last = Int(min(distance + GrassMesh.ahead, route.totalMeters - 0.01) / GrassMesh.length)
        guard last >= first else { return }
        for (k, piece) in grassPieces where k < first || k > last {
            piece.entity?.removeFromParent()
            grassPieces[k] = nil
        }
        guard !grassBuilding else { return }
        func known(_ k: Int) -> (j: Int, source: Int?, details: OSMData?, land: OSMData?) {
            let middle = (Double(k) + 0.5) * GrassMesh.length, j = OSMDetails.index(atDistance: middle, route: route)
            let source = OSMDetails.source(atDistance: middle, route: route) { osmDetailData[$0] != nil }
            return (j, source, source.flatMap { osmDetailData[$0] }, osmWater[OSMWindows.index(atDistance: middle, route: route)])
        }
        let now = Date(), current = min(max(first, Int(distance / GrassMesh.length)), last)
        let order = Array(current...last) + Array(first..<current)
        func isDue(_ k: Int) -> Bool {
            if let retry = grassRetryAfter[k], retry > now { return false }
            guard let piece = grassPieces[k] else { return true }
            let data = known(k)
            return piece.isStale || piece.source != data.source || piece.hasLand != (data.land != nil)
        }
        guard let k = order.first(where: { grassPieces[$0] == nil && isDue($0) }) ?? order.first(where: isDue) else { return }
        let data = known(k), hasLand = data.land != nil
        var ready: GrassMesh.Obstacles?
        if let made = grassObstacles[data.j], made.source == data.source, made.hasLand == hasLand { ready = made.obstacles }
        grassPieces[k]?.isStale = false
        grassBuilding = true
        let params = SceneryParams(season: environment.season, latitude: environment.latitude, baseHeight: 0, surface: model.settings.surface, seed: 7,
                                   density: model.settings.plantDensity, surfaces: surfaces, isWet: model.settings.weather.precipitation == .rain)
        let pictures = groundPictures, snapshot = sampler, land = landCover, started = generation, serial = courseSerial, way = surfaces, ground = groundSerial
        Task.detached(priority: .utility) {
            let began = Date()
            let obstacles = ready ?? GrassMesh.Obstacles(details: data.details, land: data.land, route: route, surfaces: way)
            let piece = GrassMesh.build(route: route, index: k, params: params, landCover: land, obstacles: obstacles,
                                        heightAt: { snapshot.nearHeight(east: $0, north: $1) }) { east, north in
                let g = frame.geo(east: east, north: north), p = TileMath.pixel(latitude: g.latitude, longitude: g.longitude, zoom: 14)
                let x = Int(floor(p.x / 256)), y = Int(floor(p.y / 256))
                return pictures[TileID(zoom: 14, x: x, y: y)]?.colour(p.x / 256 - Double(x), p.y / 256 - Double(y))
            }
            await self.finishGrass(k, piece, GrassPiece(source: data.source, hasLand: hasLand), data.j, obstacles, way, ground, Date().timeIntervalSince(began), started, serial)
        }
    }

    private func finishGrass(_ k: Int, _ built: GrassMesh.Piece?, _ state: GrassPiece, _ j: Int, _ obstacles: GrassMesh.Obstacles, _ way: RouteSurfaces,
                             _ ground: Int, _ seconds: Double, _ started: Int, _ serial: Int) async {
        guard started == generation, serial == courseSerial else { return }          // (`rebuildAll` has cleared `grassBuilding`)
        grassMilliseconds = max(grassMilliseconds, seconds * 1000)
        if way == surfaces { grassObstacles = grassObstacles.filter { abs($0.key - j) <= 1 }; grassObstacles[j] = (state.source, state.hasLand, obstacles) }
        guard let built else {
            grassBuilding = false
            grassRetryAfter[k] = Date().addingTimeInterval(1.5)          // the ground there is not drawn yet
            return
        }
        let made = await shaper.make([.init(mesh: built.mesh, name: "grass", facesSun: true)])
        enqueue("grass \(k)") { [self] in
            guard started == generation else { return }          // (the next one may be in work already)
            grassBuilding = false
            var state = state
            state.isStale = way != surfaces || ground != groundSerial
            grassRetryAfter[k] = nil
            grassPieces[k]?.entity?.removeFromParent()
            if !built.mesh.isEmpty, let texture = try? makeTexture(rgba: built.pixels, width: GrassMesh.textureWidth, height: GrassMesh.textureHeight, mipmaps: false),
               let mesh = made["grass"] {
                let entity = ModelEntity(mesh: mesh, materials: [grassMaterial(texture)])
                receiveShadows(entity)
                sceneryRoot.addChild(entity)
                state.entity = entity
                state.triangles = built.mesh.triangleCount
            }
            grassPieces[k] = state
        }
    }
}
