// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: houses, lifts, yards, lettering and other things of the map.
extension PlaygroundScene {
    /// Turns the blades of wind turbines and windmills (a few entities at most, so every frame is fine); the angle is reduced to one turn so that it stays exact.
    func updateRotors(dt: Double) {
        guard !detailRotors.isEmpty else { return }
        rotorClock += dt
        for rotors in detailRotors.values {
            for rotor in rotors where rotor.entity.parent != nil {
                let angle = Float((Double(rotor.radiansPerSecond) * rotorClock).truncatingRemainder(dividingBy: 2 * .pi))
                rotor.entity.orientation = simd_quatf(angle: angle, axis: rotor.axis)
            }
        }
    }

    /// Makes the cabins and chairs of the lifts that are new and takes away those whose detail pieces are gone.
    func assembleLifts() {
        var kept: [DrawnLift] = []
        for line in detailLifts.sorted(by: { $0.key < $1.key }).flatMap(\.value) where !kept.contains(where: { $0.line.isSameLift(as: line) }) {
            if let index = drawnLifts.firstIndex(where: { $0.line == line }) {
                kept.append(drawnLifts.remove(at: index))
                continue
            }
            kept.append(DrawnLift(line: line, carriers: []))
        }
        for lift in drawnLifts { for entity in lift.carriers { entity.removeFromParent() } }
        drawnLifts = kept
        chunkTriangles[Self.liftTriangles] = kept.isEmpty ? nil : kept.reduce(0) { $0 + $1.line.count * LiftLine.mesh($1.line.carrier).triangleCount }
        updateLifts(dt: 0)
    }

    /// Hangs up the cabins and chairs of new lifts, a few in each frame: all 60 of a long one at once took up to 10 ms.
    private func hangCarriers() {
        guard let objectMaterial, let n = drawnLifts.firstIndex(where: { $0.carriers.count < $0.line.count }) else { return }
        let line = drawnLifts[n].line
        if liftMeshes[line.carrier] == nil {
            liftMeshes[line.carrier] = try? MeshResource.generate(from: [descriptor(LiftLine.mesh(line.carrier), name: "lift carrier", shaded: true)])
        }
        guard let mesh = liftMeshes[line.carrier] else { return }
        for _ in 0..<min(6, line.count - drawnLifts[n].carriers.count) {
            let entity = ModelEntity(mesh: mesh, materials: [objectMaterial])
            sceneryRoot.addChild(entity)
            registerHaze(entity, kind: .palette)
            drawnLifts[n].carriers.append(entity)
        }
    }

    /// The cabins and chairs move along their cables (also while the ride is paused, like the blades of the turbines).
    func updateLifts(dt: Double) {
        guard !drawnLifts.isEmpty else { return }
        liftClock += dt
        hangCarriers()
        for lift in drawnLifts {
            for (index, entity) in lift.carriers.enumerated() {
                let place = lift.line.place(index, at: liftClock)
                entity.position = place.position
                entity.orientation = simd_quatf(angle: place.yaw, axis: [0, 1, 0])
                if entity.isEnabled != place.isFree { entity.isEnabled = place.isFree }
            }
        }
    }

    // MARK: Things of the way, made ahead of time

