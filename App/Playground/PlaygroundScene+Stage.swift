// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

extension PlaygroundScene {
    /// What a group of features (`SceneGroup`) knows of the scene and how it draws in it. Places: x east, y up, z south (-north); moving things look along -z.
    @MainActor
    final class Stage {
        private unowned let scene: PlaygroundScene
        init(_ scene: PlaygroundScene) { self.scene = scene }

        // MARK: What is there

        var settings: PlaygroundModel.Settings { scene.model.settings }
        /// Season, height of the sun, snow line, sky; `nil` before a course is loaded.
        var environment: LiveEnvironment? { scene.environment }
        var precipitation: PrecipitationKind { scene.precipitationKind }
        var frame: LocalFrame? { scene.frame }
        var route: LocalRoute? { scene.route }
        /// How far the rider is along the course (m), how fast it goes (km/h), and whether it moves.
        var distance: Double { scene.distance }
        var speedKmh: Double { scene.model.speedKmh }
        var isRiding: Bool { scene.model.isPlaying && !scene.waitingNow }
        var rider: SIMD3<Float> { scene.rider.position }
        var forward: SIMD3<Float> { scene.rider.orientation.act(SIMD3(0, 0, -1)) }
        var eye: SIMD3<Float> { scene.camera.position(relativeTo: nil) }
        /// 0 in the open, 1 in a tunnel.
        var tunnelDark: Double { scene.tunnelDark }
        /// Surface, width, ditches and lifts of the ride's way.
        var surfaces: RouteSurfaces { scene.surfaces }
        /// The ground without what is dug and lifted at the way; safe to take along to another thread (as `route`, `surfaces` and `landCover` are).
        var sampler: TerrainSampler? { scene.sampler }
        var landCover: LandCoverMap? { scene.landCover }
        /// The map of a piece of the way (`OSMDetails.length`): houses, streets, trees ...; `nil` until it is there.
        func details(_ piece: Int) -> OSMData? { scene.osmDetailData[piece] }
        /// The homes of a piece as they are drawn now (another object when they were built again); `nil` as long as they are not in the scene.
        func homes(_ piece: Int) -> BuildingMesh.Homes? { scene.detailExtras[piece]?.homes }
        /// Whether the land cover between two distances is there.
        func hasLand(from start: Double, to end: Double) -> Bool {
            guard let route else { return false }
            return OSMWindows.indices(route: route, from: max(start, 0), to: min(end, route.totalMeters)).allSatisfy { k in
                if case .loaded? = scene.osmStatus[k] { return true } else { return false }
            }
        }
        /// Rivers and brooks beside the way between two distances (the narrow ones are not in the land cover); they are there as soon as the land is.
        func waterways(from start: Double, to end: Double) -> [OSMWaterway] {
            guard let route else { return [] }
            return OSMWindows.indices(route: route, from: max(start, 0), to: min(end, route.totalMeters)).flatMap { scene.osmWater[$0]?.waterways ?? [] }
        }
        /// The lakes of the windows of the map that are built. A window is built again and again during a ride, the same lake comes with more than one window:
        /// keep what you place by a cell of the world, not by the lake.
        var lakes: [LakeBoats.Lake] { scene.ringLakes.keys.sorted().flatMap { scene.ringLakes[$0] ?? [] } }
        /// Swans, ducks and herons of these lakes (also when they are switched off), and the lines of the rivers and streams.
        var lakeBirds: [WaterBirds.Group] { scene.lakeBirds.keys.sorted().flatMap { scene.lakeBirds[$0] ?? [] } }
        var lakeHerons: [Herons.Heron] { scene.lakeHerons.keys.sorted().flatMap { scene.lakeHerons[$0] ?? [] } }
        var rivers: [[SIMD2<Double>]] { scene.osmWater.keys.sorted().flatMap { scene.osmWater[$0]?.waterways.map(\.points) ?? [] } }
        /// Goes up with every tile of heights that arrives.
        var tilesArrived: Int { scene.tilesArrived }
        /// Whether the way at a distance is built (road and plants).
        func isBuilt(at distance: Double) -> Bool { scene.chunks[max(Int(distance / PlaygroundScene.chunkLength), 0)] != nil }
        /// Light of unlit things now (linear, 0 ... 1), and how bright lamps are (0 by day ... 1 by night).
        var light: Float { environment.map { Float(SunLight.linear(SunLight.unlitFactor(elevation: $0.sunElevation))) } ?? 1 }
        var lamps: Double { environment.map { Double(NightSky.lamps(sunElevation: $0.sunElevation)) } ?? 0 }

        /// What was true when work on another thread began: compare it afterwards and drop the result if it differs.
        struct Moment: Equatable { fileprivate var generation: Int, course: Int }
        var now: Moment { Moment(generation: scene.generation, course: scene.courseSerial) }

        /// The vehicles that come towards the rider, and how they stand in the scene now.
        var oncoming: [(car: RoadTraffic.Car, position: SIMD3<Float>, orientation: simd_quatf)] { scene.traffic.cars.compactMap { car in scene.carEntities[car.number].map { (car, $0.position, $0.orientation) } } }
        /// Whether the light of the bike is on.
        var hasBikeLight: Bool { scene.tailLight.isEnabled }
        /// Bridges and tunnels of the way near the rider.
        var roadLevels: RoadLevels { scene.roadLevels }

