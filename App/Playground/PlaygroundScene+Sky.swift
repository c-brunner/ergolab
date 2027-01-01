// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: cloud shadows, rainbow, aircraft, balloons, paragliders, glare.
extension PlaygroundScene {
    // MARK: Shadows of clouds, rainbow, aircraft, balloons

    /// (Before the materials are made: they take the picture.)
    func configureCloudShadows(_ environment: LiveEnvironment) {
        cloudShadeAmount = model.settings.cloudShadows ? CloudShade.amount(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation) : 0
        let isOn = cloudShadeAmount > 0, size = isOn ? CloudShade.size : 1
        cloudShadows = try? makeTexture(rgba: isOn ? CloudShade.pattern(cover: environment.sky.cloudCover) : [0, 0, 0, 255], width: size, height: size, mipmaps: isOn, isData: true)
        if cloudShadows == nil { cloudShadeAmount = 0 }
        guard isOn, farGraph == nil, !farLoading, farProblem == nil else { return }
        farLoading = true
        Task {
            do { farGraph = try await ShaderGraphMaterial(named: FarGroundGraph.materialPath, from: Data(FarGroundGraph.usda().utf8)) } catch { farProblem = String(describing: error) }
            farLoading = false
            for (id, entity) in terrainEntities where id.zoom != 14 && entity.model != nil { if let material = coarseGround(id) { entity.model?.materials = [material] } }
        }
    }