    /// Makes the small meshes and pictures of what comes along on the way: each used to hold up the ride for 2 to 10 ms when the first car, herd or boat came.
    /// What is not there yet when it is needed is made on the spot.
    func prepareThings() {
        guard let environment else { return }
        let started = generation, shaper = shaper, settings = model.settings, light = SunLight.unlitFactor(elevation: environment.sunElevation)
        Task {
            let made = await shaper.make(await Task.detached(priority: .utility) { Self.things(settings) }.value)
            guard started == generation else { return }
            if herdMeshes.isEmpty {
                let all = (0..<HerdLife.looks).compactMap { look in
                    made["body \(look)"].flatMap { body in made["head \(look)"].flatMap { head in made["leg \(look)"].map { (body: body, head: head, leg: $0) } } }
                }
                if all.count == HerdLife.looks { herdMeshes = all }
            }
            for look in 0..<RoadTraffic.looks where carMeshes[look] == nil { carMeshes[look] = made["car \(look)"] }
            for (n, wheel) in Self.wheels.enumerated() where vehicleWheelMeshes[wheel] == nil { vehicleWheelMeshes[wheel] = made["wheel \(n)"] }
            carWheelMesh = carWheelMesh ?? made["car wheel"]
            birdMesh = birdMesh ?? made["bird"]
            if trainMeshes == nil, let first = made["cab car"], let other = made["carriage"] { trainMeshes = (first, other) }
            if gliderMeshes.isEmpty {
                let all = (0..<Paragliders.looks).compactMap { made["paraglider \($0)"] }
                if all.count == Paragliders.looks { gliderMeshes = all }
            }
            for name in ["sloop", "rowing boat", "oar 1", "oar -1"] where boatMeshes[name] == nil { boatMeshes[name] = made[name] }
            if puffTexture == nil {
                let pixels = await Task.detached(priority: .utility) { GroundPuffs.texture() }.value, texture = try? await loadTexture(rgba: pixels, width: 64, height: 64, mipmaps: true, alpha: true)
                puffTexture = puffTexture ?? texture
            }
            if settings.boats, settings.boatWakes {
                let pixels = await Task.detached(priority: .utility) { BoatWake.pixels(light: light) }.value
                let texture = try? await loadTexture(rgba: pixels, width: BoatWake.columns, height: BoatWake.rows, mipmaps: true, alpha: true)
                if started == generation, wakeMaterial == nil, let texture { wakeMaterial = seeThrough(texture) }
            }
        }
    }

    /// The wheels of the big vehicles and the motorcycles, one of each form.
    nonisolated static let wheels = Array(Set((RoadVehicles.motorcycleWheels + (0..<RoadVehicles.looks).flatMap { RoadVehicles.tractorWheels(look: $0) } + RoadVehicles.trailerWheels
        + [RoadTraffic.Kind.plough, .timber, .coach].flatMap { HeavyVehicles.wheels($0) } + HeavyVehicles.trailerWheels).map(\.form)))

    nonisolated static func things(_ settings: PlaygroundModel.Settings) -> [MeshShaper.Order] {
        var orders: [MeshShaper.Order] = [.init(mesh: BirdFlight.mesh(), name: "bird")]
        func add(_ name: String, _ mesh: MeshData) { orders.append(.init(mesh: mesh, name: name, isFigure: true)) }
        for look in 0..<HerdLife.looks {
            let parts = HerdLife.meshes(look: look)
            for (name, mesh) in [("body", parts.body), ("head", parts.head), ("leg", parts.leg)] { orders.append(.init(mesh: mesh, name: "\(name) \(look)", shaded: true, receives: true)) }
        }
        if settings.cars {
            for look in 0..<RoadTraffic.looks { add("car \(look)", RoadTraffic.mesh(look: look, wheels: !settings.turningWheels)) }
            add("car wheel", RoadTraffic.wheel())
        }
        if settings.turningWheels { for (n, wheel) in wheels.enumerated() { add("wheel \(n)", RoadVehicles.mesh(of: wheel)) } }
        if settings.trains {
            add("cab car", RailTraffic.mesh(isFirst: true))
            add("carriage", RailTraffic.mesh(isFirst: false))
        }
        if settings.paragliders { for look in 0..<Paragliders.looks { add("paraglider \(look)", Paragliders.mesh(look: look)) } }
        if settings.boats {
            add("sloop", LakeBoats.mesh(.sailing))
            add("rowing boat", LakeBoats.mesh(.rowing))
            for side in [1, -1] { add("oar \(side)", LakeBoats.oarMesh(side: Float(side))) }
        }
        return orders
    }

    /// The surfaces of streets from the map in the scene.
    func streetEntity(_ resource: MeshResource?) -> ModelEntity? {
        guard let resource, let material = roadMaterial(.streets, band: 0) else { return nil }
        let entity = ModelEntity(mesh: resource, materials: [material])
        receiveShadows(entity)
        sceneryRoot.addChild(entity)
        registerHaze(entity, kind: .road(.streets))
        return entity
    }

