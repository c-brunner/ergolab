// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: the light and weather of a course, and building everything again.
extension PlaygroundScene {
    // MARK: Environment and rebuild

    /// Clears everything built so far and starts again with the current settings (the heights that are loaded stay).
    func rebuildAll() {
        guard let frame else { return }
        generation += 1
        pendingApply.removeAll()
        let settings = model.settings
        appliedSettings = settings
        surfaces.fallback = settings.surface
        assembleSurfaces(rebuild: false)
        let environment = LiveEnvironment(setting: settings.season, time: settings.time, customHour: settings.customHour,
                                          latitude: frame.origin.latitude, weather: settings.weather)
        self.environment = environment
        shadowShare = settings.hasShadows ? SunLight.shadowShare(environment: environment) : 0
        var wanted = SurfaceFinish(settings.render)
        let wasSoft = softShadows
        prepareSoftShadows(environment)
        if wasSoft != softShadows { (plantGraphs, grassMaterials) = (nil, nil) }          // (their lit forms are others)
        if !SnowGlow.shows(environment) { wanted.remove(.snowGlow) }
        // (Under the snow of winter there is no noise to see: it would only cost time.)
        if environment.season == .winter { wanted.remove(.noise) }
        let wet = settings.render.contains(.mirror) && settings.weather.precipitation == .rain
        if wanted != finish || wet != roadMirrors || wasSoft != softShadows {
            // (The parts of the finish are in the shader graphs themselves.)
            roadMirrors = wet
            finish = wanted
            (groundMaterials, roadGraphs, raggedRoad, groundProblem, roadProblem) = (nil, nil, nil, nil, nil)
        }

        for entity in terrainEntities.values { entity.removeFromParent() }
        for entity in waterEntities.values { entity.removeFromParent() }
        waterEntities = [:]
        landMirror?.clear()
        for entity in streamEntities.values { entity.removeFromParent() }
        streamEntities = [:]
        for piece in grassPieces.values { piece.entity?.removeFromParent() }
        grassPieces = [:]
        grassBuilding = false
        grassRetryAfter = [:]
        groundPictures = [:]
        groundTextures = [:]
        plantMaterials = [:]
        if settings.treeDetail { loadPlantMaterials() }
        if settings.roadDetail { loadRoadMaterials() }
        if settings.groundDetail { loadGroundMaterials() }
        if settings.render.contains(.normals) { loadWallRelief() }
        waterFords = [:]
        puddlePlaces = [:]
        lakeBoats = [:]
        lakeBirds = [:]
        lakeHerons = [:]
        lakeLevels = [:]
        windowLakes = [:]
        ringLakes = [:]
        windowIce = [:]
        reedBanks = [:]
        reedPlace = nil
        reeds?.removeFromParent()
        reeds = nil
        waterComplete = [:]
        waterBuilding = []
        waterTileCount = [:]
        waterPieceCount = [:]
        for entity in detailEntities.values { entity.removeFromParent() }
        detailEntities = [:]
        for entity in Array(detailLamps.values) + Array(detailSmoke.values) { entity.removeFromParent() }
        for entity in detailBeacons.values { entity.removeFromParent() }
        detailBeacons = [:]
        for one in detailMoving.values.joined() { one.entity.removeFromParent() }
        detailMoving = [:]
        for j in Array(yards.keys) { removeYard(j) }
        detailSmoke = [:]
        detailLamps = [:]
        leafTrees = [:]
        snowTrees = [:]
        detailExtras = [:]
        slides.reset()
        slideSnow.reset()
        for entities in detailWallEntities.values { for entity in entities { entity.removeFromParent() } }
        detailWallEntities = [:]
        for rotors in detailRotors.values { for rotor in rotors { rotor.entity.removeFromParent() } }
        detailRotors = [:]
        for lights in detailLights.values { for light in lights { for lamp in light.lamps { lamp.removeFromParent() } } }
        detailLights = [:]
        detailLifts = [:]
        detailClimbs = [:]
        for entity in detailLabels.values { entity.removeFromParent() }
        detailLabels = [:]
        assembleLifts()
        liftMeshes = [:]            // (their texture coordinates and normals follow the settings)
        detailComplete = [:]
        detailBuilding = []
        detailTileCount = [:]
        for entity in farEntities.values { entity.removeFromParent() }
        farEntities = [:]
        farComplete = [:]
        farBuilding = []
        farTileCount = [:]
        for entities in chunks.values { for entity in entities { entity.removeFromParent() } }
        hazeTargets = [:]
        plainRoads = []
        terrainEntities = [:]
        terrainTriangles = [:]
        coarseTiles = [:]
        coarseMaterials = [:]
        staleTerrain = []
        terrainTunnels = [:]
        chunks = [:]
        chunkTriangles = [:]
        chunkBuilding = []
        chunkRetryAfter = [:]
        meshing = []
        if sampler == nil { sampler = TerrainSampler(frame: frame) }
        sampler?.steps[14] = settings.nearStep
        sampler?.detail = route.map { TerrainDetail(route: $0, frame: frame, nearStep: settings.nearStep) }

        camera.components.set(OcclusionCullingComponent(isEnabled: settings.occlusionCulling))
        root.components.set(OcclusionCullingComponent(isEnabled: settings.occlusionCulling))
        // (With it the body of the rider went missing: the figure is always drawn.)
        rider.components.set(OcclusionCullingComponent(isEnabled: false))
        (snowClock, snowStep) = (0, 0)          // (before the colours are made)
        configureCloudShadows(environment)
        applyLookMaterials(environment)
        configurePrecipitation(settings.weather.precipitation)
        configureStorm(on: settings.weather.hasLightning)
        updateSun(environment)
        configureNight(environment)
        configureLeaves()
        configureShine()
        configureIce()
        configureBikeLight()
        configureSmoke()
        configureMist()
        clearBirds()
        configureRainbow(environment)
        configureHalo(environment)
        configureAircraft(environment)
        configureMeteors(environment)
        clearBalloons()
        clearGliders()
        configureGlare(environment)
        clearBoats()
        clearHerds()
        clearTraffic()
        clearTrailLife()
        clearWaterBirds()
        clearFinishCrowd()
        clearBats()
        for group in groups { group.clear() }
        batMeshes = []
        waterBirdMeshes = []
        heronMeshes = []
        hikerMeshes = [:]
        dogMeshes = []
        alpineMeshes = []
        bikeMeshes = [:]
        carWheelMesh = nil
        carMeshes = [:]          // (their texture coordinates follow the settings)
        trainMeshes = nil
        headlightMaterial = nil
        configureInsects(environment)
        configureRings(environment)
        configureFloaters(environment)
        configureGlints(environment)
        prepareThings()
        streamingClock = 10          // stream at once
    }