    /// (All materials that show the shadows have the same two names for them.)
    /// The sun, wetness and snow for the finish of the ground and the road (`SurfaceFinish`).
    func setFinish(on material: inout ShaderGraphMaterial, kind: Float, snowy: Bool = false) throws {
        guard !finish.isEmpty, let environment else { return }
        let light = SunLight.color(elevation: environment.sunElevation) * (SunLight.strength(elevation: environment.sunElevation) * environment.sky.sunVisibility)
        func set(_ input: SurfaceFinish.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        try set(.finishSun, .simd3Float(environment.sunDirection))
        try set(.finishLight, .color(CGColor(srgbRed: CGFloat(light.x), green: CGFloat(light.y), blue: CGFloat(light.z), alpha: 1)))
        try set(.finishWet, .float(model.settings.weather.precipitation == .rain ? 1 : 0))
        try set(.finishSnow, .float(environment.season == .winter ? 1 : 0))
        try set(.finishKind, .float(kind))
        if finish.contains(.snowGlow) {
            let snow = SnowGlow.levels(environment)
            try set(.finishSnowShade, .simd3Float(snow.shade))
            try set(.finishSnowSun, .simd3Float(snow.sun))
            try set(.finishSnowFrom, .float(SnowGlow.lowest(environment)))
        }
        guard finish.contains(.relief), let relief = kind == 0 ? groundRelief : roadRelief else { return }
        try material.setParameter(name: SurfaceRelief.Input.reliefFine.rawValue, value: .textureResource(relief.fine))
        try material.setParameter(name: SurfaceRelief.Input.reliefWide.rawValue, value: .textureResource(relief.wide))
        if let surface = RoadSurface.allCases.first(where: { $0.finishCode == kind }) {
            try material.setParameter(name: SurfaceRelief.Input.reliefShares.rawValue, value: .simd3Float(SurfaceRelief.shares(surface, snowy: snowy)))
        }
    }

    func reliefTextures(_ maps: SurfaceRelief.Maps) async throws -> ReliefTextures {
        ReliefTextures(fine: try await reliefTexture(maps.fine), wide: try await reliefTexture(maps.wide))
    }

    /// A normal map with the smaller levels that were baked with it. `tangent`: for the normals of a material without a graph.
    private func reliefTexture(_ map: NormalMap, tangent: Bool = false) async throws -> TextureResource {
        let levels = map.levels.enumerated().map { level, bytes in TextureResource.Contents.MipmapLevel.mip(data: Data(bytes), bytesPerRow: max(map.size >> level, 1) * map.channels) }
        let pixel: MTLPixelFormat = map.channels == 4 ? .rgba8Unorm : .rg8Unorm
        return try await TextureResource(dimensions: .dimensions(width: map.size, height: map.size), format: tangent ? .normal(.xy, pixelFormat: pixel) : .raw(pixelFormat: pixel),
                                         contents: .init(mipmapLevels: levels))
    }

    /// Bakes the relief of the walls, once; walls that are there already get it then.
    func loadWallRelief() {
        guard wallRelief == nil, !wallReliefLoading else { return }
        wallReliefLoading = true
        Task {
            let baked = await Task.detached { WallRelief.bake() }.value
            for (pattern, map) in baked.maps { wallReliefMaps[pattern] = try? await reliefTexture(map, tangent: true) }
            wallRelief = baked
            wallReliefLoading = false
            guard model.settings.render.contains(.normals) else { return }
            wallMaterials = [:]
            for entity in detailWallEntities.values.joined() where entity.name.hasPrefix("wall ") {
                guard let index = Int(entity.name.dropFirst(5)) else { continue }
                let band = environment?.sky.hasObjectHaze == true ? SkyConditions.hazeBand(distance: distanceToRider(entity)) : 0
                if let material = wallMaterial(index, band: band) { entity.model?.materials = [material] }
            }
        }
    }

    /// The roughness of a way (`nil`: the ground) and the sky that it shows when it is wet.
    func setRoughness(on material: inout ShaderGraphMaterial, look: RoadLook?, clear: Float = 1) throws {
        guard finish.contains(.roughness), let environment else { return }
        if openPicture == nil {
            openPicture = try makeTexture(rgba: SurfaceRoughness.openPixel(sun: openSun, sky: Float(1 - tunnelDark)), width: 1, height: 1, mipmaps: false, isData: true)
        }
        func set(_ input: SurfaceRoughness.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        let isWet = model.settings.weather.precipitation == .rain, sky = environment.sky
        func colour(_ c: SIMD3<Float>) -> MaterialParameters.Value { .color(CGColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)) }
        try set(.finishShine, .float(SurfaceRoughness.sunShare(sky) * clear))
        // (A wet road with the sky in it, `roadMirrors`, has it from there already.)
        let hasSky = roadMirrors && look.map { RoadDetail.suits($0.surface) } == true
        try set(.finishSky, colour(isWet && !hasSky ? SkyBaker.horizonColor(sunElevation: environment.sunElevation, sky: sky) : .zero))
        if let look { try set(.finishRoad, .simd3Float(MaterialTable.road(look.surface, wet: isWet, snowy: look.snowy))) }
        try set(.finishStreets, .float(look?.isStreets == true ? 1 : 0))
        if let openPicture { try set(.finishOpen, .textureResource(openPicture)) }
    }

    /// No shine where a mountain hides the sun, nor in a tunnel. (Between trees there is always some sun.)
    func updateOpen(dt: Double) {
        guard finish.contains(.roughness), let openPicture, let environment else { return }
        openCheck -= dt
        if openCheck <= 0, let sampler {
            openCheck = 0.4
            let eye = camera.position(relativeTo: root)
            openWanted = SunGlare.open(eye: SIMD3<Double>(eye), direction: SIMD3<Double>(environment.sunDirection), heightAt: { sampler.height(east: $0, north: $1) }, isWood: { _, _ in false })
        }
        openSun += (openWanted - openSun) * Float(min(dt * 2, 1))
        let sky = Float(1 - tunnelDark), steps = SIMD2(Int((openSun * sky * 32).rounded()), Int((sky * 32).rounded()))
        guard steps != openSteps, let image = try? Self.makeImage(rgba: SurfaceRoughness.openPixel(sun: Float(steps.x) / 32, sky: Float(steps.y) / 32), width: 1, height: 1, alpha: false) else { return }
        openSteps = steps
        do { try openPicture.replace(withImage: image, options: .init(semantic: .raw, mipmapsMode: .none)) } catch { roadProblem = String(describing: error) }
    }

    func setCloudShade(on material: inout ShaderGraphMaterial) throws {
        guard let cloudShadows else { return }
        try material.setParameter(name: FarGroundGraph.Input.clouds.rawValue, value: .textureResource(cloudShadows))
        try material.setParameter(name: FarGroundGraph.Input.shade.rawValue, value: .float(cloudShadeAmount))
    }

    /// The material of the light in fog, loaded once; the balls that are there already get it then.
    func loadVeil() {
        guard veilShare > 0.02, veilGraph != nil || (!veilLoading && veilProblem == nil) else { return }
        guard var material = veilGraph else {
            veilLoading = true
            Task {
                do { veilGraph = try await ShaderGraphMaterial(named: FogGlow.materialPath, from: Data(FogGlow.usda().utf8)) } catch { veilProblem = String(describing: error) }
                veilLoading = false
                loadVeil()
            }
            return
        }
        do { try material.setParameter(name: FogGlow.strengthInput, value: .float(veilShare)) } catch { veilProblem = String(describing: error) }
        material.writesDepth = false
        material.faceCulling = .none
        veilMaterial = material
        for lamps in detailLamps.values {
            guard let veil = lamps.findEntity(named: "veil") as? ModelEntity else { continue }
            veil.model?.materials = [material]
            veil.isEnabled = true
        }
    }

    func configureHalo(_ environment: LiveEnvironment) {
        halo.isEnabled = false
        guard model.settings.skyHalo, let ring = SkyHalo.light(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation), ring.light == .sun || model.settings.nightLights,
              let texture = try? makeTexture(rgba: SkyHalo.pixels(ring.light, strength: ring.strength), width: SkyHalo.width, height: SkyHalo.height, mipmaps: false, alpha: true) else { return }
        let direction = ring.light == .sun ? environment.sunDirection : NightSky.moonDirection(sunAzimuth: environment.sunAzimuth)
        guard let mesh = try? MeshResource.generate(from: [descriptor(SkyHalo.mesh(around: direction), name: "halo")]) else { return }
        halo.model = ModelComponent(mesh: mesh, materials: [seeThrough(texture)])
        halo.components.set(DynamicLightShadowComponent(castsShadow: false))
        halo.isEnabled = true
    }

    /// The red lamps on wind turbines, masts and chimneys of a piece.
    func addBeacons(_ places: [SIMD3<Float>], _ j: Int) {
        guard !places.isEmpty, model.settings.warningLights, let environment, WarningLights.show(sunElevation: environment.sunElevation) else { return }
        if beaconLook == nil, let texture = try? makeTexture(rgba: RoadTraffic.shine(), width: RoadTraffic.shineSize, height: RoadTraffic.shineSize, mipmaps: true, alpha: true) {
            var material = seeThrough(texture)
            let c = WarningLights.colour
            material.color.tint = UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
            beaconLook = (.generatePlane(width: 2, height: 2), material)
        }
        guard let beaconLook else { return }
        let all = Entity()
        for place in places {
            let lamp = ModelEntity(mesh: beaconLook.mesh, materials: [beaconLook.material])
            lamp.position = place
            lamp.components.set(DynamicLightShadowComponent(castsShadow: false))
            all.addChild(lamp)
        }
        sceneryRoot.addChild(all)
        detailBeacons[j] = all
    }

    private func updateBeacons(dt: Double, eye: SIMD3<Float>) {
        guard !detailBeacons.isEmpty, let environment else { return }
        beaconClock += dt
        let glow = WarningLights.glow(time: beaconClock) * NightSky.lamps(sunElevation: environment.sunElevation) * (tunnelDark < 0.5 ? 1 : 0)
        for all in detailBeacons.values {
            if all.isEnabled != (glow > 0.01) { all.isEnabled = glow > 0.01 }
            guard glow > 0.01 else { continue }
            for lamp in all.children {
                let toEye = eye - lamp.position(relativeTo: root), away = simd_length(toEye)
                lamp.orientation = WarningLights.facing(toEye)
                lamp.scale = SIMD3(repeating: WarningLights.size(away: away))
                lamp.components.set(OpacityComponent(opacity: glow * (1 - environment.sky.objectHaze(distance: Double(away)))))
            }
        }
    }

    func configureRainbow(_ environment: LiveEnvironment) {
        rainbow.isEnabled = false
        let strength = model.settings.rainbow ? Rainbow.strength(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation) : 0
        guard strength > 0.02, let texture = try? makeTexture(rgba: Rainbow.pixels(strength: strength), width: Rainbow.width, height: Rainbow.height, mipmaps: false, alpha: true),
              let mesh = try? MeshResource.generate(from: [descriptor(Rainbow.mesh(sun: environment.sunDirection), name: "rainbow")]) else { return }
        rainbow.model = ModelComponent(mesh: mesh, materials: [seeThrough(texture)])
        rainbow.components.set(DynamicLightShadowComponent(castsShadow: false))
        rainbow.isEnabled = true
    }

    /// Unlit, with the alpha of its picture, seen from both sides.
    func seeThrough(_ texture: TextureResource) -> UnlitMaterial {
        var material = UnlitMaterial()
        material.color = .init(tint: .white, texture: .init(texture, sampler: Self.edgeSampler))
        material.blending = .transparent(opacity: .init(floatLiteral: 1))
        material.writesDepth = false
        material.faceCulling = .none
        return material
    }

    func configureAircraft(_ environment: LiveEnvironment) {
        for entity in aircraft { entity.removeFromParent() }
        aircraft = []
        configureAircraftLights(environment)
        guard model.settings.aircraft, HighFlight.flies(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation) else { return }
        // Up there the light is that of a higher sun, and by day the air in between makes it pale.
        let light = SunLight.color(elevation: environment.sunElevation + 6), colour = simd_mix(light, SIMD3(repeating: 1), SIMD3(repeating: 0.35))
        guard let texture = try? makeTexture(rgba: HighFlight.pixels(colour: colour), width: HighFlight.width, height: HighFlight.rows, mipmaps: true, alpha: true),
              let trail = try? MeshResource.generate(from: [descriptor(HighFlight.trailMesh(), name: "trail")]),
              let body = try? MeshResource.generate(from: [descriptor(HighFlight.aircraftMesh(), name: "aircraft")]) else { return }
        var metal = UnlitMaterial(color: UIColor(red: 0.86 * CGFloat(colour.x), green: 0.88 * CGFloat(colour.y), blue: 0.92 * CGFloat(colour.z), alpha: 1))
        metal.faceCulling = .none
        metal.writesDepth = false
        metal.blending = .transparent(opacity: .init(floatLiteral: 1))
        for _ in 0..<4 {
            let entity = ModelEntity(mesh: trail, materials: [seeThrough(texture)]), plane = ModelEntity(mesh: body, materials: [metal])
            for one in [entity, plane] {
                one.components.set(ModelSortGroupComponent(group: skyOrder, order: 0))
                one.components.set(DynamicLightShadowComponent(castsShadow: false))
            }
            entity.addChild(plane)
            entity.isEnabled = false
            root.addChild(entity)
            aircraft.append(entity)
        }
    }

    /// By night only the lamps of the airliners are seen.
    private func configureAircraftLights(_ environment: LiveEnvironment) {
        for one in aircraftLights { one.entity.removeFromParent() }
        aircraftLights = []
        guard model.settings.aircraft, model.settings.aircraftLights, AircraftLights.show(sunElevation: environment.sunElevation, sky: environment.sky),
              let texture = try? makeTexture(rgba: RoadTraffic.shine(), width: RoadTraffic.shineSize, height: RoadTraffic.shineSize, mipmaps: true, alpha: true) else { return }
        let share = AircraftLights.strength(sunElevation: environment.sunElevation)
        let lamps = AircraftLights.Lamp.allCases.compactMap { lamp -> (mesh: MeshResource, material: UnlitMaterial)? in
            guard let mesh = try? MeshResource.generate(from: [descriptor(AircraftLights.mesh(lamp), name: "aircraft lamp")]) else { return nil }
            var material = seeThrough(texture)
            let c = AircraftLights.colour(lamp)
            material.color.tint = UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
            material.blending = .transparent(opacity: .init(floatLiteral: share))
            return (mesh, material)
        }
        guard lamps.count == AircraftLights.Lamp.allCases.count else { return }
        for _ in 0..<4 {
            let plane = Entity(), parts = lamps.map { ModelEntity(mesh: $0.mesh, materials: [$0.material]) }
            for part in parts {
                part.components.set(ModelSortGroupComponent(group: skyOrder, order: 0))
                part.components.set(DynamicLightShadowComponent(castsShadow: false))
                plane.addChild(part)
            }
            plane.isEnabled = false
            root.addChild(plane)
            aircraftLights.append((plane, parts[AircraftLights.Lamp.flash.rawValue]))
        }
    }

    func configureMeteors(_ environment: LiveEnvironment) {
        meteor.isEnabled = false
        meteorsFall = model.settings.shootingStars && ShootingStars.fall(sunElevation: environment.sunElevation, sky: environment.sky)
        guard meteorsFall, meteor.model == nil, let texture = try? makeTexture(rgba: ShootingStars.pixels(), width: ShootingStars.columns, height: ShootingStars.rows, mipmaps: false, alpha: true),
              let mesh = try? MeshResource.generate(from: [descriptor(ShootingStars.mesh(), name: "shooting star")]) else { return }
        meteor.model = ModelComponent(mesh: mesh, materials: [seeThrough(texture)])
        meteor.components.set(DynamicLightShadowComponent(castsShadow: false))
    }

    private func updateMeteors(dt: Double, eye: SIMD3<Float>) {
        guard meteorsFall else { return }
        meteorClock += dt
        let number = ShootingStars.number(time: meteorClock)
        if number != meteorSlot {
            meteorSlot = number
            meteorAhead = lastHeading ?? 0
        }
        let streak = tunnelDark < 0.5 ? ShootingStars.streak(time: meteorClock, ahead: meteorAhead) : nil
        if meteor.isEnabled != (streak != nil) { meteor.isEnabled = streak != nil }
        guard let streak else { return }
        let place = ShootingStars.place(streak)
        meteor.position = eye + place.position
        meteor.orientation = place.orientation
        meteor.scale = place.scale
        meteor.components.set(OpacityComponent(opacity: streak.light))
    }

    func clearBalloons() {
        for piece in balloons.values { for one in piece.list { one.entity.removeFromParent() } }
        balloons = [:]
        balloonMeshes = []
        flame = nil
        balloonCheck = 0
    }

    func updateSky(dt: Double) {
        let eye = camera.position(relativeTo: root), isOutside = tunnelDark < 0.5
        rainbow.position = eye
        halo.position = eye
        updateBeacons(dt: dt, eye: eye)
        updateMeteors(dt: dt, eye: eye)
        if !aircraft.isEmpty || !aircraftLights.isEmpty {
            flightClock += dt
            let flights = HighFlight.flights(time: flightClock)
            for (k, one) in aircraftLights.enumerated() {
                one.entity.isEnabled = k < flights.count && isOutside
                guard k < flights.count else { continue }
                one.entity.position = eye
                one.entity.components.set(OpacityComponent(opacity: flights[k].clear))
                for (part, lamp) in zip(one.entity.children, AircraftLights.Lamp.allCases) {
                    let place = AircraftLights.place(lamp, flight: flights[k])
                    part.position = place.position
                    part.orientation = place.orientation
                    part.scale = SIMD3(repeating: place.scale)
                }
                one.flash.isEnabled = AircraftLights.flashes(number: flights[k].number, time: flightClock)
            }
            for (k, entity) in aircraft.enumerated() {
                entity.isEnabled = k < flights.count && isOutside
                guard k < flights.count else { continue }
                entity.position = eye + flights[k].position
                entity.components.set(OpacityComponent(opacity: flights[k].clear))
                entity.orientation = simd_quatf(angle: flights[k].turn, axis: [0, 1, 0])
            }
        }
        balloonClock += dt
        balloonCheck -= dt
        if balloonCheck <= 0, let route, let sampler, let environment, let material = figureMaterial {
            balloonCheck = 2
            let fly = model.settings.balloons && HotAirBalloons.fly(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation)
            let wanted = fly ? HotAirBalloons.pieces(at: distance, total: route.totalMeters) : []
            for k in Array(balloons.keys) where !wanted.contains(k) && (!fly || balloons[k]!.list.allSatisfy { HotAirBalloons.clear(away: simd_distance($0.entity.position, rider.position)) < 0.01 }) { for one in balloons.removeValue(forKey: k)?.list ?? [] { one.entity.removeFromParent() } }
            if fly, balloonMeshes.isEmpty { buildAnimalMeshes("balloon", into: \.balloonMeshes) { (0..<HotAirBalloons.looks).map(HotAirBalloons.mesh) } }
            if fly, flame == nil, model.settings.burnerFlames,
               let texture = try? makeTexture(rgba: BurnerFlame.pixels(glow: BurnerFlame.glow(sunElevation: environment.sunElevation)), width: BurnerFlame.width, height: BurnerFlame.rows, mipmaps: true, alpha: true),
               let mesh = try? MeshResource.generate(from: [descriptor(BurnerFlame.mesh(), name: "flame")]) { flame = (mesh, seeThrough(texture)) }
            for k in wanted where balloons[k] == nil && balloonMeshes.count == HotAirBalloons.looks {
                guard let list = HotAirBalloons.balloons(piece: k, route: route, heightAt: { sampler.height(east: $0, north: $1, zoom: 12) }) else { continue }
                balloons[k] = (balloonClock, list.map { balloon in
                    let entity = ModelEntity(mesh: balloonMeshes[balloon.look], materials: [material])
                    entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                    entity.orientation = simd_quatf(angle: balloon.own * 6, axis: [0, 1, 0])
                    sceneryRoot.addChild(entity)
                    let fire = flame.map { ModelEntity(mesh: $0.mesh, materials: [$0.material]) }
                    if let fire {
                        fire.components.set(DynamicLightShadowComponent(castsShadow: false))
                        fire.isEnabled = false
                        entity.addChild(fire)
                    }
                    return (entity, fire, balloon)
                })
            }
        }
        for piece in balloons.values {
            for one in piece.list {
                let time = balloonClock - piece.since
                one.entity.position = HotAirBalloons.position(one.balloon, time: time)
                let clear = HotAirBalloons.clear(away: simd_distance(one.entity.position, rider.position), age: time)
                one.entity.isEnabled = clear > 0.005
                setClear(one.entity, clear)
                guard let fire = one.flame else { continue }
                let burns = BurnerFlame.burns(one.balloon, time: time)
                fire.isEnabled = burns > 0.01
                if burns > 0.01 { fire.components.set(OpacityComponent(opacity: burns)) }
            }
        }
    }

    // MARK: Paragliders and the glare of the sun

    func clearGliders() {
        for one in gliders.values.joined() { one.entity.removeFromParent() }
        gliders = [:]
        gliderMeshes = []
        gliderCheck = 0
    }

    func updateGliders(dt: Double) {
        gliderCheck -= dt
        if gliderCheck <= 0, let route, let sampler, let environment, let material = figureMaterial {
            gliderCheck = 2
            let fly = model.settings.paragliders && Paragliders.fly(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation, season: environment.season)
            let wanted = fly ? Paragliders.pieces(at: distance, total: route.totalMeters) : []
            for k in Array(gliders.keys) where !wanted.contains(k) { for one in gliders.removeValue(forKey: k) ?? [] { one.entity.removeFromParent() } }
            if !wanted.isEmpty, gliderMeshes.isEmpty { gliderMeshes = (0..<Paragliders.looks).compactMap { try? MeshResource.generate(from: [figureDescriptor(Paragliders.mesh(look: $0), name: "paraglider")]) } }
            for k in wanted where gliders[k] == nil && gliderMeshes.count == Paragliders.looks {
                guard let list = Paragliders.gliders(piece: k, route: route, heightAt: { sampler.height(east: $0, north: $1, zoom: 12) }) else { continue }
                gliders[k] = list.map { glider in
                    let entity = ModelEntity(mesh: gliderMeshes[glider.look], materials: [material])
                    entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                    entity.isEnabled = false
                    sceneryRoot.addChild(entity)
                    return (entity, glider)
                }
            }
        }
        for one in gliders.values.joined() {
            let pose = Paragliders.pose(one.glider, time: balloonClock), clear = Paragliders.clear(away: simd_distance(pose.position, rider.position))
            if one.entity.isEnabled != (clear > 0.005) { one.entity.isEnabled = clear > 0.005 }
            guard clear > 0.005 else { continue }
            one.entity.position = pose.position
            one.entity.orientation = pose.orientation
            setClear(one.entity, clear)
        }
    }

    func configureGlare(_ environment: LiveEnvironment) {
        glare.model = nil
        glare.isEnabled = false
        glareTexture = nil
        glareStep = -1
        glareWanted = 0
        glareOpen = 0
        let share = SunGlare.share(sunElevation: environment.sunElevation, sky: environment.sky)
        guard model.settings.sunGlare, share > 0.01 else { return }
        let colour = simd_mix(SunLight.color(elevation: environment.sunElevation), SIMD3(repeating: 1), SIMD3(repeating: 0.25)) * share
        glareTexture = try? makeTexture(rgba: SunGlare.pixels(colour: colour), width: SunGlare.size, height: SunGlare.size, mipmaps: true)
        guard glareProgram == nil else { return }
        Task {
            // (Light that is added to the picture, not painted over it.)
            var description = UnlitMaterial.Program.Descriptor()
            description.blendMode = .add
            glareProgram = await UnlitMaterial.Program(descriptor: description)
        }
    }

    /// The shine stands in front of the eye in the direction of the sun, as strong as the way to the sun is free.
    func updateGlare(dt: Double) {
        guard let glareTexture, let glareProgram, let sampler, let environment else { return }
        let sun = environment.sunDirection, eye = camera.position(relativeTo: root), view = camera.orientation(relativeTo: root)
        let facing = SunGlare.facing(angle: acos(min(max(simd_dot(view.act(SIMD3(0, 0, -1)), sun), -1), 1))) * (tunnelDark < 0.5 ? 1 : 0)
        glareCheck -= dt
        if glareCheck <= 0, facing > 0 {
            glareCheck = 0.2
            glareWanted = SunGlare.open(eye: SIMD3<Double>(eye), direction: SIMD3<Double>(sun), heightAt: { sampler.height(east: $0, north: $1) }, isWood: { [landCover] in landCover?.landClass(east: $0, north: $1) == .forest })
            if cloudSky.isEnabled {
                let direction = simd_quatf(angle: Float(-cloudAngle), axis: [0, 1, 0]).act(sun)
                glareWanted *= 1 - 0.9 * SkyBaker.cloudDensity(direction: direction, cover: environment.sky.cloudCover)
            }
        }
        glareOpen += (glareWanted - glareOpen) * Float(min(dt * 3, 1))
        let step = Int((facing * glareOpen * 24).rounded())
        glare.isEnabled = step > 0
        guard step > 0 else { return }
        if step != glareStep {
            glareStep = step
            let tint = CGFloat(Float(step) / 24 * SunGlare.strongest)
            var material = UnlitMaterial(program: glareProgram)
            material.color = .init(tint: UIColor(red: tint, green: tint, blue: tint, alpha: 1), texture: .init(glareTexture))
            material.blending = .transparent(opacity: .init(floatLiteral: 1))
            material.readsDepth = false
            material.writesDepth = false
            material.faceCulling = .none
            if glare.model == nil { glare.model = ModelComponent(mesh: .generatePlane(width: 1, height: 1), materials: [material]) } else { glare.model?.materials = [material] }
        }
        glare.position = view.inverse.act(sun) * 0.8
        glare.orientation = simd_quatf(from: SIMD3(0, 0, 1), to: simd_normalize(-glare.position))
        glare.scale = SIMD3(repeating: 1.6 * tan(SunGlare.reach))
    }
}
