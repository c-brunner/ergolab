// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: animals, boats, hikers and the people at the finish.
extension PlaygroundScene {
    // MARK: Boats and herds

    /// Makes the reeds around the rider again after some way or when the water has changed.
    func updateReeds() {
        guard let route, let sampler, let environment, let objectMaterial, !reedsBuilding, !(reedBanks.isEmpty && reeds == nil) else { return }
        let here = route.point(at: distance)
        if let reedPlace, simd_distance(reedPlace, here) < ReedBelt.renew { return }
        reedPlace = here
        reedsBuilding = true
        let banks = reedBanks.keys.sorted().flatMap { reedBanks[$0] ?? [] }, season = environment.season, started = generation, serial = courseSerial
        Task {
            let (mesh, blades) = await Task.detached(priority: .utility) {
                ReedBelt.belt(ReedBelt.useful(banks), around: here, season: season, heightAt: { sampler.height(east: $0, north: $1) }, wayDistance: { route.distanceToRoute(east: $0, north: $1) })
            }.value
            reedsBuilding = false
            guard started == generation, serial == courseSerial else { return }
            var next: ModelEntity?
            // (The material of the trees moves them in the wind.)
            var shape = descriptor(mesh, name: "reeds", shaded: true, receives: true)
            let swaying = model.settings.reedsSway ? plantMaterial(band: -1) : nil
            if swaying != nil { shape.textureCoordinates = MeshBuffers.TextureCoordinates(ReedBelt.swaying(mesh, blades: blades)) }
            if !mesh.isEmpty, let resource = try? await MeshResource(from: [shape]) { next = ModelEntity(mesh: resource, materials: [swaying ?? objectMaterial]) }
            guard started == generation, serial == courseSerial else { return }
            reeds?.removeFromParent()
            reeds = next
            reedTriangles = mesh.triangleCount
            guard let next else { return }
            sceneryRoot.addChild(next)
            registerHaze(next, kind: swaying == nil ? .palette : .plants)
        }
    }

    func clearBoats() {
        for list in boats.values { for one in list { one.entity.removeFromParent(); one.wake?.removeFromParent() } }
        boats = [:]
        wakeMaterial = nil
        boatMeshes = [:]
        wakeMeshes = [:]
        boatCheck = 0
    }

    func updateBoats(dt: Double) {
        boatCheck -= dt
        if boatCheck <= 0, let environment, let material = figureMaterial {
            boatCheck = 2
            let isFair = model.settings.boats && LakeBoats.sail(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation, season: environment.season)
            // (The same lake comes with more than one window: every boat only once.)
            var taken = Set<SIMD2<Int>>(), wanted: [Int: [LakeBoats.Boat]] = [:]
            if isFair { for k in lakeBoats.keys.sorted() { wanted[k] = lakeBoats[k]?.filter { taken.insert($0.cell).inserted } } }
            for (k, list) in boats where list.map(\.boat) != wanted[k] { for one in list { one.entity.removeFromParent(); one.wake?.removeFromParent() }; boats[k] = nil }
            if isFair, model.settings.boatWakes, wakeMaterial == nil, let texture = try? makeTexture(rgba: BoatWake.pixels(light: SunLight.unlitFactor(elevation: environment.sunElevation)), width: BoatWake.columns, height: BoatWake.rows, mipmaps: true, alpha: true) { wakeMaterial = seeThrough(texture) }
            for (k, list) in wanted where boats[k] == nil && !list.isEmpty {
                func part(_ mesh: @autoclosure () -> MeshData, _ name: String) -> ModelEntity? {
                    if boatMeshes[name] == nil { boatMeshes[name] = try? MeshResource.generate(from: [figureDescriptor(mesh(), name: name)]) }
                    guard let resource = boatMeshes[name] else { return nil }
                    let entity = ModelEntity(mesh: resource, materials: [material])
                    entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                    return entity
                }
                guard let sloop = part(LakeBoats.mesh(.sailing), "sloop"), let rower = part(LakeBoats.mesh(.rowing), "rowing boat"), let right = part(LakeBoats.oarMesh(side: 1), "oar 1"), let left = part(LakeBoats.oarMesh(side: -1), "oar -1") else { continue }
                boats[k] = list.map { boat in
                    let entity = (boat.kind == .sailing ? sloop : rower).clone(recursive: false)
                    var oars: [ModelEntity] = []
                    if boat.kind == .rowing {
                        oars = [left.clone(recursive: false), right.clone(recursive: false)]
                        for (oar, side) in zip(oars, [Float(-1), 1]) { oar.position = LakeBoats.oarPlace(side: side); entity.addChild(oar) }
                    }
                    sceneryRoot.addChild(entity)
                    var wake: ModelEntity?
                    if let wakeMaterial, let mesh = wakeMeshes[k]?[boat.cell] ?? (try? MeshResource.generate(from: [descriptor(BoatWake.mesh(boat), name: "wake")])) {
                        let made = ModelEntity(mesh: mesh, materials: [wakeMaterial])
                        made.position = boat.centre + SIMD3(0, BoatWake.lift, 0)
                        made.components.set(DynamicLightShadowComponent(castsShadow: false))
                        sceneryRoot.addChild(made)
                        wake = made
                    }
                    return (entity, oars, wake, boat)
                }
            }
        }
        for one in boats.values.joined() {
            let pose = LakeBoats.pose(one.boat, time: birdClock)
            one.entity.isEnabled = simd_distance(pose.position, camera.position) < 1500
            one.wake?.isEnabled = one.entity.isEnabled
            guard one.entity.isEnabled else { continue }
            one.entity.position = pose.position
            one.entity.orientation = pose.orientation
            one.wake?.orientation = BoatWake.turn(one.boat, time: birdClock)
            let stroke = LakeBoats.stroke(time: birdClock + Double(one.boat.start))
            for (oar, side) in zip(one.oars, [Float(-1), 1]) { oar.orientation = simd_quatf(angle: stroke * side, axis: [0, 1, 0]) }
        }
    }