    private func applyLookMaterials(_ environment: LiveEnvironment) {
        let settings = model.settings
        // Sky (sun and colours) and, on top of it, the clouds as a second dome that can turn.
        let skyPixels = SkyBaker.bake(width: 1024, height: 384, environment: environment, layer: .base)
        let cloudPixels = SkyBaker.bake(width: 1024, height: 384, environment: environment, layer: .clouds)
        let flashColour = SIMD3<Float>(0.9, 0.94, 1)
        skyFlashMaterial = nil
        cloudFlashMaterial = nil
        cloudNormalMaterial = nil
        skyFlashing = false
        mirrorSky = nil
        waterMaterials = [:]
        streamMaterials = [:]
        if hasMirror { loadMirror() }
        if let texture = try? makeTexture(rgba: skyPixels, width: 1024, height: 384, mipmaps: false) {
            mirrorSky = (texture, nil)
            var material = UnlitMaterial()
            material.color = .init(tint: .white, texture: .init(texture))
            sky.model?.materials = [material]
            skyNormalMaterial = material
            if settings.weather.hasLightning,
               let lit = try? makeTexture(rgba: HazeTint.apply(rgba: skyPixels, colour: flashColour, amount: 0.7), width: 1024, height: 384, mipmaps: false) {
                var flashMaterial = UnlitMaterial()
                flashMaterial.color = .init(tint: .white, texture: .init(lit))
                skyFlashMaterial = flashMaterial
            }
        }
        cloudSky.isEnabled = false
        if environment.sky.cloudCover > 0.001,
           let texture = try? makeTexture(rgba: cloudPixels, width: 1024, height: 384, mipmaps: false, alpha: true) {
            func cloudMaterial(_ texture: TextureResource) -> UnlitMaterial {
                var material = UnlitMaterial()
                material.color = .init(tint: .white, texture: .init(texture))
                material.blending = .transparent(opacity: .init(floatLiteral: 1))
                return material
            }
            cloudNormalMaterial = cloudMaterial(texture)
            mirrorSky?.clouds = texture
            cloudSky.model?.materials = [cloudMaterial(texture)]
            if settings.weather.hasLightning,
               let lit = try? makeTexture(rgba: HazeTint.apply(rgba: cloudPixels, colour: flashColour, amount: 0.8), width: 1024, height: 384,
                                          mipmaps: false, alpha: true) {
                cloudFlashMaterial = cloudMaterial(lit)
            }
            if settings.cloudDetail { drawClouds(environment) }
            cloudSky.isEnabled = true
        }
        if let mesh = try? MeshResource.generate(from: [descriptor(SkyDomeMesh.build(radius: 120_000, rings: 24, segments: 48, flipV: settings.flipV), name: "sky")]) {
            sky.model?.mesh = mesh
        }
        if let mesh = try? MeshResource.generate(from: [descriptor(SkyDomeMesh.build(radius: 119_000, rings: 24, segments: 48, flipV: settings.flipV), name: "clouds")]) {
            cloudSky.model = ModelComponent(mesh: mesh, materials: cloudNormalMaterial.map { [$0] } ?? [UnlitMaterial()])
        }
        puffMaterials = [:]
        // Road
        roadMaterials = [:]
        wallMaterials = [:]
        // Plants, rocks and houses: one colour table with a row per brightness. They are not lit by the scene: lit (sun plus a glow, tone mapped)
        // the green of the trees turned white in clear weather. The shading comes from the table (the row follows the direction a face looks at,
        // see `descriptor(_:name:shaded:)`), the time of day from the same factor as the ground and the road.
        if let texture = try? makeTexture(rgba: colourTable(environment),
                                          width: ObjectPalette.count, height: ObjectPalette.shadeRows, mipmaps: false) {
            mirrorColours = hasMirror ? try? makeTexture(rgba: Array(colourTable(environment).prefix(ObjectPalette.count * 4)),
                                                                       width: ObjectPalette.count, height: 1, mipmaps: false) : nil
            objectMaterial = objectTableMaterial(environment) ?? objectSurface(texture: texture)
            if let figureTexture = try? makeTexture(rgba: ObjectPalette.figureShadedRGBA(season: environment.season, factor: 1 - 0.45 * NightSky.stars(sunElevation: environment.sunElevation)), width: ObjectPalette.count, height: ObjectPalette.shadeRows, mipmaps: false) {
                // Lit (sun light plus a glow), the figure still looked washed out, so it is not lit at all: the colours of its palette are drawn as
                // they are, in sun, fog, rain and snow.
                figureMaterial = objectSurface(texture: figureTexture)
            }
            updateRiderModel()
            var plain = UnlitMaterial()
            plain.color = .init(tint: .white, texture: .init(texture))
            buildHazeMaterials(environment, base: plain)
        }
    }