    /// Builds the houses, streets, railways and platforms of the pieces near the rider (again when terrain heights have arrived since
    /// something had to be left out).
    func updateDetailMeshes() {
        guard let route, let sampler else { return }
        guard !waitsForRoads else { return }
        // Pieces the rider has left behind are taken down. Their map data stays, so they are built again when the rider comes back.
        let wanted = Set(OSMDetails.indices(route: route, from: distance - 600, to: distance + 2500))
        let here = route.point(at: distance)
        for j in Array(detailComplete.keys) where !wanted.contains(j) {
            let start = Double(j) * OSMDetails.length
            if SceneryDetail.passes(route: route, from: start, to: min(start + OSMDetails.length, route.totalMeters), within: SceneryDetail.mapObjectReach,
                                    of: here) { continue }
            removeDetailMesh(j)
            detailComplete[j] = nil
            detailTileCount[j] = nil
        }
        guard detailBuilding.isEmpty else { return }
        for j in OSMDetails.indices(route: route, from: distance - 600, to: distance + 2500) {
            guard let data = osmDetailData[j], !(data.buildings.isEmpty && data.streets.isEmpty && data.railways.isEmpty && data.bridges.isEmpty
                                                 && data.barriers.isEmpty && data.signs.isEmpty && data.wires.isEmpty && data.cliffs.isEmpty && data.boulders.isEmpty && data.furniture.isEmpty && data.polygons.isEmpty && data.landmarks.isEmpty && data.piers.isEmpty && data.destinations.isEmpty && pieceStairs[j] == nil) else { continue }
            if detailComplete[j] == true { continue }
            if let seen = detailTileCount[j], seen == tilesArrived { continue }
            detailTileCount[j] = tilesArrived
            detailBuilding.insert(j)
            let snapshot = sampler
            let started = generation
            let serial = courseSerial
            // (The roads of the ride. Paths are narrower, but the streets that meet them are treated separately.)
            let roadWidth = Double((model.settings.surface.isPath ? .asphalt : model.settings.surface).width)
            let way = surfaces
            // (A junction just behind the end of the piece has its board on it.)
            let destinations = [j, j + 1].compactMap { osmDetailData[$0]?.destinations }.flatMap { $0 }
            let tint = Self.labelTint(environment), isNight = lampMaterial != nil, isFoggy = veilShare > 0.02, hasMoths = mothsFly, land = landCover, smokes = smokeAmount > 0, season = environment?.season ?? .summer, isWinter = season == .winter, hasIcicles = model.settings.icicles && isWinter
            let hasFountains = model.settings.fountains && environment.map { WaterJets.hasWater(season: $0.season) } ?? false
            let flights = pieceStairs[j] ?? [], snowLine = environment?.snowLine ?? .infinity
            Task.detached(priority: .utility) {
                // Where the finest heights are not in yet (after a jump along the course), the things stand on the coarse ground that is drawn there,
                // which can be metres off: such a piece counts as unfinished and is built again when more tiles have arrived.
                var coarse = 0
                let heightAt: (Double, Double) -> Double? = { east, north in
                    if let fine = snapshot.nearHeight(east: east, north: north) { return fine }
                    coarse += 1
                    return snapshot.height(east: east, north: north)
                }
                _ = StreetTexture.pixels          // (baked here once and not on the main thread)
                var mesh = MeshData(), extras = DetailExtras()
                let houses = BuildingMesh.build(data.buildings, heightAt: heightAt, avoiding: route, texturedWalls: true)
                mesh.append(houses.mesh)
                extras.homes = .init(houses.homes)
                if hasIcicles { let ice = Icicles.mesh(eaves: houses.eaves, near: route); mesh.append(ice); extras.icicles = ice.triangleCount / 4 }
                let streets = StreetMesh.build(streets: data.streets, railways: data.railways, heightAt: heightAt, avoiding: route, roadWidth: roadWidth,
                                               bridges: data.bridges, tunnels: data.tunnels, surfaces: way, textured: true, snowLine: snowLine)
                mesh.append(streets.mesh)
                let barriers = BarrierMesh.build(barriers: data.barriers, heightAt: heightAt, avoiding: route, roadClearance: roadWidth / 2 + 0.6)
                mesh.append(barriers.mesh)
                let signs = TrafficSignMesh.build(signs: data.signs, route: route, heightAt: heightAt)
                mesh.append(signs.mesh)
                let wires = WireMesh.build(wires: data.wires, heightAt: heightAt, avoiding: route)
                mesh.append(wires.mesh)
                let rocks = CliffMesh.build(cliffs: data.cliffs, boulders: data.boulders, heightAt: heightAt, avoiding: route)
                mesh.append(rocks.mesh)
                let furniture = FurnitureMesh.build(furniture: data.furniture, route: route, heightAt: heightAt, isWinter: isWinter)
                mesh.append(furniture.mesh)
                if hasFountains, !furniture.fountains.isEmpty {
                    extras.fountains = furniture.fountains.count
                    extras.moving.append((.fountain, WaterJets.mesh(.fountain, at: furniture.fountains)))
                }
                // (A lamp near the end of a piece is in the data of both.)
                let lamps = isNight ? furniture.lamps.filter { Int($0.along / OSMDetails.length) == j } : []
                var lampLight = MeshData()
                if let first = lamps.map(\.along).min(), let last = lamps.map(\.along).max() {
                    let levels = land.map { RoadLevels.make(route: route, landCover: $0, from: first - 300, to: last + 300, heightAt: { snapshot.height(east: $0, north: $1) }) } ?? RoadLevels()
                    lampLight = LampLight.mesh(lamps: lamps, route: route, surfaces: way, levels: levels, heightAt: heightAt)
                }
                let veil = isFoggy ? FogGlow.mesh(lamps: lamps, route: route) : MeshData()
                let moths = hasMoths ? Floaters.mesh(Floaters.moths(lamps: lamps)) : MeshData()
                let smoke = smokes ? ChimneySmoke.mesh(chimneys: houses.chimneys, near: route) : MeshData()
                let crops = CropMesh.build(fields: data.polygons, heightAt: heightAt, avoiding: route, season: season)
                // (Vines, orchards and hedges: one more picture beside those of the walls.)
                var greenery = crops.mesh
                greenery.append(barriers.hedges)
                var walls = houses.walls
                walls[GreeneryTexture.wallIndex] = GreeneryTexture.mapped(greenery)
                let landmarks = LandmarkMesh.build(landmarks: data.landmarks, route: route, spinning: true, heightAt: heightAt)
                mesh.append(landmarks.mesh)
                let crossings = LevelCrossingMesh.build(crossings: LevelCrossingMesh.crossings(railways: data.railways, route: route), route: route,
                                                        roadWidth: roadWidth, heightAt: heightAt)
                mesh.append(crossings.mesh)
                let piers = PierMesh.build(piers: data.piers, heightAt: heightAt)
                mesh.append(piers.mesh)
                let stairs = StairMesh.build(stairs: flights, route: route, surfaces: way, snowLine: snowLine, heightAt: heightAt)
                mesh.append(stairs.mesh)
                let start = Double(j) * OSMDetails.length
                let boards = DirectionSignMesh.build(boards: DirectionSignMesh.boards(destinations, route: route), in: start..<(start + OSMDetails.length), route: route,
                                                     surfaces: way, heightAt: heightAt)
                mesh.append(boards.mesh)
                let lettering = SignPainter.paint(signs.labels + furniture.labels + boards.labels, tint: tint)
                let skippedParts = houses.skipped + streets.skipped + barriers.skipped + signs.skipped + wires.skipped + rocks.skipped
                    + furniture.skipped + crops.skipped + landmarks.skipped + crossings.skipped + piers.skipped + stairs.skipped + boards.skipped + coarse
                await self.finishDetailMesh(j, mesh, streets.roads, walls, landmarks.rotors, wires.lifts, stairs.climbs, furniture.lights, lampLight, veil, moths, landmarks.beacons, smoke, lettering, extras, flights, way, skippedParts,
                                            started, serial)
            }
            return
        }
    }

