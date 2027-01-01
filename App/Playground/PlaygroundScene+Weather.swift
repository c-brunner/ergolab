// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: rain, storm, clouds, mist, smoke, leaves and snow in the air.
extension PlaygroundScene {
    func configurePrecipitation(_ kind: PrecipitationKind) {
        precipitationKind = kind
        sound.setRain(kind == .rain)
        for tile in precipitationTiles { tile.removeFromParent() }
        precipitationTiles = []
        guard kind != .none,
              let resource = try? MeshResource.generate(from: [descriptor(PrecipitationMesh.build(kind: kind), name: "precipitation")]) else { return }
        var material = UnlitMaterial()
        let c = kind.colour
        material.color = .init(tint: UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1))
        material.blending = .transparent(opacity: .init(floatLiteral: kind.opacity))
        material.faceCulling = .none
        for _ in 0..<12 {
            let tile = ModelEntity(mesh: resource, materials: [material])
            precipitationRoot.addChild(tile)
            precipitationTiles.append(tile)
        }
    }

    func configureStorm(on: Bool) {
        stormOn = on
        stormClock = 0
        nextStrike = 0
        pendingThunder = []
        lastFlash = 0
        model.flash = 0
        boltStrike = -1
        bolt.isEnabled = false
        if skyFlashing {
            sky.model?.materials = skyNormalMaterial.map { [$0] } ?? []
            cloudSky.model?.materials = cloudNormalMaterial.map { [$0] } ?? []
        }
        skyFlashing = false
    }

    /// Lightning: the flash lights the sky, the sun light and (as a white veil on the screen) everything; the thunder follows after the
    /// distance of the strike divided by the speed of sound.
    func updateStorm(dt: Double) {
        guard stormOn else { return }
        stormClock += dt
        let flash = Thunderstorm.flash(at: stormClock)
        if abs(flash - lastFlash) > 0.01 || (flash == 0 && lastFlash != 0) {
            lastFlash = flash
            model.flash = Double(flash)
            sun.light.intensity = currentSunIntensity(flash: flash)
            let shouldFlash = flash > 0.25
            if shouldFlash != skyFlashing, let skyFlashMaterial, let skyNormalMaterial {
                skyFlashing = shouldFlash
                sky.model?.materials = [shouldFlash ? skyFlashMaterial : skyNormalMaterial]
                if let cloudFlashMaterial, let cloudNormalMaterial { cloudSky.model?.materials = [shouldFlash ? cloudFlashMaterial : cloudNormalMaterial] }
            }
        }
        updateBolt(flash: flash)
        while true {
            let strike = Thunderstorm.strike(index: nextStrike)
            guard strike.time <= stormClock else { break }
            pendingThunder.append((strike.time + strike.thunderDelay, strike.distance))
            nextStrike += 1
        }
        while let due = pendingThunder.first(where: { $0.time <= stormClock }) {
            pendingThunder.removeAll { $0.time == due.time }
            let distance = due.distance
            Task.detached(priority: .utility) {
                let samples = Thunderstorm.thunder(distance: distance)
                await self.sound.play(samples)
            }
        }
    }

    /// The bolt of the strike that is flashing: a jagged ribbon from 1.8 km up to the ground, standing where the strike hit (the distance of
    /// the strike, at its bearing from where the rider was looking when it began) and turned towards the camera. Shown while the flash is on.
    private func updateBolt(flash: Float) {
        let around = Int((stormClock - Thunderstorm.firstStrike) / Thunderstorm.spacing)
        var active = -1
        for index in max(around - 1, 0)...max(around + 1, 0) {
            let strike = Thunderstorm.strike(index: index)
            if stormClock >= strike.time && stormClock < strike.time + 1.5 { active = index }
        }
        guard active >= 0, flash > 0.15 else {
            bolt.isEnabled = false
            return
        }
        if active != boltStrike {
            boltStrike = active
            let strike = Thunderstorm.strike(index: active)
            let cameraPosition = camera.position(relativeTo: root)
            let forward = camera.convert(direction: SIMD3<Float>(0, 0, -1), to: root)
            let heading = atan2(Double(forward.x), Double(-forward.z))             // 0 = north
            let angle = heading + strike.bearing
            let distance = min(max(strike.distance, 1200), 6000)
            let base = SIMD3<Float>(cameraPosition.x + Float(sin(angle) * distance), cameraPosition.y - 40, cameraPosition.z - Float(cos(angle) * distance))
            let mesh = LightningBolt.build(seed: UInt64(active) &+ 101, height: 1900, width: Float(distance) * 0.006 + 4)
            guard let resource = try? MeshResource.generate(from: [descriptor(mesh, name: "bolt")]) else { return }
            var material = UnlitMaterial()
            material.color = .init(tint: UIColor(red: 0.92, green: 0.95, blue: 1, alpha: 1))
            material.faceCulling = .none
            bolt.model = ModelComponent(mesh: resource, materials: [material])
            bolt.look(at: SIMD3<Float>(cameraPosition.x, base.y, cameraPosition.z), from: base, relativeTo: nil)
        }
        bolt.isEnabled = true
    }

    /// The clouds drift: the cloud dome turns slowly about the vertical axis (about 0.03 degrees a second, 50 degrees in half an hour;
    /// faster in a storm). The sun is part of the other dome, so it stays where it is.
    func updateClouds(dt: Double) {
        guard cloudSky.isEnabled else { return }
        let speed = model.settings.weather.hasLightning ? 0.0012 : 0.0005
        cloudAngle = (cloudAngle + dt * speed).truncatingRemainder(dividingBy: 2 * .pi)
        cloudSky.orientation = simd_quatf(angle: Float(cloudAngle), axis: SIMD3<Float>(0, 1, 0))
        if cloudGraph != nil, abs(cloudAngle - cloudSunAngle) > 0.02, model.settings.cloudDetail, let environment { drawClouds(environment) }
    }

    /// Gives the cloud dome its drawn clouds, as soon as their material is loaded.
    func drawClouds(_ environment: LiveEnvironment) {
        guard let cloudGraph, let cloudPattern else { return loadCloudGraph() }
        guard cloudProblem == nil else { return }
        let look = CloudLook(environment: environment)
        // The dome turns with the wind, the sun does not.
        cloudSunAngle = cloudAngle
        let sun = simd_quatf(angle: Float(-cloudAngle), axis: SIMD3<Float>(0, 1, 0)).act(look.sun)
        func material(flash: Float) throws -> ShaderGraphMaterial {
            var material = cloudGraph
            func set(_ input: CloudGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
            try set(.pattern, .textureResource(cloudPattern))
            try set(.limit, .float(look.limit))
            try set(.thick, .float(look.thick))
            try set(.lit, .simd3Float(look.lit))
            try set(.shade, .simd3Float(look.shade))
            try set(.rim, .simd3Float(look.rim))
            try set(.sun, .simd3Float(sun))
            try set(.flash, .float(flash))
            return material
        }
        do {
            let normal = try material(flash: 0), lightning = try material(flash: 0.8)
            cloudNormalMaterial = normal
            cloudFlashMaterial = lightning
            cloudSky.model?.materials = [skyFlashing ? lightning : normal]
        } catch { cloudProblem = String(describing: error) }
    }

    private func loadCloudGraph() {
        guard cloudGraph == nil, !cloudLoading, cloudProblem == nil else { return }
        cloudLoading = true
        Task {
            do {
                let pixels = await Task.detached { CloudDetail.pattern }.value
                let graph = try await ShaderGraphMaterial(named: CloudGraph.materialPath, from: Data(CloudGraph.usda().utf8))
                cloudPattern = try makeTexture(rgba: pixels, width: CloudDetail.size, height: CloudDetail.size, mipmaps: true, isData: true)
                cloudGraph = graph
            } catch { cloudProblem = String(describing: error) }
            cloudLoading = false
            if let environment, cloudSky.isEnabled, model.settings.cloudDetail { drawClouds(environment) }
        }
    }

    func updatePrecipitation(dt: Double) {
        guard precipitationKind != .none, !precipitationTiles.isEmpty else { return }
        if precipitationKind == .rain, isShown { sound.setRain(true) }       // (leaving the tab had stopped it)
        precipitationClock += dt
        let origins = PrecipitationMesh.tileOrigins(camera: camera.position(relativeTo: root), time: precipitationClock,
                                                    fallSpeed: precipitationKind.fallSpeed, sway: precipitationKind.sway)
        for (tile, origin) in zip(precipitationTiles, origins) { tile.position = origin }
    }

    func configureLeaves() {
        for tile in leafTiles { tile.removeFromParent() }
        leafTiles = []
        leafKinds = []
        guard model.settings.fallingLeaves, let environment, environment.season == .autumn || environment.season == .spring else { return }
        let petals = environment.season == .spring
        guard let leafGraph = leafGraphs[petals] else { return loadLeafGraph(petals: petals) }
        do {
            var material = leafGraph
            let colours = try makeTexture(rgba: Array(colourTable(environment).prefix(ObjectPalette.count * 4)), width: ObjectPalette.count, height: 1, mipmaps: false)
            try material.setParameter(name: LeafGraph.coloursInput, value: .textureResource(colours))
            material.faceCulling = .none
            for kind in FallingLeaves.Kind.allCases where leafMeshes[kind] == nil { leafMeshes[kind] = try MeshResource.generate(from: [descriptor(FallingLeaves.mesh(kind), name: "leaves")]) }
            guard let mesh = leafMeshes[petals ? .white : .leaves] else { return }
            leafKinds = Array(repeating: petals ? .white : .leaves, count: 12)
            leafTiles = (0..<12).map { _ in
                let tile = ModelEntity(mesh: mesh, materials: [material])
                tile.isEnabled = false
                leavesRoot.addChild(tile)
                return tile
            }
        } catch { leafProblem = String(describing: error) }
    }

    // MARK: Drifting snow and whirling leaves

    func clearRoadBits() {
        for entity in driftEntities + whirlEntities { entity.removeFromParent() }
        driftEntities = []
        whirlEntities = []
        driftMaterials = []
        whirlMaterials = []
        drift.reset()
        whirl.reset()
        driftCheck = 0
        whirlCheck = 0
    }

    func updateDrift(dt: Double) {
        guard model.settings.snowDrift, let route, let environment, let frame else { return }
        driftCheck -= dt
        if driftCheck <= 0 {
            driftCheck = 0.7
            let p = route.point(at: distance + 15), land = landCover?.landClass(east: p.x, north: p.y) ?? .unknown
            driftOpen = land != .forest && land != .urban && tunnelDark < 0.1
        }
        let amount = SnowDrift.amount(altitude: lastGround, snowLine: environment.snowLine, treeline: SeasonRules.treeline(latitude: frame.origin.latitude), precipitation: precipitationKind, isOpen: driftOpen)
        guard amount > 0 || drift.streaks.contains(where: \.isAlive) else { return }
        drift.step(dt, rider: distance, amount: amount)
        if driftMaterials.isEmpty {
            guard let texture = try? makeTexture(rgba: SnowDrift.pixels(light: SunLight.unlitFactor(elevation: environment.sunElevation)), width: SnowDrift.columns, height: SnowDrift.rows, mipmaps: true, alpha: true) else { return }
            driftMaterials = (1...10).map { step in
                var material = seeThrough(texture)
                material.blending = .transparent(opacity: .init(floatLiteral: Float(step) / 10 * 0.85))
                return material
            }
        }
        while driftEntities.count < drift.streaks.count {
            let entity = ModelEntity(mesh: .generatePlane(width: 1, depth: 1))
            entity.components.set(DynamicLightShadowComponent(castsShadow: false))
            entity.isEnabled = false
            root.addChild(entity)
            driftEntities.append(entity)
        }
        let keptGround = lastGround
        for (streak, entity) in zip(drift.streaks, driftEntities) {
            let step = Int((streak.opacity * 10).rounded())
            guard step > 0, streak.along > 0, streak.along < route.totalMeters else { if entity.isEnabled { entity.isEnabled = false }; continue }
            let t = route.tangent(at: streak.along), across = SIMD2(t.y, -t.x), way = simd_normalize(across + t * SnowDrift.slant)
            func ground(_ back: Double) -> SIMD3<Float> {
                let p = route.point(at: streak.along) + across * streak.across + way * back
                return SIMD3(Float(p.x), Float(roadHeight(east: p.x, north: p.y, at: streak.along)), Float(-p.y))
            }
            // (Along the wind, on the slope of the ground.)
            let half = Double(streak.length) / 2, a = ground(-half), b = ground(half), run = simd_normalize(b - a)
            entity.position = (a + b) / 2 + SIMD3(0, streak.up + Float(surfaces.lift(at: streak.along)), 0)
            let right = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), run))
            entity.orientation = simd_quatf(simd_float3x3(run, simd_cross(right, run) * -1, simd_cross(run, simd_cross(right, run) * -1)))
            entity.scale = SIMD3(streak.length, 1, streak.width)
            entity.model?.materials = [driftMaterials[min(step, 10) - 1]]
            if !entity.isEnabled { entity.isEnabled = true }
        }
        lastGround = keptGround
    }

    func updateWhirl(meters: Double, dt: Double) {
        guard model.settings.leafWhirl, let environment, environment.season == .autumn, model.sport == .cycling else { return }
        whirlCheck -= dt
        if whirlCheck <= 0 {
            whirlCheck = 0.3
            whirlTrees = leafTrees.values.joined().count { LeafWhirl.isNear($0.foot, rider.position) }
        }
        let wheel = rider.position + rider.orientation.act(SIMD3(0, 0, RiderMesh.rearAxle.z))
        whirl.step(dt, meters: meters, speed: model.speedKmh / 3.6, amount: tunnelDark > 0.1 ? 0 : LeafWhirl.amount(season: .autumn, precipitation: precipitationKind, trees: whirlTrees), wheel: wheel, forward: rider.orientation.act(SIMD3(0, 0, -1)))
        guard !whirl.leaves.isEmpty else { return }
        if whirlMaterials.isEmpty {
            let table = colourTable(environment)
            whirlMaterials = LeafWhirl.colours.map { index in
                var material = UnlitMaterial(color: UIColor(red: CGFloat(table[index * 4]) / 255, green: CGFloat(table[index * 4 + 1]) / 255, blue: CGFloat(table[index * 4 + 2]) / 255, alpha: 1))
                material.faceCulling = .none
                return material
            }
        }
        while whirlEntities.count < whirl.leaves.count {
            let entity = ModelEntity(mesh: .generatePlane(width: 1, depth: 0.7))
            entity.components.set(DynamicLightShadowComponent(castsShadow: false))
            root.addChild(entity)
            whirlEntities.append(entity)
        }
        for (leaf, entity) in zip(whirl.leaves, whirlEntities) {
            if entity.isEnabled != leaf.isAlive { entity.isEnabled = leaf.isAlive }
            guard leaf.isAlive else { continue }
            entity.position = leaf.position
            entity.orientation = leaf.orientation
            entity.scale = SIMD3(repeating: max(leaf.size, 0.001))
            entity.model?.materials = [whirlMaterials[leaf.colour]]
        }
    }

    /// Joins the tracks of the pieces of the map around the rider, on another thread.
    private func updateTracks() {
        guard let route, let sampler, !railBuilding else { return }
        let pieces = Set(OSMDetails.indices(route: route, from: distance - 1500, to: distance + 3000).filter { osmDetailData[$0] != nil })
        guard pieces != railPieces else { return }
        railPieces = pieces
        let data = pieces.sorted().compactMap { osmDetailData[$0] }, lines = data.flatMap(\.railways), tunnels = data.flatMap(\.tunnels), bridges = data.flatMap(\.bridges)
        guard !lines.isEmpty else { (railPaths, railCrossings) = ([], []); return }
        railBuilding = true
        let serial = courseSerial
        Task {
            let found = await Task.detached(priority: .utility) {
                (RailTraffic.paths(railways: lines, route: route, tunnels: tunnels, bridges: bridges) { sampler.height(east: $0, north: $1) }, LevelCrossingMesh.crossings(railways: lines, route: route))
            }.value
            railBuilding = false
            guard serial == courseSerial else { return }
            (railPaths, railCrossings) = found
        }
    }

    /// Barriers at the crossings near the rider that the fine terrain is there for.
    private func updateGates() {
        guard let route, let sampler else { return }
        for k in gates.indices.reversed() where abs(gates[k].crossing.along - distance) > 1700 { for part in gates.remove(at: k).parts { part.removeFromParent() } }
        for crossing in railCrossings where !gates.contains(where: { abs($0.crossing.along - crossing.along) < 40 }) && crossing.along > distance - 300 && crossing.along < distance + 1400 && !surfaces.isPath(at: crossing.along) {
            let width = surfaces.width(at: crossing.along), arms = CrossingGate.arms(crossing, route: route, roadWidth: width) { sampler.nearHeight(east: $0, north: $1) }
            guard arms.count == 2, let post = try? MeshResource.generate(from: [figureDescriptor(CrossingGate.postMesh(), name: "barrier post")]),
                  let pole = try? MeshResource.generate(from: [figureDescriptor(CrossingGate.armMesh(length: arms[0].length), name: "barrier")]) else { continue }
            var gate = Gate(crossing: crossing, parts: [], arms: [], lamps: [])
            for arm in arms {
                guard let foot = vehicle(post), let entity = vehicle(pole) else { continue }
                foot.position = arm.foot
                entity.position = CrossingGate.pivotPlace(arm)
                entity.orientation = CrossingGate.turn(arm, closed: 0)
                gate.parts += [foot, entity]
                gate.arms.append((entity, arm))
            }
            let red = UnlitMaterial(color: UIColor(red: 1, green: 0.12, blue: 0.08, alpha: 1))
            for place in LevelCrossingMesh.lamps(crossing, route: route, roadWidth: width, heightAt: { sampler.nearHeight(east: $0, north: $1) }) {
                let lamp = ModelEntity(mesh: .generatePlane(width: 0.17, height: 0.17, cornerRadius: 0.085), materials: [red])
                lamp.position = place.position
                lamp.orientation = simd_quatf(angle: place.yaw, axis: [0, 1, 0])
                lamp.isEnabled = false
                sceneryRoot.addChild(lamp)
                gate.parts.append(lamp)
                gate.lamps.append(lamp)
            }
            gates.append(gate)
        }
    }

    func updateTrains(dt: Double) {
        guard model.settings.trains, let route, let sampler else { return }
        trainCheck -= dt
        trainWait -= dt
        if trainCheck <= 0 {
            trainCheck = 1
            updateTracks()
            updateGates()
            if train == nil, trainWait <= 0, !railPaths.isEmpty {
                trainCount += 1
                // (By turns in both directions, and on both tracks of a line with two.)
                let path = railPaths[trainCount % railPaths.count]
                train = RailTraffic.train(on: path, isBack: trainCount / railPaths.count % 2 == 1, route: route, distance: distance, riderSpeed: model.speedKmh / 3.6)
                trainTime = 0
                if train != nil, trainMeshes == nil, let first = try? MeshResource.generate(from: [figureDescriptor(RailTraffic.mesh(isFirst: true), name: "cab car")]),
                   let other = try? MeshResource.generate(from: [figureDescriptor(RailTraffic.mesh(isFirst: false), name: "carriage")]) { trainMeshes = (first, other) }
                if train != nil, let trainMeshes {
                    trainEntities = (0..<RailTraffic.carriages).compactMap { k in
                        let isEnd = k == 0 || k == RailTraffic.carriages - 1, entity = vehicle(isEnd ? trainMeshes.first : trainMeshes.other)
                        if k == 0, let entity { addHeadlights(RailTraffic.lamps, to: entity) }
                        entity?.isEnabled = false
                        return entity
                    }
                }
            }
        }
        if let train {
            trainTime += dt
            for (k, entity) in trainEntities.enumerated() {
                let pose = RailTraffic.pose(train, carriage: k, at: trainTime) { sampler.height(east: $0, north: $1) }
                let shows = (pose?.clear ?? 0) > 0.005
                if entity.isEnabled != shows { entity.isEnabled = shows }
                guard shows, let pose else { continue }
                entity.position = pose.position
                entity.orientation = pose.orientation
                setClear(entity, pose.clear)
            }
            if train.isGone(at: trainTime) {
                removeTrain()
                trainWait = 45
            }
        }
        for k in gates.indices {
            var state = CrossingGate.State.open
            if let train, let place = train.path.nearest(to: gates[k].crossing.position, within: 12) {
                let passing = train.passes(place, at: trainTime)
                state = CrossingGate.state(front: passing.front, end: passing.end)
            }
            if state != gates[k].state {
                gates[k].state = state
                for (entity, arm) in gates[k].arms { entity.orientation = CrossingGate.turn(arm, closed: state.closed) }
            }
            let shining = CrossingGate.light(time: trainTime)
            for (n, lamp) in gates[k].lamps.enumerated() {
                let on = state.isBlinking && n % 2 == shining
                if lamp.isEnabled != on { lamp.isEnabled = on }
            }
        }
    }

    // MARK: Glints on snow, snow that slides off trees

    func configureGlints(_ environment: LiveEnvironment) {
        glints.isEnabled = false
        glints.model = nil
        (glintPlace, glintCount, glintOpen, glintWanted, glintStep, glintCheck) = (nil, 0, 0, 0, -1, 0)
        glintsShine = model.settings.snowGlints && SnowGlints.shine(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation)
        guard glintsShine, glintGraph == nil, glintProblem == nil, !glintLoading else { return }
        glintLoading = true
        Task {
            do {
                var material = try await ShaderGraphMaterial(named: SnowGlintGraph.materialPath, from: Data(SnowGlintGraph.usda().utf8))
                material.writesDepth = false
                material.faceCulling = .none
                glintGraph = material
            } catch { glintProblem = String(describing: error) }
            glintLoading = false
        }
    }

    func updateGlints(dt: Double) {
        guard glintsShine, var material = glintGraph, let route, let sampler, let environment else { return }
        let sun = environment.sunDirection, eye = camera.position(relativeTo: root)
        // Not in the shade of a mountain, and not in a tunnel. (Between trees there is always some sun.)
        glintCheck -= dt
        if glintCheck <= 0 {
            glintCheck = 0.4
            glintWanted = tunnelDark > 0.1 ? 0 : SunGlare.open(eye: SIMD3<Double>(eye), direction: SIMD3<Double>(sun), heightAt: { sampler.height(east: $0, north: $1) }, isWood: { _, _ in false })
        }
        glintOpen += (glintWanted - glintOpen) * Float(min(dt * 3, 1))
        let step = Int((glintOpen * 12).rounded())
        glints.isEnabled = glints.model != nil && step > 0
        if step != glintStep, step > 0 {
            glintStep = step
            let flat = simd_normalize(SIMD2(sun.x, sun.z) + SIMD2(1e-6, 0))
            do {
                try material.setParameter(name: SnowGlintGraph.Input.light.rawValue, value: .float(Float(step) / 12 * 2.5))
                try material.setParameter(name: SnowGlintGraph.Input.sunEast.rawValue, value: .float(flat.x))
                try material.setParameter(name: SnowGlintGraph.Input.sunSouth.rawValue, value: .float(flat.y))
                glintGraph = material
                if glints.model != nil { glints.model?.materials = [material] }
            } catch { glintProblem = String(describing: error) }
        }
        let here = distance
        if glintsBuilding { return }
        if let glintPlace, abs(glintPlace - here) < SnowGlints.renew, glintTiles == tilesArrived { return }
        guard let landCover else { return }
        glintPlace = here
        glintTiles = tilesArrived
        glintsBuilding = true
        let started = generation, serial = courseSerial, way = surfaces, snowLine = environment.snowLine
        Task {
            let (mesh, count) = await Task.detached(priority: .utility) {
                let spots = SnowGlints.spots(route: route, at: here, snowLine: snowLine, halfWidth: { way.width(at: $0) / 2 }, isOpen: { [.meadow, .farmland, .scrub, .unknown, .glacier].contains(landCover.landClass(east: $0, north: $1)) },
                                             heightAt: { east, north in sampler.nearHeight(east: east, north: north).map { $0 - way.trench(route: route, east: east, north: north) } })
                return (SnowGlints.mesh(spots), spots.count)
            }.value
            glintsBuilding = false
            guard started == generation, serial == courseSerial, glintsShine else { return }
            glintCount = count
            guard !mesh.isEmpty, let resource = try? await MeshResource(from: [descriptor(mesh, name: "glints")]), started == generation, serial == courseSerial, glintsShine, let current = glintGraph else {
                if mesh.isEmpty { glints.model = nil }
                return
            }
            glints.model = ModelComponent(mesh: resource, materials: [current])
            glints.components.set(DynamicLightShadowComponent(castsShadow: false))
        }
    }

    func updateSnowSlides(dt: Double) {
        slideSnow.advance(dt)
        guard model.settings.snowSlides, tunnelDark < 0.1, SnowSlides.canFall(precipitation: precipitationKind), !snowTrees.isEmpty else { return }
        for k in snowTrees.keys where chunks[k] == nil { snowTrees[k] = nil }
        for place in slides.step(dt, rider: rider.position, forward: rider.orientation.act(SIMD3(0, 0, -1)), trees: { snowTrees.values.flatMap { $0 } }) { slideSnow.fall(at: place) }
    }

    func configureMist() {
        mistMaterial = nil
        mistPlace = nil
        mist.isEnabled = false
        guard model.settings.valleyMist, let environment else { return }
        let amount = ValleyMist.strength(sunElevation: environment.sunElevation, sunAzimuth: environment.sunAzimuth, sky: environment.sky, precipitation: model.settings.weather.precipitation)
        guard amount > 0.02 else { return }
        guard let mistGraph else {
            guard !mistLoading, mistProblem == nil else { return }
            mistLoading = true
            Task {
                do { self.mistGraph = try await ShaderGraphMaterial(named: MistGraph.materialPath, from: Data(MistGraph.usda().utf8)) } catch { mistProblem = String(describing: error) }
                mistLoading = false
                if self.mistGraph != nil { configureMist() }
            }
            return
        }
        do {
            var material = mistGraph
            let colour = ValleyMist.colour(horizon: SkyBaker.horizonColor(sunElevation: environment.sunElevation, sky: environment.sky), light: max(SunLight.unlitFactor(elevation: environment.sunElevation), 0.35))
            try material.setParameter(name: MistGraph.Input.colour.rawValue, value: .color(CGColor(srgbRed: CGFloat(colour.x), green: CGFloat(colour.y), blue: CGFloat(colour.z), alpha: 1)))
            try material.setParameter(name: MistGraph.Input.strength.rawValue, value: .float(amount))
            material.writesDepth = false
            material.faceCulling = .none
            mistMaterial = material
        } catch { mistProblem = String(describing: error) }
    }

    /// Makes the sheets for the place of the rider, again after some way or when more of the terrain is known.
    func updateMist() {
        guard let mistMaterial, let route, let sampler, !mistBuilding else { return }
        let here = route.point(at: distance)
        if let mistPlace, simd_distance(mistPlace, here) < ValleyMist.renew, tilesArrived < mistTiles + 12 { return }
        mistPlace = here
        mistTiles = tilesArrived
        mistBuilding = true
        let started = generation, serial = courseSerial
        Task {
            let mesh = await Task.detached(priority: .utility) { ValleyMist.mesh(around: here) { sampler.height(east: $0, north: $1, zoom: 12) ?? sampler.height(east: $0, north: $1, zoom: 10) } }.value
            mistBuilding = false
            guard started == generation, serial == courseSerial, !mesh.isEmpty, let resource = try? await MeshResource(from: [descriptor(mesh, name: "mist")]) else { return }
            mist.model = ModelComponent(mesh: resource, materials: [mistMaterial])
            mist.components.set(DynamicLightShadowComponent(castsShadow: false))
            mist.isEnabled = true
        }
    }

    // MARK: Smoke

    var smokeAmount: Float {
        guard model.settings.chimneySmoke, let environment else { return 0 }
        return ChimneySmoke.strength(season: environment.season, sunElevation: environment.sunElevation, precipitation: model.settings.weather.precipitation)
    }

    func configureSmoke() {
        smokeMaterial = nil
        let amount = smokeAmount
        if amount > 0, let environment {
            guard let smokeGraph else { return loadSmokeGraph() }
            do {
                var material = smokeGraph
                let sky = environment.sky, light = CGFloat(0.9 * SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation)))
                func set(_ input: SmokeGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
                try set(.colour, .color(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!, components: [light, light, light * 1.03, 1])!))
                try set(.strength, .float(amount))
                try set(.fogLength, .float(sky.hasObjectHaze ? Float(sky.hazeLength) : 5000))
                material.writesDepth = false
                material.faceCulling = .none
                smokeMaterial = material
            } catch { smokeProblem = String(describing: error) }
        }
        for entity in detailSmoke.values { show(smokeOf: entity) }
    }

    func show(smokeOf entity: ModelEntity) {
        entity.isEnabled = smokeMaterial != nil
        if let smokeMaterial { entity.model?.materials = [smokeMaterial] }
    }

    private func loadSmokeGraph() {
        guard !smokeLoading, smokeProblem == nil else { return }
        smokeLoading = true
        Task {
            do { smokeGraph = try await ShaderGraphMaterial(named: SmokeGraph.materialPath, from: Data(SmokeGraph.usda().utf8)) } catch { smokeProblem = String(describing: error) }
            smokeLoading = false
            if smokeGraph != nil { configureSmoke() }
        }
    }

    private func loadLeafGraph(petals: Bool) {
        guard !leafLoading, leafProblem == nil else { return }
        leafLoading = true
        Task {
            do { leafGraphs[petals] = try await ShaderGraphMaterial(named: LeafGraph.materialPath, from: Data(LeafGraph.usda(petals: petals).utf8)) } catch { leafProblem = String(describing: error) }
            leafLoading = false
            if leafProblem == nil { configureLeaves() }
        }
    }

    /// Moves the leaves down; twice a second it is looked up again where trees are close by.
    func updateLeaves(dt: Double) {
        guard !leafTiles.isEmpty else { return }
        leafClock += dt
        leafCheck -= dt
        let place = camera.position(relativeTo: root), origins = PrecipitationMesh.tileOrigins(camera: place, time: leafClock, fallSpeed: FallingLeaves.fallSpeed)
        // (A tile that has gone round to another place has to be looked up at once.)
        if leafCheck <= 0 || zip(leafTiles, origins).contains(where: { simd_distance($0.position, $1) > 1 }) {
            leafCheck = 0.5
            for k in leafTrees.keys where chunks[k] == nil { leafTrees[k] = nil }
            let near = leafTrees.values.joined().filter { abs($0.foot.x - place.x) < 40 && abs($0.foot.z - place.z) < 40 }
            for (k, kind) in FallingLeaves.shown(origins: origins, trees: near).enumerated() where k < leafTiles.count {
                leafTiles[k].isEnabled = kind != nil && tunnelDark < 0.5
                if let kind, kind != leafKinds[k], let mesh = leafMeshes[kind] {
                    leafTiles[k].model?.mesh = mesh
                    leafKinds[k] = kind
                }
            }
        }
        for (tile, origin) in zip(leafTiles, origins) { tile.position = origin }
    }
}