    func removeHerd(_ k: Int) {
        for one in beasts.removeValue(forKey: k) ?? [] { one.body.removeFromParent() }
    }

    func clearHerds() {
        for k in Array(beasts.keys) { removeHerd(k) }
        herds = [:]
        herdMeshes = []
        herdCheck = 0
    }

    /// The animals of the chunks that are drawn in full move; in the others they are part of the mesh.
    func updateHerds(dt: Double) {
        herdClock += dt
        herdCheck -= dt
        if herdCheck <= 0, let objectMaterial, let sampler {
            herdCheck = 0.5
            func isShown(_ k: Int) -> Bool { chunks[k] != nil && chunkPlants[k]?.near?.isEnabled == true }
            for k in Array(herds.keys) where chunks[k] == nil { herds[k] = nil }
            for k in Array(beasts.keys) where herds[k] == nil || !isShown(k) { removeHerd(k) }
            let isFogged = environment?.sky.hasObjectHaze == true && !hazeObjectMaterials.isEmpty
            func material(_ band: Int) -> any Material { isFogged ? hazeObjectMaterials[min(band, hazeObjectMaterials.count - 1)] : objectMaterial }
            func part(_ mesh: MeshResource) -> ModelEntity {
                let entity = ModelEntity(mesh: mesh, materials: [objectMaterial])
                if shadowShare > 0 { entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: surfacesLit ? skyLight : noEnvironment)) }
                return entity
            }
            for (k, animals) in herds where beasts[k] == nil && isShown(k) {
                if herdMeshes.isEmpty {
                    herdMeshes = (0..<HerdLife.looks).compactMap { look in
                        let parts = HerdLife.meshes(look: look)
                        let made = [parts.body, parts.head, parts.leg].compactMap { try? MeshResource.generate(from: [descriptor($0, name: "animal \(look)", shaded: true, receives: true)]) }
                        return made.count == 3 ? (made[0], made[1], made[2]) : nil
                    }
                }
                guard herdMeshes.count == HerdLife.looks else { break }
                beasts[k] = animals.map { animal in
                    let meshes = herdMeshes[HerdLife.look(animal)], body = part(meshes.body), head = part(meshes.head)
                    head.position = HerdLife.neck(isCow: animal.isCow)
                    body.addChild(head)
                    let legs = HerdLife.legs(isCow: animal.isCow).map { leg in
                        let entity = part(meshes.leg)
                        entity.position = leg.place
                        body.addChild(entity)
                        return entity
                    }
                    sceneryRoot.addChild(body)
                    return Beast(body: body, head: head, legs: legs, animal: animal, ground: sampler.height(east: Double(animal.foot.x), north: Double(-animal.foot.z)) ?? .nan, band: -1)
                }
            }
            if isFogged {
                let place = rider.position(relativeTo: sceneryRoot)
                for (k, list) in beasts {
                    for (n, one) in list.enumerated() {
                        let band = SkyConditions.hazeBand(distance: Double(simd_distance(one.animal.foot, place)))
                        guard band != one.band else { continue }
                        beasts[k]?[n].band = band
                        for entity in [one.body, one.head] + one.legs { entity.model?.materials = [material(band)] }
                    }
                }
            }
        }
        guard let sampler else { return }
        for one in beasts.values.joined() {
            let pose = HerdLife.pose(one.animal, time: herdClock), east = Double(one.animal.foot.x) + pose.offset.x, north = Double(-one.animal.foot.z) + pose.offset.y
            let rise = Float((sampler.height(east: east, north: north) ?? one.ground) - one.ground)
            one.body.position = SIMD3(Float(east), one.animal.foot.y + (rise.isFinite ? rise : 0), Float(-north))
            one.body.orientation = simd_quatf(angle: -pose.turn, axis: [0, 1, 0])
            one.head.orientation = simd_quatf(angle: pose.head, axis: [0, 0, 1])
            for (leg, spec) in zip(one.legs, HerdLife.legs(isCow: one.animal.isCow)) { leg.orientation = simd_quatf(angle: pose.stride * spec.side, axis: [0, 0, 1]) }
        }
    }

    // MARK: Hikers, marmots and chamois

    func clearTrailLife() {
        for entity in hikerEntities.values.joined() { entity.removeFromParent() }
        hikerEntities = [:]
        hikerSides = [:]
        for dog in dogs.values { dog.removeFromParent() }
        dogs = [:]
        walkers.reset()
        for k in Array(alpine.keys) { removeAlpine(k) }
        alpineCheck = 0
    }

    private func removeAlpine(_ k: Int) {
        for one in alpine.removeValue(forKey: k) ?? [] {
            one.body.removeFromParent()
            if let head = one.head { hazeTargets[ObjectIdentifier(head)] = nil }          // (it still has a parent)
        }
    }

    /// The frames of all looks: on another thread, one after the other, before the first hiker comes.
    private func buildHikers() {
        guard !hikersBuilding else { return }
        hikersBuilding = true
        let started = generation
        Task {
            var made: [Int: [MeshResource]] = [:]
            for look in 0..<TrailWalkers.looks {
                let frames = await Task.detached(priority: .utility) { (0...HikerMesh.frames).map { HikerMesh.build(phase: $0 == HikerMesh.frames ? nil : Double($0) / Double(HikerMesh.frames), look: look) } }.value
                for frame in frames {
                    guard started == generation else { break }
                    if let mesh = try? await MeshResource(from: [figureDescriptor(frame, name: "hiker \(look)")]) { made[look, default: []].append(mesh) }
                }
            }
            hikersBuilding = false
            if started == generation { hikerMeshes = made }
        }
    }

    /// Whether hikers can be at a place of the ride: a path on the ground, not planks, stairs, a bridge or a tunnel.
    private func isTrail(_ s: Double, route: LocalRoute) -> Bool {
        guard s > 0, s < route.totalMeters, TrailWalkers.walk(on: surfaces.surface(at: s)) else { return false }
        let p = route.point(at: s), ground = groundHeight(east: p.x, north: p.y)
        return roadLevels.resolve(at: s, ground: ground).mode == .ground && !detailClimbs.values.joined().contains { $0.lift(at: s) > 0.01 }
    }

    func updateHikers(dt: Double) {
        guard model.settings.hikers, let route, let environment else { return }
        let keptGround = lastGround
        defer { lastGround = keptGround }
        if hikerMeshes.isEmpty, environment.season != .winter, isTrail(distance, route: route) || isTrail(distance + 200, route: route) {
            buildHikers()
            if model.settings.dogs, dogMeshes.isEmpty { buildAnimalMeshes("dog", into: \.dogMeshes) { (0..<TrailDog.looks).flatMap { look in (0..<TrailDog.frames).map { TrailDog.mesh(frame: $0, look: look) } } } }
        }
        let dogsReady = !model.settings.dogs || dogMeshes.count == TrailDog.looks * TrailDog.frames
        var k = max(Int(distance / Self.chunkLength), 0)
        while chunks[k] != nil { k += 1 }
        walkers.step(dt, rider: distance, total: route.totalMeters, open: Double(k) * Self.chunkLength,
                     areOut: hikerMeshes.count == TrailWalkers.looks && dogsReady && environment.season != .winter && TrailWalkers.areOut(sunElevation: environment.sunElevation, precipitation: model.settings.weather.precipitation)) { self.isTrail($0, route: route) }
        let there = Set(walkers.groups.map(\.number))
        for number in Array(hikerEntities.keys) where !there.contains(number) {
            for entity in hikerEntities.removeValue(forKey: number) ?? [] { entity.removeFromParent() }
            hikerSides[number] = nil
            dogs.removeValue(forKey: number)?.removeFromParent()
        }
        for group in walkers.groups {
            if hikerEntities[group.number] == nil {
                hikerEntities[group.number] = (0..<group.count).compactMap { n in hikerMeshes[(group.look + n) % TrailWalkers.looks]?.last.flatMap { vehicle($0) } }
            }
            // They step to the side where the ground is more level. (To the right: 1.)
            if group.aside == 0 { hikerSides[group.number] = nil } else if hikerSides[group.number] == nil {
                let t = route.tangent(at: group.along), p = route.point(at: group.along), out = surfaces.width(at: group.along) / 2 + 0.65, middle = groundHeight(east: p.x, north: p.y)
                func step(_ side: Double) -> Double {
                    let q = p + SIMD2(t.y, -t.x) * side * out
                    return abs(groundHeight(east: q.x, north: q.y) - middle) + (landCover?.landClass(east: q.x, north: q.y) == .water ? 5 : 0)
                }
                hikerSides[group.number] = step(1) < step(-1) - 0.05 ? 1 : -1
            }
            let side = hikerSides[group.number] ?? 0
            for (n, entity) in (hikerEntities[group.number] ?? []).enumerated() {
                guard let frames = hikerMeshes[(group.look + n) % TrailWalkers.looks], frames.count == HikerMesh.frames + 1 else { continue }
                let s = min(group.place(n), route.totalMeters), half = surfaces.width(at: s) / 2, t = route.tangent(at: s), gait = TrailWalkers.gait(group, halfWidth: half)
                let place = route.point(at: s) + SIMD2(t.y, -t.x) * side * TrailWalkers.offset(group, halfWidth: half)
                let height = groundHeight(east: place.x, north: place.y) + surfaces.lift(at: s) * (1 - group.aside)
                    - (group.aside > 0 ? surfaces.trench(route: route, east: place.x, north: place.y) * group.aside : 0)
                entity.position = SIMD3(Float(place.x), Float(height), Float(-place.y))
                // (They come towards the rider; the right of the rider is their left.)
                entity.orientation = simd_quatf(angle: atan2(Float(t.x), Float(-t.y)) + Float(side * gait.turn), axis: [0, 1, 0])
                var frame = HikerMesh.frames
                if let strides = gait.strides {
                    let phase = strides + Double(n) * 0.37
                    frame = min(Int((phase - phase.rounded(.down)) * Double(HikerMesh.frames)), HikerMesh.frames - 1)
                }
                if entity.model?.mesh !== frames[frame] { entity.model?.mesh = frames[frame] }
                setClear(entity, group.clear)
            }
            guard model.settings.dogs, dogsReady, TrailDog.has(group) else { continue }
            if dogs[group.number] == nil { dogs[group.number] = vehicle(dogMeshes[TrailDog.look(group) * TrailDog.frames]) }
            guard let dog = dogs[group.number] else { continue }
            let ahead = min(max(group.along - 1.7, 0), route.totalMeters), half = surfaces.width(at: ahead) / 2, pose = TrailDog.pose(group, halfWidth: half), t = route.tangent(at: ahead)
            let place = route.point(at: ahead) + SIMD2(t.y, -t.x) * (side * TrailWalkers.offset(group, halfWidth: half) - pose.across)
            dog.position = SIMD3(Float(place.x), Float(groundHeight(east: place.x, north: place.y) + surfaces.lift(at: ahead) * (1 - group.aside) - (group.aside > 0 ? surfaces.trench(route: route, east: place.x, north: place.y) * group.aside : 0)), Float(-place.y))
            dog.orientation = simd_quatf(angle: atan2(Float(t.x), Float(-t.y)) + Float(group.aside > 0 ? side * pose.turn : -pose.turn), axis: [0, 1, 0])
            let mesh = dogMeshes[TrailDog.look(group) * TrailDog.frames + pose.frame]
            if dog.model?.mesh !== mesh { dog.model?.mesh = mesh }
            setClear(dog, group.clear)
        }
    }

    func updateAlpineAnimals(dt: Double) {
        guard model.settings.alpineAnimals || model.settings.deer, let route, let sampler, let environment, let landCover, let frame else { return }
        alpineClock += dt
        alpineCheck -= dt
        // (The drawn ground lies lower than the data beside a road, and becomes finer when the rider comes nearer.)
        func drawnGround(_ east: Double, _ north: Double) -> Double? { sampler.nearHeight(east: east, north: north).map { $0 - surfaces.trench(route: route, east: east, north: north) } }
        if alpineCheck <= 0 {
            alpineCheck = 1
            let pieces = AlpineAnimals.pieces(at: distance, total: route.totalMeters), treeline = SeasonRules.treeline(latitude: frame.origin.latitude)
            for k in Array(alpine.keys) where !pieces.contains(k) { removeAlpine(k) }
            for k in pieces where alpine[k] == nil {
                // (The map has to be there first: they would stand in a lake or in a wood.)
                let middle = min((Double(k) + 0.5) * AlpineAnimals.length, route.totalMeters)
                guard case .loaded? = osmStatus[OSMWindows.index(atDistance: middle, route: route)], osmDetailData[Int(middle / OSMDetails.length)] != nil else { continue }
                guard let high = !model.settings.alpineAnimals ? [] : AlpineAnimals.animals(piece: k, route: route, season: environment.season, isDay: environment.sunElevation > -3, treeline: treeline, isOpen: { [.meadow, .scrub, .scree, .rock, .unknown].contains(landCover.landClass(east: $0, north: $1)) },
                                                          heightAt: drawnGround),
                      let deer = !model.settings.deer || !RoeDeer.areOut(sunElevation: environment.sunElevation) ? [] : RoeDeer.animals(piece: k, route: route, treeline: treeline, isMeadow: { [.meadow, .farmland].contains(landCover.landClass(east: $0, north: $1)) },
                                                                                                                                      isWood: { landCover.landClass(east: $0, north: $1) == .forest }, heightAt: drawnGround) else { continue }
                // (Not among the cows.)
                let cattle = herds.values.joined().map(\.foot), animals = high + deer.filter { one in !cattle.contains { simd_distance($0, one.foot) < 35 } }
                if !animals.isEmpty, alpineMeshes.isEmpty {
                    buildAnimalMeshes("mountain animal", into: \.alpineMeshes) { [AlpineAnimals.marmotMesh(isUpright: false), AlpineAnimals.marmotMesh(isUpright: true), AlpineAnimals.chamoisBody(), AlpineAnimals.chamoisHead(),
                                    RoeDeer.body(), RoeDeer.head(isBuck: false), RoeDeer.head(isBuck: true)] }
                }
                guard animals.isEmpty || alpineMeshes.count == 7 else { return }
                alpine[k] = animals.compactMap { animal in
                    guard let body = vehicle(alpineMeshes[animal.kind == .marmot ? 0 : animal.kind == .chamois ? 2 : 4]) else { return nil }
                    body.position = animal.foot
                    body.isEnabled = false
                    var head: ModelEntity?
                    if animal.kind != .marmot {
                        head = vehicle(alpineMeshes[animal.kind == .chamois ? 3 : animal.kind == .doe ? 5 : 6])
                        head?.position = animal.kind == .chamois ? AlpineAnimals.neck : RoeDeer.neck
                        if let head { body.addChild(head) }
                    }
                    return AlpineOne(body: body, head: head, animal: animal)
                }
            }
        }
        let place = rider.position(relativeTo: sceneryRoot), readsGround = alpineCheck == 1
        for k in alpine.keys {
            for n in alpine[k]!.indices {
                if readsGround, let h = drawnGround(Double(alpine[k]![n].animal.foot.x), Double(-alpine[k]![n].animal.foot.z)) { alpine[k]![n].animal.foot.y = Float(h) }
                let one = alpine[k]![n], away = simd_distance(SIMD2(one.animal.foot.x, one.animal.foot.z), SIMD2(place.x, place.z)), pose = AlpineAnimals.pose(one.animal, time: alpineClock, away: away)
                let shows = pose.clear > 0.005 && pose.up > 0.005
                if one.body.isEnabled != shows { one.body.isEnabled = shows }
                guard shows else { continue }
                setClear(one.body, pose.clear)
                one.body.orientation = simd_quatf(angle: pose.turn, axis: [0, 1, 0])
                one.body.position = one.animal.foot
                if let head = one.head { head.orientation = simd_quatf(angle: (one.animal.kind == .chamois ? AlpineAnimals.graze : RoeDeer.graze) * (1 - pose.head), axis: [1, 0, 0]); continue }
                // A marmot rises and drops on its feet, and goes down into its burrow.
                let rise = min(max(one.rise + Float(pose.isUpright ? dt : -dt) * 4, 0), 1), isUp = rise > 0.5
                alpine[k]![n].rise = rise
                if isUp != one.isUp {
                    alpine[k]![n].isUp = isUp
                    one.body.model?.mesh = alpineMeshes[isUp ? 1 : 0]
                }
                one.body.scale = SIMD3(1, isUp ? 0.55 + 0.9 * (rise - 0.5) : 1 + 0.6 * rise, 1)
                one.body.position = one.animal.foot - SIMD3(0, (1 - pose.up) * 0.95, 0)
            }
        }
    }

    /// Made on another thread before the first of the animals comes; until then none is placed.
    func buildAnimalMeshes(_ name: String, into meshes: ReferenceWritableKeyPath<PlaygroundScene, [MeshResource]>, make: @escaping @Sendable () -> [MeshData]) {
        guard animalMeshesBuilding.insert(name).inserted else { return }
        let started = generation, shaper = shaper
        Task {
            let orders = await Task.detached(priority: .utility) { make().enumerated().map { MeshShaper.Order(mesh: $1, name: "\(name) \($0)", isFigure: true) } }.value
            let shaped = await shaper.make(orders), made = orders.compactMap { shaped[$0.name] }
            animalMeshesBuilding.remove(name)
            if started == generation { self[keyPath: meshes] = made }
        }
    }

    // MARK: People and flags at the finish

    func clearFinishCrowd() {
        for entity in crowd.groups + [crowd.flags].compactMap({ $0 }) { entity.removeFromParent() }
        crowd = Crowd()
    }

    func updateFinishCrowd(dt: Double) {
        guard model.settings.spectators || model.settings.finishFlags, let route, let sampler, let environment else { return }
        let ahead = route.totalMeters - distance
        guard ahead < FinishCrowd.sight + 400 else { if crowd.isPlaced { clearFinishCrowd() }; return }
        crowd.clock += dt
        if !crowd.isPlaced, !crowd.isBuilding, crowd.clock > crowd.next { placeFinishCrowd(route: route, sampler: sampler, environment: environment) }
        let clear = tunnelDark < 0.5 ? FinishCrowd.clear(ahead: ahead) : 0, cheers = ahead < FinishCrowd.cheer
        for (n, entity) in crowd.groups.enumerated() {
            entity.isEnabled = clear > 0.005
            guard clear > 0.005 else { continue }
            let pose = FinishCrowd.pose(group: n, time: crowd.clock, cheers: cheers), mesh = crowd.people[n][pose.index]
            if entity.model?.mesh !== mesh { entity.model?.mesh = mesh }
            entity.position = crowd.origin + SIMD3(0, pose.bounce, 0)
            setClear(entity, clear)
        }
        if let flags = crowd.flags {
            flags.isEnabled = clear > 0.005
            let mesh = crowd.shapes[FinishCrowd.shape(time: crowd.clock)]
            if flags.model?.mesh !== mesh { flags.model?.mesh = mesh }
            setClear(flags, clear)
        }
    }

    /// Looks for the places when the map and the fine ground at the finish are there, and makes the meshes on another thread.
    private func placeFinishCrowd(route: LocalRoute, sampler: TerrainSampler, environment: LiveEnvironment) {
        crowd.next = crowd.clock + 1
        let end = route.totalMeters, place = route.point(at: end), index = OSMDetails.index(atDistance: end, route: route)
        guard case .loaded? = osmStatus[OSMWindows.index(atDistance: end, route: route)], let data = osmDetailData[index], let landCover, let ground = sampler.nearHeight(east: place.x, north: place.y) else { return }
        let level = roadLevels.resolve(at: end, ground: ground)
        // (Nobody stands beside a bridge or in a tunnel.)
        guard level.mode == .ground else { crowd.isPlaced = true; return }
        let surfaces = surfaces, streets = data.streets.filter { street in !street.points.allSatisfy { route.distanceToRoute(east: $0.x, north: $0.y, limit: 60) < 5 } }
        let found = FinishCrowd.scene(route: route, halfWidth: surfaces.width(at: end) / 2, roadHeight: level.height, isFree: { east, north in
            let p = SIMD2(east, north)
            return landCover.landClass(east: east, north: north) != .water && !data.buildings.contains { WaterBirds.isNear($0.ring, p, 0.8) }
                && !streets.contains { street in zip(street.points, street.points.dropFirst()).contains { a, b in
                    let way = b - a, t = min(max(simd_dot(p - a, way) / max(simd_length_squared(way), 1e-6), 0), 1)
                    return simd_distance(a + way * t, p) < street.kind.width / 2 + 0.5
                } }
        }, heightAt: { east, north in sampler.nearHeight(east: east, north: north).map { $0 - surfaces.trench(route: route, east: east, north: north) } })
        guard var scene = found else { return }
        if !model.settings.spectators || !FinishCrowd.come(sunElevation: environment.sunElevation, precipitation: precipitationKind) { scene.people = [] }
        if !model.settings.finishFlags { scene.flags = [] }
        guard !scene.isEmpty else { crowd.isPlaced = true; return }
        crowd.isBuilding = true
        let started = generation, isCold = environment.season == .winter, made = scene
        Task {
            let data = await Task.detached(priority: .utility) { () -> (people: [[MeshData]], flags: [MeshData]) in
                (made.people.isEmpty ? [] : (0..<FinishCrowd.groups).map { group in (0..<FinishCrowd.poses).map { FinishCrowd.people(made, group: group, pose: $0, isCold: isCold) } }.filter { !$0[0].isEmpty },
                 made.flags.isEmpty ? [] : (0..<FinishCrowd.shapes).map { FinishCrowd.flags(made, shape: $0) })
            }.value
            var people: [[MeshResource]] = [], shapes: [MeshResource] = []
            for group in data.people {
                var poses: [MeshResource] = []
                for mesh in group { if let one = try? await MeshResource(from: [figureDescriptor(mesh, name: "spectators")]) { poses.append(one) } }
                if poses.count == FinishCrowd.poses { people.append(poses) }
            }
            for mesh in data.flags { if let one = try? await MeshResource(from: [figureDescriptor(mesh, name: "flags")]) { shapes.append(one) } }
            guard started == generation, crowd.isBuilding else { return }
            crowd.isBuilding = false
            crowd.isPlaced = true
            crowd.origin = made.origin
            crowd.count = made.people.count
            crowd.people = people
            crowd.groups = people.compactMap { vehicle($0[0]) }
            if crowd.groups.count != people.count { return clearFinishCrowd() }
            if shapes.count == FinishCrowd.shapes, let flags = vehicle(shapes[0]) {
                crowd.shapes = shapes
                crowd.flags = flags
                flags.position = made.origin
            }
            for entity in crowd.groups + [crowd.flags].compactMap({ $0 }) { entity.isEnabled = false }
        }
    }

    // MARK: Swans and ducks

    func clearWaterBirds() {
        for one in waterBirds.values.joined() { one.entity.removeFromParent() }
        waterBirds = [:]
        waterBirdCheck = 0
        for cell in Array(herons.keys) { removeHeron(cell) }
        heronCheck = 0
    }

    private func removeHeron(_ cell: SIMD2<Int>) {
        guard let one = herons.removeValue(forKey: cell) else { return }
        one.body.removeFromParent()
    }

    func updateHerons(dt: Double) {
        heronCheck -= dt
        if heronCheck <= 0, let environment {
            heronCheck = 1
            let stands = model.settings.herons && Herons.stand(sunElevation: environment.sunElevation, season: environment.season, precipitation: model.settings.weather.precipitation)
            var wanted: [SIMD2<Int>: Herons.Heron] = [:]
            if stands { for k in lakeHerons.keys.sorted() { for heron in lakeHerons[k] ?? [] where wanted[heron.cell] == nil && simd_distance(heron.foot, rider.position) < Herons.range { wanted[heron.cell] = heron } } }
            for (cell, one) in Array(herons) {
                let away = simd_distance(one.heron.foot, rider.position)
                if stands, let heron = Herons.after(one.heron, next: wanted[cell], hasLeft: one.start != nil || one.isGone, away: away) { herons[cell]?.heron = heron } else { removeHeron(cell) }
            }
            if !wanted.isEmpty, heronMeshes.isEmpty { buildAnimalMeshes("heron", into: \.heronMeshes) { [Herons.standing(), Herons.flying(), Herons.wing(side: 1), Herons.wing(side: -1)] } }
            // (Not a `vehicle`: the wings are seen from both sides.)
            guard heronMeshes.count == 4, var material: any Material = figureMaterial else { return }
            material = Self.seenFromBothSides(material)
            for (cell, heron) in wanted where herons[cell] == nil {
                let body = ModelEntity(mesh: heronMeshes[0], materials: [material])
                body.isEnabled = false
                let wings = [Float(1), -1].map { side in
                    let wing = ModelEntity(mesh: heronMeshes[side > 0 ? 2 : 3], materials: [material])
                    wing.position = Herons.shoulder * SIMD3(side, 1, 1)
                    wing.isEnabled = false
                    body.addChild(wing)
                    return wing
                }
                sceneryRoot.addChild(body)
                herons[cell] = HeronOne(heron: heron, body: body, wings: wings, isGone: simd_distance(heron.foot, rider.position) < Herons.tooNear, born: birdClock)
            }
        }
        for cell in herons.keys {
            guard var one = herons[cell] else { continue }
            let away = simd_distance(one.heron.foot, rider.position)
            if one.start == nil, !one.isGone, away < Herons.shy {
                one.start = birdClock
                one.body.model?.mesh = heronMeshes[1]
                for wing in one.wings { wing.isEnabled = true }
            }
            if let start = one.start, birdClock - start > Herons.flight { (one.start, one.isGone) = (nil, true) }
            herons[cell] = one
            let pose = Herons.pose(one.heron, time: birdClock, flying: one.start.map { birdClock - $0 }, away: away), clear = pose.clear * Float(min((birdClock - one.born) / 2, 1)), shows = !one.isGone && clear > 0.005
            if one.body.isEnabled != shows { one.body.isEnabled = shows }
            guard shows else { continue }
            one.body.position = pose.position
            one.body.orientation = pose.orientation
            if let wings = pose.wings { for (n, wing) in one.wings.enumerated() { wing.orientation = simd_quatf(angle: n == 0 ? wings : -wings, axis: [0, 0, 1]) } }
            setClear(one.body, clear)
        }
    }

    func updateWaterBirds(dt: Double) {
        waterBirdCheck -= dt
        if waterBirdCheck <= 0, let environment {
            waterBirdCheck = 2
            let swims = model.settings.waterBirds && WaterBirds.swim(sunElevation: environment.sunElevation, season: environment.season)
            // (The same shore comes with more than one window: every group only once.)
            var taken = Set<SIMD2<Int>>(), wanted: [SIMD2<Int>: WaterBirds.Group] = [:]
            if swims { for k in lakeBirds.keys.sorted() { for group in lakeBirds[k] ?? [] where taken.insert(group.cell).inserted && simd_distance(group.birds[0].centre, rider.position) < 420 { wanted[group.cell] = group } } }
            for cell in Array(waterBirds.keys) where waterBirds[cell]?.map(\.bird) != wanted[cell]?.birds { for one in waterBirds.removeValue(forKey: cell) ?? [] { one.entity.removeFromParent() } }
            if !wanted.isEmpty, waterBirdMeshes.isEmpty { buildAnimalMeshes("water bird", into: \.waterBirdMeshes) { WaterBirds.Kind.allCases.map(WaterBirds.mesh) } }
            guard waterBirdMeshes.count == WaterBirds.Kind.allCases.count else { return }
            for (cell, group) in wanted where waterBirds[cell] == nil {
                waterBirds[cell] = group.birds.compactMap { bird in
                    guard let entity = vehicle(waterBirdMeshes[bird.kind.rawValue]) else { return nil }
                    entity.isEnabled = false
                    return (entity, bird)
                }
            }
        }
        for one in waterBirds.values.joined() {
            let clear = WaterBirds.clear(away: simd_distance(one.bird.centre, rider.position))
            if one.entity.isEnabled != (clear > 0.005) { one.entity.isEnabled = clear > 0.005 }
            guard clear > 0.005 else { continue }
            let pose = WaterBirds.pose(one.bird, time: birdClock)
            one.entity.position = pose.position
            one.entity.orientation = pose.orientation
            setClear(one.entity, clear)
        }
    }

    // MARK: Butterflies and fireflies

    func configureInsects(_ environment: LiveEnvironment) {
        insects.isEnabled = false
        insects.model = nil
        insectPlace = nil
        insectCount = 0
        insectKind = model.settings.insects ? MeadowInsects.kind(season: environment.season, sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation) : nil
        guard let insectKind, insectGraphs[insectKind == .butterflies] == nil, !insectsLoading, insectProblem == nil else { return }
        insectsLoading = true
        Task {
            do { insectGraphs[insectKind == .butterflies] = try await ShaderGraphMaterial(named: MeadowInsectGraph.materialPath, from: Data(MeadowInsectGraph.usda(insectKind).utf8)) } catch { insectProblem = String(describing: error) }
            insectsLoading = false
            // (The hour may have changed in the meantime.)
            if let environment = self.environment, insectProblem == nil { configureInsects(environment) }
        }
    }

    /// Makes the mesh again after some way or when more of the ground is known.
    func updateInsects() {
        insects.isEnabled = insects.model != nil && tunnelDark < 0.5
        guard let insectKind, var material = insectGraphs[insectKind == .butterflies], let route, let sampler, let environment, !insectsBuilding else { return }
        let here = distance
        if let insectPlace, abs(insectPlace - here) < MeadowInsects.renew, insectTiles == tilesArrived { return }
        insectPlace = here
        insectTiles = tilesArrived
        insectsBuilding = true
        let way = surfaces, land = landCover, started = generation, serial = courseSerial
        let light = insectKind == .butterflies ? SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation)) : 1
        Task {
            let (mesh, count) = await Task.detached(priority: .utility) {
                let spots = MeadowInsects.spots(insectKind, route: route, at: here, halfWidth: { way.width(at: $0) / 2 }, isFree: { east, north in
                    let kind = land?.landClass(east: east, north: north) ?? .unknown
                    return kind == .meadow || kind == .farmland || kind == .scrub || kind == .unknown || (kind == .forest && insectKind == .fireflies)
                }, heightAt: { sampler.height(east: $0, north: $1) })
                return (MeadowInsects.mesh(insectKind, spots), spots.count)
            }.value
            insectsBuilding = false
            guard started == generation, serial == courseSerial else { return }
            insectCount = count
            guard !mesh.isEmpty, let resource = try? await MeshResource(from: [descriptor(mesh, name: "insects")]), started == generation, serial == courseSerial else {
                if mesh.isEmpty { insects.model = nil }
                return
            }
            do { try material.setParameter(name: MeadowInsectGraph.Input.light.rawValue, value: .float(light)) } catch { insectProblem = String(describing: error) }
            material.writesDepth = false
            material.faceCulling = .none
            var made = ModelComponent(mesh: resource, materials: [material])
            made.boundsMargin = 2
            insects.model = made
            insects.components.set(DynamicLightShadowComponent(castsShadow: false))
        }
    }

    // MARK: Bats, seeds and moths

    func clearBats() {
        for one in bats.values.joined() { one.entity.removeFromParent() }
        bats = [:]
        batCheck = 0
    }

    func updateBats(dt: Double) {
        batCheck -= dt
        if batCheck <= 0, let route, let sampler, let environment {
            batCheck = 1
            let fly = model.settings.bats && Bats.fly(season: environment.season, sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation)
            let wanted = fly ? Bats.pieces(at: distance, total: route.totalMeters) : []
            for k in Array(bats.keys) where !wanted.contains(k) { for one in bats.removeValue(forKey: k) ?? [] { one.entity.removeFromParent() } }
            if fly, batMeshes.isEmpty { buildAnimalMeshes("bat", into: \.batMeshes) { [Bats.mesh()] } }
            // (The houses have to be known first.)
            for k in wanted where bats[k] == nil && !batMeshes.isEmpty {
                let details = OSMDetails.indices(route: route, from: max(Double(k) * Bats.spacing - 30, 0), to: Double(k + 1) * Bats.spacing + 30).map { osmDetailData[$0] }
                guard landCover != nil, !details.contains(where: { $0 == nil }) else { continue }
                let houses = details.compactMap { $0 }.flatMap(\.buildings)
                guard let made = Bats.bats(piece: k, route: route, isFree: { east, north, within in
                    let p = SIMD2(east, north)
                    return [SIMD2(0, 0), SIMD2(within, 0), SIMD2(-within, 0), SIMD2(0, within), SIMD2(0, -within)].allSatisfy { landCover?.landClass(east: p.x + $0.x, north: p.y + $0.y) != .forest }
                        && !houses.contains { house in PolygonTriangulator.contains(house.ring, p) || house.ring.contains { simd_distance($0, p) < within + 3 } }
                }, heightAt: { sampler.nearHeight(east: $0, north: $1) }) else { continue }
                // (Seen from below and with wings that go up and down: from both sides. Not a `vehicle`, whose material would be put back.)
                guard var material: any Material = figureMaterial else { continue }
                material = Self.seenFromBothSides(material)
                bats[k] = made.map { bat in
                    let entity = ModelEntity(mesh: batMeshes[0], materials: [material])
                    entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                    sceneryRoot.addChild(entity)
                    entity.isEnabled = false
                    return (entity, bat)
                }
            }
        }
        for one in bats.values.joined() {
            let clear = tunnelDark < 0.5 ? Bats.clear(away: simd_distance(one.bat.centre, rider.position)) : 0
            if one.entity.isEnabled != (clear > 0.005) { one.entity.isEnabled = clear > 0.005 }
            guard clear > 0.005 else { continue }
            let pose = Bats.pose(one.bat, time: birdClock)
            one.entity.transform = Transform(scale: SIMD3(1, pose.wings, 1), rotation: pose.orientation, translation: pose.position)
            setClear(one.entity, clear)
        }
    }

    func configureFloaters(_ environment: LiveEnvironment) {
        seeds.isEnabled = false
        seeds.model = nil
        seedPlace = nil
        seedCount = 0
        let weather = model.settings.weather.precipitation
        seedsFly = model.settings.seeds && Floaters.seedsFly(season: environment.season, sunElevation: environment.sunElevation, sky: environment.sky, precipitation: weather)
        mothsFly = model.settings.moths && model.settings.nightLights && Floaters.mothsFly(season: environment.season, sunElevation: environment.sunElevation, sky: environment.sky, precipitation: weather)
        if seedsFly { loadFloaters(.seeds) }
        if mothsFly { loadFloaters(.moths) }
    }

    private func loadFloaters(_ kind: Floaters.Kind) {
        guard floaterGraphs[kind] == nil, floaterProblem == nil, floatersLoading.insert(kind).inserted else { return }
        Task {
            do {
                var material = try await ShaderGraphMaterial(named: FloaterGraph.materialPath, from: Data(FloaterGraph.usda(kind).utf8))
                material.writesDepth = false
                material.faceCulling = .none
                floaterGraphs[kind] = material
                // (The lamps that are there already.)
                if kind == .moths {
                    for lamps in detailLamps.values {
                        guard let moths = lamps.findEntity(named: "moths") as? ModelEntity else { continue }
                        moths.model?.materials = [material]
                        moths.isEnabled = true
                    }
                }
            } catch { floaterProblem = String(describing: error) }
            floatersLoading.remove(kind)
        }
    }

    func updateSeeds() {
        seeds.isEnabled = seeds.model != nil && tunnelDark < 0.5
        guard seedsFly, var material = floaterGraphs[.seeds], let route, let sampler, let environment, !seedsBuilding else { return }
        let here = distance
        if let seedPlace, abs(seedPlace - here) < Floaters.renew, seedTiles == tilesArrived { return }
        seedPlace = here
        seedTiles = tilesArrived
        seedsBuilding = true
        let land = landCover, started = generation, serial = courseSerial, light = SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation))
        Task {
            let (mesh, count) = await Task.detached(priority: .utility) {
                let spots = Floaters.seeds(route: route, at: here, isMeadow: { land?.landClass(east: $0, north: $1) == .meadow }, heightAt: { sampler.height(east: $0, north: $1) })
                return (Floaters.mesh(spots), spots.count)
            }.value
            seedsBuilding = false
            guard started == generation, serial == courseSerial, seedsFly else { return }
            seedCount = count
            guard !mesh.isEmpty, let resource = try? await MeshResource(from: [descriptor(mesh, name: "seeds")]), started == generation, serial == courseSerial, seedsFly else {
                if mesh.isEmpty { seeds.model = nil }
                return
            }
            do { try material.setParameter(name: FloaterGraph.Input.light.rawValue, value: .float(light)) } catch { floaterProblem = String(describing: error) }
            var made = ModelComponent(mesh: resource, materials: [material])
            made.boundsMargin = 7
            seeds.model = made
            seeds.components.set(DynamicLightShadowComponent(castsShadow: false))
        }
    }

    // MARK: Birds and mist

    func clearBirds() {
        for flight in flights.values { for one in flight { one.entity.removeFromParent() } }
        flights = [:]
        birdCheck = 0
    }

    func updateBirds(dt: Double) {
        birdClock += dt
        birdCheck -= dt
        if birdCheck <= 0, let route, let sampler, let environment, let objectMaterial {
            birdCheck = 1
            let fly = model.settings.birds && BirdFlight.flies(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation)
            let wanted = fly ? BirdFlight.pieces(at: distance, total: route.totalMeters) : []
            for k in Array(flights.keys) where !wanted.contains(k) { for one in flights.removeValue(forKey: k) ?? [] { one.entity.removeFromParent() } }
            if birdMesh == nil { birdMesh = try? MeshResource.generate(from: [descriptor(BirdFlight.mesh(), name: "bird")]) }
            for k in wanted where flights[k] == nil {
                guard let birdMesh, let birds = BirdFlight.birds(piece: k, route: route, heightAt: { sampler.height(east: $0, north: $1) }) else { continue }
                var material = objectMaterial
                material = Self.seenFromBothSides(material)
                flights[k] = birds.map { bird in
                    let entity = ModelEntity(mesh: birdMesh, materials: [material])
                    entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                    sceneryRoot.addChild(entity)
                    return (entity, bird)
                }
            }
        }
        for flight in flights.values {
            for (entity, bird) in flight {
                let pose = BirdFlight.pose(bird, time: birdClock)
                entity.transform = Transform(scale: SIMD3(1, pose.wings, 1) * bird.size, rotation: pose.orientation, translation: pose.position)
                entity.isEnabled = tunnelDark < 0.5
            }
        }
    }
}