        /// What the wheels or shoes throw up now (`GroundPuffKind.on`), the turns of the pedals or strides so far, and how far behind the rider the camera is (m; 0 = at the eyes).
        var thrown: GroundPuffKind? { scene.thrownKind }
        var phase: Double { scene.crankPhase }
        var sport: LiveSport { scene.model.sport }
        var cameraBehind: Double { scene.model.cameraMode.behindDistance(for: scene.model.sport) }
        /// Whether there is open water at a place on the way: a ford at a distance along it, or a puddle.
        func isWater(at place: SIMD3<Float>, along: Double) -> Bool {
            guard environment?.season != .winter else { return false }
            if scene.waterFords.values.contains(where: { $0.contains { $0.contains(along) } }) { return true }
            let k = max(Int(along / PlaygroundScene.chunkLength), 0)
            return (k - 1...k + 1).contains { scene.chunks[$0] != nil && scene.puddlePlaces[$0]?.contains { $0.contains(place) } == true }
        }

        // MARK: Heights

        /// The ground as it is drawn near the way (with its ditch); `nil` where the fine heights are not there yet.
        func drawnGround(east: Double, north: Double) -> Double? {
            guard let route, let height = sampler?.nearHeight(east: east, north: north) else { return nil }
            return height - surfaces.trench(route: route, east: east, north: north)
        }
        /// The top of the road (also on bridges and in tunnels) at a place on it and its distance along the course.
        func road(east: Double, north: Double, at distance: Double) -> Double {
            let kept = scene.lastGround
            defer { scene.lastGround = kept }
            return scene.roadHeight(east: east, north: north, at: distance) + surfaces.lift(at: distance)
        }

        // MARK: Drawing

        /// Meshes for things that move or are few (`body`), made on another thread. Nothing comes back when the scene was built again meanwhile.
        func meshes(_ name: String, _ make: @escaping @Sendable () -> [MeshData]) async -> [MeshResource]? {
            let started = now
            var made: [MeshResource] = []
            for mesh in await Task.detached(priority: .utility, operation: make).value {
                guard let resource = try? await MeshResource(from: [scene.figureDescriptor(mesh, name: name)]) else { return nil }
                made.append(resource)
            }
            return started == now ? made : nil
        }
        /// A thing that moves, in the colours of `ObjectPalette`, softly shaded, in the light of the hour and in the fog; it is in the scene at once.
        func body(_ mesh: MeshResource) -> ModelEntity? { scene.vehicle(mesh) }
        /// Many things that stand, in one mesh with places of the world; shaded and fogged as houses and map objects are.
        func standing(_ mesh: MeshData, name: String) async -> ModelEntity? {
            let started = now
            guard !mesh.isEmpty, let resource = try? await MeshResource(from: [scene.descriptor(mesh, name: name, shaded: true, receives: true)]), started == now, let material = scene.objectMaterial else { return nil }
            let entity = ModelEntity(mesh: resource, materials: [material])
            scene.sceneryRoot.addChild(entity)
            scene.registerHaze(entity, kind: .palette)
            scene.castSoftly(entity, mesh)
            return entity
        }
        /// A mesh as it is (its own `uv` and normals), for materials of your own.
        func plain(_ mesh: MeshData, name: String) async -> MeshResource? { try? await MeshResource(from: [scene.descriptor(mesh, name: name)]) }
        /// Adds an entity with a material of its own. It casts no shadow.
        func add(_ entity: Entity) {
            entity.components.set(DynamicLightShadowComponent(castsShadow: false))
            scene.sceneryRoot.addChild(entity)
        }
        /// Takes an entity with all its children out of the scene.
        func remove(_ entity: Entity) {
            func forget(_ one: Entity) {
                scene.hazeTargets[ObjectIdentifier(one)] = nil
                for child in one.children { forget(child) }
            }
            forget(entity)
            entity.removeFromParent()
        }
        /// 0: invisible ... 1: solid.
        func setClear(_ entity: ModelEntity, _ clear: Float) { scene.setClear(entity, clear) }
        /// How much of a thing the fog hides at a distance (for materials that the scene does not fog).
        func haze(_ distance: Double) -> Double { Double(environment?.sky.objectHaze(distance: distance) ?? 0) }

        func texture(rgba: [UInt8], width: Int, height: Int, mipmaps: Bool = true, alpha: Bool = false) -> TextureResource? {
            try? scene.makeTexture(rgba: rgba, width: width, height: height, mipmaps: mipmaps, alpha: alpha)
        }
        /// An unlit, transparent material seen from both sides that writes no depth.
        func seeThrough(_ texture: TextureResource) -> UnlitMaterial { scene.seeThrough(texture) }
        /// The order of things in the sky: behind the clouds.
        var skyOrder: ModelSortGroup { scene.skyOrder }
    }
}

typealias SceneStage = PlaygroundScene.Stage
