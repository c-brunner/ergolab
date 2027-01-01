// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: cars and trains.
extension PlaygroundScene {
    // MARK: Cars and trains

    func clearTraffic() {
        for entity in carEntities.values { entity.removeFromParent() }
        carEntities = [:]
        for trailer in trailers.values { trailer.removeFromParent() }
        trailers = [:]
        motorcycleMeshes = []
        tractorMeshes = []
        heavyMeshes = []
        mainRoads = [:]
        vehicleWheels = [:]
        vehicleWheelMeshes = [:]
        for beam in carBeams.values { beam.entity.removeFromParent() }
        carBeams = [:]
        carBeamMaterial = nil
        bikeWheels = [:]
        carSpray.reset()
        clearRoadBits()
        traffic.reset()
        carStretch = nil
        carCheck = 0
        roundabouts = [:]
        removeTrain()
        trainWait = 6
        for gate in gates { for part in gate.parts { part.removeFromParent() } }
        gates = []
        railPieces = []
        railPaths = []
        railCrossings = []
    }

    func removeTrain() {
        for entity in trainEntities { entity.removeFromParent() }
        trainEntities = []
        train = nil
    }

    /// A vehicle: shaded by the way its faces look, in the light of the time of day. (With the shadows of the sun the table of the other things has no rows for that.)
    func vehicle(_ mesh: MeshResource) -> ModelEntity? {
        guard let material = shadowShare > 0 ? figureMaterial : objectMaterial else { return nil }
        let entity = ModelEntity(mesh: mesh, materials: [material])
        sceneryRoot.addChild(entity)
        if shadowShare == 0 { registerHaze(entity, kind: .palette) }
        return entity
    }

    private func addWheels(_ wheels: [RoadVehicles.Wheel], to entity: ModelEntity) -> [(entity: ModelEntity, radius: Float)] {
        guard model.settings.turningWheels else { return [] }
        return wheels.compactMap { wheel in
            if vehicleWheelMeshes[wheel.form] == nil { vehicleWheelMeshes[wheel.form] = try? MeshResource.generate(from: [figureDescriptor(RoadVehicles.mesh(of: wheel), name: "wheel")]) }
            guard let mesh = vehicleWheelMeshes[wheel.form], let made = vehicle(mesh) else { return nil }
            made.position = wheel.place
            entity.addChild(made)
            return (made, wheel.radius)
        }
    }

    /// The shine of the lamps in front of a vehicle by night.
    func addHeadlights(_ places: [SIMD3<Float>], to entity: ModelEntity) {
        guard let environment, NightSky.lamps(sunElevation: environment.sunElevation) > 0.3 else { return }
        if headlightMaterial == nil {
            guard let texture = try? makeTexture(rgba: RoadTraffic.shine(), width: RoadTraffic.shineSize, height: RoadTraffic.shineSize, mipmaps: true, alpha: true) else { return }
            var material = seeThrough(texture)
            material.color.tint = UIColor(red: 1, green: 0.95, blue: 0.82, alpha: 1)
            headlightMaterial = material
        }
        guard let headlightMaterial else { return }
        for place in places {
            let shine = ModelEntity(mesh: .generatePlane(width: 1.5, height: 1.5), materials: [headlightMaterial])
            shine.position = place - SIMD3(0, 0, 0.06)
            shine.components.set(DynamicLightShadowComponent(castsShadow: false))
            entity.addChild(shine)
        }
        // In fog one ball of light around all of them.
        guard let veilMaterial, let first = places.first else { return }
        let ball = ModelEntity(mesh: .generatePlane(width: FogGlow.vehicle, height: FogGlow.vehicle), materials: [veilMaterial])
        ball.position = places.reduce(.zero, +) / Float(places.count) * SIMD3(1, 1, 0) + SIMD3(0, 0, first.z - 0.12)
        ball.components.set(DynamicLightShadowComponent(castsShadow: false))
        entity.addChild(ball)
    }

    func setClear(_ entity: ModelEntity, _ clear: Float) {
        if clear > 0.995 { entity.components.remove(OpacityComponent.self) } else { entity.components.set(OpacityComponent(opacity: clear)) }
    }