    /// The colour table of the plants and things at this time of day, with the sky in the puddles.
    func colourTable(_ environment: LiveEnvironment) -> [UInt8] {
        let light = SunLight.unlitFactor(elevation: environment.sunElevation)
        let puddle = PuddleMesh.colour(horizon: SkyBaker.horizonColor(sunElevation: environment.sunElevation, sky: environment.sky), light: light)
        let table = ObjectPalette.shadedRGBA(season: environment.season, factor: light, puddle: puddle, night: NightSky.lamps(sunElevation: environment.sunElevation))
        return SettlingSnow.whiten(table: model.settings.roadGroup.reflectors ? RoadPosts.darken(table: table) : table, amount: SettlingSnow.amount(step: snowStep), light: light)
    }

    /// The material of the finest terrain and the road. With shadows on, `shadowShare` of its brightness comes from the sun and the rest is a glow
    /// of its own; the mesh has normals that point at the sun everywhere (`receiveShadows`), because the textures hold the relief shading
    /// already. So ground in the sun looks as it does unlit, and only shadows change it.
    /// `lit`: all of its light comes from the sun and the sky (walls, with `litSurfaces`).
    func groundMaterial(tint: Float, texture: MaterialParameters.Texture, lit: Bool = false) -> any Material {
        let colour = UIColor(white: CGFloat(tint), alpha: 1)
        guard shadowShare > 0 else {
            var material = UnlitMaterial()
            material.color = .init(tint: colour, texture: texture)
            return material
        }
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: colour, texture: texture)
        if !lit { material.emissiveColor = .init(color: .black, texture: texture) }          // (a colour would be used in place of the texture)
        material.emissiveIntensity = lit ? 0 : (1 - shadowShare) * SunLight.linear(tint)
        material.roughness = .init(floatLiteral: lit ? 0.85 : 1)
        material.metallic = .init(floatLiteral: 0)
        material.specular = .init(floatLiteral: lit ? 0.08 : 0)
        return material
    }

    /// The material of the figure (and of everything without shadows). RealityKit lets only lit materials cast shadows, so with shadows on it is a lit one
    /// that is black for every light and glows with its texture: it looks the same as the unlit one.
    private func objectSurface(tint: Float = 1, texture: TextureResource) -> any Material {
        guard shadowShare > 0 else {
            var material = UnlitMaterial()
            material.color = .init(tint: UIColor(white: CGFloat(tint), alpha: 1), texture: .init(texture))
            return material
        }
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: .black)
        material.emissiveColor = .init(color: .black, texture: .init(texture))
        material.emissiveIntensity = SunLight.linear(tint)
        material.roughness = .init(floatLiteral: 1)
        material.metallic = .init(floatLiteral: 0)
        material.specular = .init(floatLiteral: 0)
        return material
    }

    static func seenFromBothSides(_ material: any Material) -> any Material {
        if var plain = material as? UnlitMaterial { plain.faceCulling = .none; return plain }
        if var lit = material as? PhysicallyBasedMaterial { lit.faceCulling = .none; return lit }
        if var graph = material as? ShaderGraphMaterial { graph.faceCulling = .none; return graph }          // (with soft shadows)
        return material
    }

    /// With shadows on, the colour table has two rows: things as they are (the glow alone: turning blades), and things in the sun, which show
    /// shadows like the ground does (`descriptor(receives:)`).
    private func objectTableMaterial(_ environment: LiveEnvironment) -> (any Material)? {
        guard shadowShare > 0 else { return nil }
        let table = ObjectPalette.shadowTable(colourTable(environment), share: surfacesLit ? 1 : shadowShare)
        guard let glow = try? makeTexture(rgba: table.glow, width: ObjectPalette.count, height: 2, mipmaps: false),
              let sunlit = try? makeTexture(rgba: table.sunlit, width: ObjectPalette.count, height: 2, mipmaps: false) else { return nil }
        if let soft = sunlitMaterial(base: sunlit, light: 1, glow: glow, glowLight: 1) { return soft }
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: .white, texture: .init(sunlit))
        material.emissiveColor = .init(color: .black, texture: .init(glow))
        material.emissiveIntensity = 1
        material.roughness = .init(floatLiteral: surfacesLit ? 0.8 : 1)
        material.metallic = .init(floatLiteral: 0)
        material.specular = .init(floatLiteral: surfacesLit ? 0.08 : 0)
        if surfacesLit, finish.contains(.roughness) {
            // (A value for each colour, like the colours themselves.)
            func table(_ value: KeyPath<SurfaceMaterial, Float>) -> MaterialParameters.Texture? {
                (try? makeTexture(rgba: MaterialTable.pixels(value, season: environment.season), width: ObjectPalette.count, height: 2, mipmaps: false, isData: true)).map { .init($0) }
            }
            if let rough = table(\.roughness), let metal = table(\.metalness), let specular = table(\.specular) {
                material.roughness = .init(scale: 1, texture: rough)
                material.metallic = .init(scale: 1, texture: metal)
                material.specular = .init(scale: 1, texture: specular)
            }
        }
        return material
    }
}