    private func removeDetailMesh(_ j: Int) {
        detailEntities[j]?.removeFromParent()
        detailEntities[j] = nil
        for entity in detailWallEntities[j] ?? [] { entity.removeFromParent() }
        detailWallEntities[j] = nil
        for rotor in detailRotors[j] ?? [] { rotor.entity.removeFromParent() }
        detailRotors[j] = nil
        for light in detailLights.removeValue(forKey: j) ?? [] { for lamp in light.lamps { lamp.removeFromParent() } }
        detailClimbs[j] = nil
        detailLamps.removeValue(forKey: j)?.removeFromParent()
        detailBeacons.removeValue(forKey: j)?.removeFromParent()
        for one in detailMoving.removeValue(forKey: j) ?? [] { one.entity.removeFromParent() }
        detailSmoke.removeValue(forKey: j)?.removeFromParent()
        detailLabels.removeValue(forKey: j)?.removeFromParent()
        if detailLifts.removeValue(forKey: j) != nil { assembleLifts() }
        detailExtras[j] = nil
        chunkTriangles[-10_000 - j] = nil
    }

    private func finishDetailMesh(_ j: Int, _ mesh: MeshData, _ streets: MeshData, _ walls: [Int: MeshData], _ rotors: [LandmarkMesh.Rotor], _ lifts: [LiftLine],
                                  _ climbs: [StairMesh.Climb], _ lights: [TrafficLight], _ lampLight: MeshData, _ veil: MeshData, _ moths: MeshData, _ beacons: [SIMD3<Float>], _ smoke: MeshData, _ lettering: SignPainter.Lettering?, _ extras: DetailExtras, _ flights: [OSMStairs], _ way: RouteSurfaces, _ skipped: Int, _ started: Int, _ serial: Int) async {
        var orders: [MeshShaper.Order] = []
        if started == generation, serial == courseSerial {
            let hasRelief = surfacesLit && model.settings.render.contains(.normals)
            orders = [.init(mesh: mesh, name: "details \(j)", shaded: true, receives: true), .init(mesh: streets, name: "streets \(j)", facesSun: true), .init(mesh: lampLight, name: "lamp light \(j)"),
                      .init(mesh: veil, name: "fog light \(j)"), .init(mesh: moths, name: "moths \(j)"), .init(mesh: smoke, name: "smoke \(j)")]
            if let lettering { orders.append(.init(mesh: lettering.mesh, name: "signs \(j)")) }
            orders += walls.map { .init(mesh: $1, name: "walls \(j) \($0)", receives: true, hasTangents: hasRelief) }
            orders += rotors.enumerated().map { .init(mesh: $1.mesh, name: "rotor \(j) \($0)", shaded: true) }
            orders += extras.moving.map { .init(mesh: $0.1, name: "\($0.0.rawValue) \(j)") }
            orders += Set(lifts.map(\.carrier)).filter { liftMeshes[$0] == nil }.map { .init(mesh: LiftLine.mesh($0), name: "lift \($0)", shaded: true) }
        }
        async let pictures: Void = orders.isEmpty ? () : prepare(roads: streets.isEmpty ? [] : [.streets], walls: walls.filter { !$1.isEmpty }.keys.sorted())
        let made = await shaper.make(orders)
        await pictures
        var signs: TextureResource?
        if !orders.isEmpty, let lettering { signs = try? await TextureResource(image: lettering.image, withName: nil, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)) }
        enqueue("details \(j)") { [self] in
            detailBuilding.remove(j)
            guard started == generation, serial == courseSerial else { return }
            detailComplete[j] = skipped == 0
            // Stairs or the kind of the way became known while this was being built: it is built once more.
            let start = Double(j) * OSMDetails.length
            if flights != pieceStairs[j] ?? [] || surfaces.differs(from: way, from: start, to: start + OSMDetails.length) {
                detailComplete[j] = nil
                detailTileCount[j] = nil
            }
            removeDetailMesh(j)
            detailExtras[j] = extras
            var triangles = 0
            if let objectMaterial, let resource = made["details \(j)"] {
                let entity = ModelEntity(mesh: resource, materials: [objectMaterial])
                sceneryRoot.addChild(entity)
                detailEntities[j] = entity
                registerHaze(entity, kind: .palette)
                castSoftly(entity, mesh)
                triangles += mesh.triangleCount
            }
            // The walls: one entity per wall colour, with the tiled texture of that colour (brick, stone, boards, plaster ...).
            var wallEntities: [ModelEntity] = []
            for (index, wallMesh) in walls.sorted(by: { $0.key < $1.key }) where !wallMesh.isEmpty {
                guard let material = wallMaterial(index, band: 0), let resource = made["walls \(j) \(index)"] else { continue }
                let entity = ModelEntity(mesh: resource, materials: [material])
                entity.name = "wall \(index)"
                sceneryRoot.addChild(entity)
                wallEntities.append(entity)
                registerHaze(entity, kind: .wall(index))
                castSoftly(entity, wallMesh)
                triangles += wallMesh.triangleCount
            }
            // (Taken down together with the walls.)
            if let entity = streetEntity(made["streets \(j)"]) {
                wallEntities.append(entity)
                triangles += streets.triangleCount
            }
            detailWallEntities[j] = wallEntities
            // Turning blades: a mesh around the hub in an entity of its own, placed at the hub and turned about the axis of the rotor in `updateRotors`.
            var spinning: [SpinningRotor] = []
            if let objectMaterial {
                for (n, rotor) in rotors.enumerated() where !rotor.mesh.isEmpty {
                    guard let resource = made["rotor \(j) \(n)"] else { continue }
                    let entity = ModelEntity(mesh: resource, materials: [objectMaterial])
                    entity.position = rotor.pivot
                    sceneryRoot.addChild(entity)
                    registerHaze(entity, kind: .palette)
                    spinning.append(SpinningRotor(entity: entity, axis: rotor.axis, radiansPerSecond: rotor.radiansPerSecond))
                    triangles += rotor.mesh.triangleCount
                }
            }
            detailRotors[j] = spinning
            if !climbs.isEmpty { detailClimbs[j] = climbs }
            if !lights.isEmpty { addLights(lights, j) }
            if let signs, let mesh = made["signs \(j)"] { addLettering(signs, mesh, j) }
            if let lampMaterial, let resource = made["lamp light \(j)"] {
                let entity = ModelEntity(mesh: resource, materials: [lampMaterial])
                sceneryRoot.addChild(entity)
                detailLamps[j] = entity
                if let ball = made["fog light \(j)"] {
                    let glow = ModelEntity(mesh: ball, materials: veilMaterial.map { [$0] } ?? [])
                    glow.name = "veil"
                    glow.isEnabled = veilMaterial != nil          // (without a material it would be drawn in stripes)
                    entity.addChild(glow)
                }
                if let swarm = made["moths \(j)"] {
                    let around = ModelEntity(mesh: swarm, materials: floaterGraphs[.moths].map { [$0] } ?? [])
                    around.name = "moths"
                    around.isEnabled = floaterGraphs[.moths] != nil
                    around.model?.boundsMargin = 2
                    entity.addChild(around)
                }
                triangles += lampLight.triangleCount
            }
            addBeacons(beacons, j)
            for (kind, mesh) in extras.moving {
                guard let entity = addMoving(kind, made["\(kind.rawValue) \(j)"]) else { continue }
                detailMoving[j, default: []].append((kind, entity))
                triangles += mesh.triangleCount
            }
            if let resource = made["smoke \(j)"] {
                let entity = ModelEntity(mesh: resource, materials: [])
                entity.model?.boundsMargin = ChimneySmoke.margin
                entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                sceneryRoot.addChild(entity)
                detailSmoke[j] = entity
                show(smokeOf: entity)
                triangles += smoke.triangleCount
            }
            if !lifts.isEmpty {
                detailLifts[j] = lifts
                for carrier in Set(lifts.map(\.carrier)) where liftMeshes[carrier] == nil { liftMeshes[carrier] = made["lift \(carrier)"] }
                assembleLifts()
            }
            if triangles > 0 { chunkTriangles[-10_000 - j] = triangles } else { chunkTriangles[-10_000 - j] = nil }
        }
    }

    /// Water of fountains and sprinklers, laundry. It stays hidden until its material is loaded.
    private func addMoving(_ kind: MovingKind, _ resource: MeshResource?) -> ModelEntity? {
        guard let resource else { return nil }
        let entity = ModelEntity(mesh: resource, materials: [])
        entity.model?.boundsMargin = kind.margin
        entity.components.set(DynamicLightShadowComponent(castsShadow: false))
        sceneryRoot.addChild(entity)
        show(kind, on: entity)
        loadMoving(kind)
        return entity
    }

    func removeYard(_ j: Int) {
        guard let yard = yards.removeValue(forKey: j) else { return }
        yard.stands?.removeFromParent()
        for one in yard.moving { one.entity.removeFromParent() }
    }

    func updateYards(dt: Double) {
        // (They come in softly, once the materials are there.)
        for (j, yard) in yards where yard.clear < 1 && (movingProblem != nil || yard.moving.allSatisfy { $0.entity.isEnabled }) {
            let clear = min(yard.clear + Float(dt) / 1.5, 1)
            yards[j]?.clear = clear
            for entity in [yard.stands].compactMap({ $0 }) + yard.moving.map(\.entity) { setClear(entity, clear) }
        }
        yardCheck -= dt
        guard yardCheck <= 0, !yardBuilding, let route, let sampler, let environment, let land = landCover else { return }
        yardCheck = 0.6
        let weather = model.settings.weather.precipitation
        let wishes = YardLife.Wishes(sprinklers: model.settings.sprinklers && WaterJets.sprinkle(season: environment.season, sunElevation: environment.sunElevation, precipitation: weather),
                                     laundry: model.settings.laundry && YardLife.hangsOut(season: environment.season, sunElevation: environment.sunElevation, precipitation: weather), scarecrows: model.settings.scarecrows)
        let wanted = OSMDetails.indices(route: route, from: distance - 300, to: distance + 900)
        for j in Array(yards.keys) where !wanted.contains(j) { removeYard(j) }
        guard wishes.sprinklers || wishes.laundry || wishes.scarecrows, objectMaterial != nil else { return }
        // (The land and the houses have to be known first.)
        guard let j = wanted.first(where: { j in
            guard yards[j].map({ $0.isOpen && $0.tiles != tilesArrived }) ?? true, osmDetailData[j] != nil else { return false }
            let start = Double(j) * OSMDetails.length
            return [start + 1, min(start + OSMDetails.length, route.totalMeters) - 1].allSatisfy { if case .loaded? = osmStatus[OSMWindows.index(atDistance: $0, route: route)] { true } else { false } }
        }), let data = osmDetailData[j] else { return }
        yardBuilding = true
        let started = generation, serial = courseSerial, tiles = tilesArrived, season = environment.season, way = surfaces
        // (Houses of the next piece can stand near too.)
        let houses = [j - 1, j, j + 1].compactMap { osmDetailData[$0] }.flatMap(\.buildings).map(\.ring)
        Task {
            let piece = await Task.detached(priority: .utility) {
                let ground = YardLife.Ground(landClass: { land.landClass(east: $0.x, north: $0.y) }, houses: houses, streets: data.streets.map(\.points), rows: data.polygons.filter { $0.crop != nil }.map(\.ring),
                                             heightAt: { east, north in sampler.nearHeight(east: east, north: north).map { $0 - way.trench(route: route, east: east, north: north) } })
                return YardLife.piece(route: route, from: Double(j) * OSMDetails.length, to: Double(j + 1) * OSMDetails.length, season: season, seed: 7, wishes: wishes, homes: data.buildings.filter(\.isHome).map(\.ring), on: ground)
            }.value
            let made = started == generation ? await shaper.make([.init(mesh: piece.mesh, name: "yards", shaded: true, receives: true),
                                                                  .init(mesh: piece.water, name: MovingKind.sprinkler.rawValue), .init(mesh: piece.laundry, name: MovingKind.laundry.rawValue)]) : [:]
            yardBuilding = false
            guard started == generation, serial == courseSerial else { return }
            let clear = yards[j]?.clear ?? 0          // (one that is made again does not fade in again)
            removeYard(j)
            var yard = Yard(sprinklers: piece.sprinklers, lines: piece.lines, scarecrows: piece.scarecrows, tiles: tiles, isOpen: piece.isOpen, clear: clear)
            if let objectMaterial, let resource = made["yards"] {
                let entity = ModelEntity(mesh: resource, materials: [objectMaterial])
                sceneryRoot.addChild(entity)
                registerHaze(entity, kind: .palette)
                castSoftly(entity, piece.mesh)
                yard.stands = entity
            }
            for kind in [MovingKind.sprinkler, .laundry] { if let entity = addMoving(kind, made[kind.rawValue]) { yard.moving.append((kind, entity)) } }
            for entity in [yard.stands].compactMap({ $0 }) + yard.moving.map(\.entity) { setClear(entity, clear) }
            yards[j] = yard
        }
    }

    func show(_ kind: MovingKind, on entity: ModelEntity) {
        entity.isEnabled = false
        guard var material = movingGraphs[kind], let environment else { return }
        do {
            try material.setParameter(name: WaterJetGraph.Input.light.rawValue, value: .float(SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation))))
            entity.model?.materials = [material]
            entity.isEnabled = true
        } catch { movingProblem = String(describing: error) }
    }

    private func loadMoving(_ kind: MovingKind) {
        guard movingGraphs[kind] == nil, movingProblem == nil, movingLoading.insert(kind).inserted else { return }
        Task {
            do {
                let graph = kind.graph
                var material = try await ShaderGraphMaterial(named: graph.path, from: Data(graph.text.utf8))
                material.writesDepth = kind == .laundry
                material.faceCulling = .none
                movingGraphs[kind] = material
                for one in Array(detailMoving.values.joined()) + yards.values.flatMap(\.moving) where one.kind == kind { show(kind, on: one.entity) }
            } catch { movingProblem = String(describing: error) }
            movingLoading.remove(kind)
        }
    }

    /// How bright the lettering is: as the boards it stands on.
    private static func labelTint(_ environment: LiveEnvironment?) -> Double {
        environment.map { Double(SunLight.unlitFactor(elevation: $0.sunElevation)) } ?? 1
    }

    /// The lamps shine by themselves: the same colours by day and at night.
    private func addLights(_ lights: [TrafficLight], _ j: Int) {
        let colours: [UIColor] = [UIColor(red: 1, green: 0.12, blue: 0.08, alpha: 1), UIColor(red: 1, green: 0.72, blue: 0.05, alpha: 1), UIColor(red: 0.1, green: 0.95, blue: 0.45, alpha: 1)]
        let mesh = MeshResource.generateSphere(radius: 0.085), materials = colours.map { UnlitMaterial(color: $0) }
        detailLights[j] = lights.map { light in
            (light, TrafficLight.Lamp.allCases.map { lamp in
                let entity = ModelEntity(mesh: mesh, materials: [materials[lamp.rawValue]])
                entity.position = light.place(lamp)
                entity.isEnabled = false
                sceneryRoot.addChild(entity)
                return entity
            })
        }
    }

    func updateLights() {
        for (light, lamps) in detailLights.values.joined() {
            let phase = light.phase(rider: distance)
            for lamp in TrafficLight.Lamp.allCases {
                let on = TrafficLight.shines(lamp, in: phase)
                if lamps[lamp.rawValue].isEnabled != on { lamps[lamp.rawValue].isEnabled = on }
            }
        }
    }

    private func addLettering(_ texture: TextureResource, _ mesh: MeshResource, _ j: Int) {
        var material = UnlitMaterial()
        material.color = .init(tint: .white, texture: .init(texture))
        let entity = ModelEntity(mesh: mesh, materials: [material])
        sceneryRoot.addChild(entity)
        detailLabels[j] = entity
    }
}