    func updateCars(dt: Double) {
        let heavy = model.settings.roadGroup
        guard model.settings.cars || model.settings.cyclists || model.settings.motorcycles || model.settings.tractors || heavy.snowPlough || heavy.timberLorry || heavy.coaches, let route, let environment else { return }
        carCheck -= dt
        if carCheck <= 0 {
            carCheck = 0.5
            for j in Array(roundabouts.keys) where osmDetailData[j] == nil { roundabouts[j] = nil }
            for (j, data) in osmDetailData where roundabouts[j] == nil { roundabouts[j] = RoadTraffic.roundabouts(data.streets, route: route) }
            for j in Array(mainRoads.keys) where osmDetailData[j] == nil { mainRoads[j] = nil }
            if heavy.timberLorry || heavy.coaches {
                for (j, data) in osmDetailData where mainRoads[j] == nil { mainRoads[j] = HeavyVehicles.mainRoad(data.streets, route: route, from: Double(j) * OSMDetails.length, to: Double(j + 1) * OSMDetails.length) }
            }
            // (The map has to be there first: a roundabout could be missing.)
            let isKnown = OSMDetails.indices(route: route, from: distance, to: distance + 900).allSatisfy { osmDetailData[$0] != nil }
            carStretch = RoadTraffic.stretch(at: distance, total: route.totalMeters, surfaces: surfaces, roundabouts: roundabouts.values.flatMap { $0 })
            var k = max(Int(distance / Self.chunkLength), 0)
            while chunks[k] != nil { k += 1 }
            carOpen = isKnown ? Double(k) * Self.chunkLength : 0
        }
        let stops = gates.filter { $0.state != .open }.map { $0.crossing.along + 5 }
        // Motorcycles when it is dry and light, tractors by day where there are fields or meadows (below the tree line); neither in winter.
        let isMild = environment.season != .winter, below = Double(rider.position.y) < environment.treeline
        let ridesMotorcycles = model.settings.motorcycles && isMild && environment.sunElevation > -3 && precipitationKind == .none, drivesTractors = model.settings.tractors && isMild && environment.sunElevation > 0 && below
        let ploughs = heavy.snowPlough && HeavyVehicles.ploughs(season: environment.season, precipitation: precipitationKind, altitude: Double(rider.position.y), snowLine: environment.snowLine)
        let hauls = heavy.timberLorry && HeavyVehicles.hauls(sunElevation: environment.sunElevation, precipitation: precipitationKind), tours = heavy.coaches && HeavyVehicles.tours(precipitation: precipitationKind)
        if carStretch != nil {
            let turns = model.settings.turningWheels
            if ridesMotorcycles, motorcycleMeshes.isEmpty { buildAnimalMeshes("motorcycle", into: \.motorcycleMeshes) { (0..<RoadVehicles.looks).map { RoadVehicles.motorcycle(look: $0, wheels: !turns) } } }
            if drivesTractors, tractorMeshes.isEmpty { buildAnimalMeshes("tractor", into: \.tractorMeshes) { (0..<RoadVehicles.looks).map { RoadVehicles.tractor(look: $0, wheels: !turns) } + (0..<RoadVehicles.looks).map { RoadVehicles.trailer(look: $0, wheels: !turns) } } }
            if ploughs || hauls || tours, heavyMeshes.isEmpty { buildAnimalMeshes("heavy", into: \.heavyMeshes) { HeavyVehicles.meshes(wheels: !turns) } }
        }
        traffic.step(dt, rider: distance, stretch: carStretch, open: carOpen, route: route, limit: { [landCover] s in
            let p = route.point(at: s)
            return landCover?.landClass(east: p.x, north: p.y) == .urban ? 13.9 : 22.2
        }, stops: stops, cars: model.settings.cars, bikes: bikeMeshes.count == RoadCyclist.looks && environment.sunElevation > -1 && environment.season != .winter && precipitationKind == .none,
           motorcycles: ridesMotorcycles && motorcycleMeshes.count == RoadVehicles.looks, tractors: drivesTractors && tractorMeshes.count == 2 * RoadVehicles.looks, grade: { s in
            // (They ride towards the start.)
            let a = route.point(at: s - 45), b = route.point(at: s + 5)
            return ((sampler?.height(east: a.x, north: a.y) ?? 0) - (sampler?.height(east: b.x, north: b.y) ?? 0)) / 50
        }, ploughs: ploughs && heavyMeshes.count == HeavyVehicles.meshCount, timber: hauls && heavyMeshes.count == HeavyVehicles.meshCount, coaches: tours && heavyMeshes.count == HeavyVehicles.meshCount, takesLong: { from, to in
            HeavyVehicles.fits(from: from, to: to, route: route, surfaces: surfaces) && HeavyVehicles.isMain(mainRoads.values.reduce(into: Set<Int>()) { $0.formUnion($1) }, from: from, to: to)
        })
        let there = Set(traffic.cars.map(\.number)), keptGround = lastGround
        for number in Array(carEntities.keys) where !there.contains(number) {
            carEntities.removeValue(forKey: number)?.removeFromParent()
            for wheel in bikeWheels.removeValue(forKey: number) ?? [] { hazeTargets[ObjectIdentifier(wheel)] = nil }
            for wheel in vehicleWheels.removeValue(forKey: number) ?? [] { hazeTargets[ObjectIdentifier(wheel.entity)] = nil }
            trailers.removeValue(forKey: number)?.removeFromParent()
        }
        for car in traffic.cars {
            if car.kind == .motorcycle, carEntities[car.number] == nil {
                guard car.look < motorcycleMeshes.count, let made = vehicle(motorcycleMeshes[car.look]) else { continue }
                addHeadlights([RoadVehicles.motorcycleLamp], to: made)
                vehicleWheels[car.number] = addWheels(RoadVehicles.motorcycleWheels, to: made)
                carEntities[car.number] = made
            }
            if car.kind == .tractor, carEntities[car.number] == nil {
                guard tractorMeshes.count == 2 * RoadVehicles.looks, let made = vehicle(tractorMeshes[car.look]), let trailer = vehicle(tractorMeshes[RoadVehicles.looks + car.number % RoadVehicles.looks]) else { continue }
                addHeadlights(RoadVehicles.tractorLamps, to: made)
                vehicleWheels[car.number] = addWheels(RoadVehicles.tractorWheels(look: car.look), to: made) + addWheels(RoadVehicles.trailerWheels, to: trailer)
                carEntities[car.number] = made
                trailers[car.number] = trailer
            }
            if car.kind.isHeavy, carEntities[car.number] == nil {
                guard heavyMeshes.count == HeavyVehicles.meshCount, let made = vehicle(heavyMeshes[HeavyVehicles.meshIndex(car.kind, look: car.look)]) else { continue }
                addHeadlights(HeavyVehicles.lamps(car.kind), to: made)
                vehicleWheels[car.number] = addWheels(HeavyVehicles.wheels(car.kind), to: made)
                carEntities[car.number] = made
                if car.kind == .timber, let trailer = vehicle(heavyMeshes[HeavyVehicles.trailerIndex(look: car.look)]) {
                    vehicleWheels[car.number]? += addWheels(HeavyVehicles.trailerWheels, to: trailer)
                    trailers[car.number] = trailer
                }
            }
            if car.isBike, carEntities[car.number] == nil {
                guard let mesh = bikeMeshes[car.look]?.first, let made = vehicle(mesh), let wheelMesh else { continue }
                bikeWheels[car.number] = [RiderMesh.frontAxle, RiderMesh.rearAxle].compactMap { axle in
                    guard let wheel = vehicle(wheelMesh) else { return nil }
                    wheel.position = axle
                    made.addChild(wheel)
                    return wheel
                }
                carEntities[car.number] = made
            }
            if carEntities[car.number] == nil {
                if carMeshes[car.look] == nil { carMeshes[car.look] = try? MeshResource.generate(from: [figureDescriptor(RoadTraffic.mesh(look: car.look, wheels: !model.settings.turningWheels), name: "car \(car.look)")]) }
                guard let mesh = carMeshes[car.look], let made = vehicle(mesh) else { continue }
                addHeadlights(RoadTraffic.lamps(look: car.look), to: made)
                if model.settings.turningWheels {
                    if carWheelMesh == nil { carWheelMesh = try? MeshResource.generate(from: [figureDescriptor(RoadTraffic.wheel(), name: "car wheel")]) }
                    if let carWheelMesh {
                        bikeWheels[car.number] = RoadTraffic.wheelPlaces(look: car.look).compactMap { place in
                            guard let wheel = vehicle(carWheelMesh) else { return nil }
                            wheel.position = place
                            made.addChild(wheel)
                            return wheel
                        }
                    }
                }
                carEntities[car.number] = made
            }
            guard let entity = carEntities[car.number] else { continue }
            // (A cyclist keeps to the edge.)
            func pose(at s: Double, length: Double) -> (position: SIMD3<Float>, orientation: simd_quatf) {
                let half = surfaces.width(at: s) / 2, t = route.tangent(at: s), p = route.point(at: s) - SIMD2(t.y, -t.x) * (car.isBike ? half - 0.75 : half / 2)
                let front = laneHeight(route: route, at: s - length / 2, oncoming: true), back = laneHeight(route: route, at: s + length / 2, oncoming: true)
                return (SIMD3(Float(p.x), Float((front + back) / 2 + surfaces.lift(at: s)), Float(-p.y)),
                        simd_quatf(angle: atan2(Float(t.x), Float(-t.y)), axis: [0, 1, 0]) * simd_quatf(angle: Float(atan2(front - back, length)), axis: [1, 0, 0]))
            }
            // (Long ones stand with both axles in the middle of the lane.)
            func pose(at s: Double, wheelbase: Double) -> (position: SIMD3<Float>, orientation: simd_quatf) {
                HeavyVehicles.pose(HeavyVehicles.axles(along: s, wheelbase: wheelbase, route: route, surfaces: surfaces), front: laneHeight(route: route, at: s - wheelbase / 2, oncoming: true) + surfaces.lift(at: s), back: laneHeight(route: route, at: s + wheelbase / 2, oncoming: true) + surfaces.lift(at: s))
            }
            let place = car.kind.isHeavy ? pose(at: car.along, wheelbase: HeavyVehicles.wheelbase(car.kind)) : pose(at: car.along, length: 2.6)
            entity.position = place.position
            entity.orientation = place.orientation
            if car.kind == .motorcycle {
                entity.orientation = place.orientation * RoadVehicles.lean(route: route, along: car.along, speed: car.speed)
            }
            if let trailer = trailers[car.number] {
                let behind = car.kind.isHeavy ? pose(at: car.along + HeavyVehicles.trailer, wheelbase: HeavyVehicles.trailerWheelbase) : pose(at: car.along + RoadVehicles.trailer, length: 2)
                trailer.position = behind.position
                trailer.orientation = behind.orientation
                setClear(trailer, car.clear)
            }
            setClear(entity, car.clear)
            for wheel in vehicleWheels[car.number] ?? [] {
                wheel.entity.orientation = simd_quatf(angle: Float((car.along / Double(wheel.radius)).truncatingRemainder(dividingBy: 2 * .pi)), axis: [1, 0, 0])
            }
            if car.kind == .car, let wheels = bikeWheels[car.number] {
                let spin = simd_quatf(angle: Float((car.along / Double(RoadTraffic.wheelRadius)).truncatingRemainder(dividingBy: 2 * .pi)), axis: [1, 0, 0])
                for wheel in wheels { wheel.orientation = spin }
            }
            if car.isBike, let frames = bikeMeshes[car.look], frames.count == RoadCyclist.frames {
                let frame = frames[RoadCyclist.frame(turns: car.turns)]
                if entity.model?.mesh !== frame { entity.model?.mesh = frame }
                let spin = simd_quatf(angle: Float((car.along / Double(RiderMesh.wheelRadius)).truncatingRemainder(dividingBy: 2 * .pi)), axis: [1, 0, 0])
                for wheel in bikeWheels[car.number] ?? [] { wheel.orientation = spin }
            }
        }
        updateCarBeams(route: route)
        lastGround = keptGround
        updateCarSpray(dt: dt)
        if bikeMeshes.isEmpty, model.settings.cyclists, carStretch != nil { buildCyclists() }
    }

    /// The light of the cars on the road in front of them, by night and in tunnels. The surface stays for some metres and the picture slides on it.
    private func updateCarBeams(route: LocalRoute) {
        let lamps = environment.map { NightSky.lamps(sunElevation: $0.sunElevation) } ?? 0
        let isOn = model.settings.carBeams && model.settings.nightLights && (lamps > 0.01 || tunnelDark > 0.5)
        let lit = isOn ? traffic.cars.filter { ($0.kind == .car || $0.kind.isHeavy) && carEntities[$0.number] != nil && CarLight.clear(ahead: $0.along - distance) > 0.01 } : [], numbers = Set(lit.map(\.number))
        for number in Array(carBeams.keys) where !numbers.contains(number) { carBeams.removeValue(forKey: number)?.entity.removeFromParent() }
        guard !lit.isEmpty, let sampler else { return }
        if carBeamMaterial == nil, let texture = try? makeTexture(rgba: CarLight.pixels(), width: BikeLight.columns, height: BikeLight.rows, mipmaps: true, alpha: true) {
            carBeamMaterial = seeThrough(texture)
            carBeamMaterial?.color.tint = UIColor(red: 1, green: 0.95, blue: 0.84, alpha: 1)
        }
        guard var material = carBeamMaterial else { return }
        var isBuilt = false
        for car in lit {
            let front = car.along - CarLight.start - (car.kind.isHeavy ? car.front - 2.2 : 0)
            // (One new surface in a frame at most.)
            if carBeams[car.number].map({ front > $0.start || front < $0.start - CarLight.spare || $0.tiles != tilesArrived }) ?? true, !isBuilt {
                isBuilt = true
                let mesh = CarLight.mesh(from: front, route: route, surfaces: surfaces, levels: roadLevels) { sampler.height(east: $0, north: $1) }
                guard !mesh.isEmpty, let resource = try? MeshResource.generate(from: [descriptor(mesh, name: "car beam")]) else { continue }
                let entity = carBeams[car.number]?.entity ?? ModelEntity()
                entity.model = ModelComponent(mesh: resource, materials: [material])
                entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                if entity.parent == nil { sceneryRoot.addChild(entity) }
                carBeams[car.number] = (entity, front, tilesArrived)
            }
            guard let beam = carBeams[car.number] else { continue }
            material.textureCoordinateTransform = .init(offset: SIMD2(0, Float((beam.start - front) / CarLight.reach)))
            beam.entity.model?.materials = [material]
            // (By day only when the car is in a tunnel and the rider too, coming up with the darkness.)
            let share = lamps > 0.99 ? 1 : max(lamps, min(max(Float(tunnelDark) * 2 - 1, 0), 1) * CarLight.inTunnel(along: car.along) { roadLevels.resolve(at: $0, ground: 0).mode == .tunnel })
            setClear(beam.entity, car.clear * CarLight.clear(ahead: car.along - distance) * share)
        }
    }

    /// The legs of the cyclists in all colours: on another thread, one after the other, before the first one comes.
    private func buildCyclists() {
        guard !bikesBuilding else { return }
        bikesBuilding = true
        let started = generation
        Task {
            var made: [Int: [MeshResource]] = [:]
            for look in 0..<RoadCyclist.looks {
                let frames = await Task.detached(priority: .utility) { (0..<RoadCyclist.frames).map { RoadCyclist.mesh(frame: $0, look: look) } }.value
                for frame in frames {
                    guard started == generation else { break }
                    if let mesh = try? await MeshResource(from: [figureDescriptor(frame, name: "cyclist \(look)")]) { made[look, default: []].append(mesh) }
                }
            }
            bikesBuilding = false
            if started == generation { bikeMeshes = made }
        }
    }

    /// Water behind the wheels of the nearest car on a wet road, snow where some lies.
    private func updateCarSpray(dt: Double) {
        carSpray.advance(dt)
        // The plough throws the snow from the end of its blade to the edge of the road.
        if tunnelDark < 0.5, let plough = traffic.cars.first(where: { $0.kind == .plough && $0.along > distance - 25 && $0.along < distance + 170 }), let entity = carEntities[plough.number], roadLevels.resolve(at: plough.along, ground: 0).mode != .tunnel {
            carSpray.roll(.carSnow, meters: plough.speed * dt, speed: plough.speed, at: entity.position + entity.orientation.act(HeavyVehicles.throwPlace), forward: entity.orientation.act(HeavyVehicles.throwWay) * 0.8)
            return
        }
        guard model.settings.carSpray, tunnelDark < 0.5, let environment,
              let car = traffic.cars.filter({ $0.kind == .car && $0.along > distance - 25 && $0.along < distance + 130 }).min(by: { abs($0.along - distance - 10) < abs($1.along - distance - 10) }), let entity = carEntities[car.number] else { return }
        // (By the height of the car, not of the rider. No car throws anything up in a tunnel.)
        let inTunnel = roadLevels.resolve(at: car.along, ground: 0).mode == .tunnel
        guard !inTunnel, let kind = GroundPuffKind.ofCar(lies: Double(entity.position.y) > environment.snowLine, precipitation: precipitationKind) else { return }
        spraySide = -spraySide
        carSpray.roll(kind, meters: car.speed * dt, speed: car.speed, at: entity.position + entity.orientation.act(SIMD3(spraySide * Float.random(in: 0.3...0.75), 0.05, 1.7)), forward: entity.orientation.act(SIMD3(0, 0, -1)) * 0.5)
    }
}
