// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Street furniture from the map beside the route: street lamps (a 6 m post with an arm and a lamp over the road), benches (facing the road),
/// bus stops (a post with a yellow sign), traffic signals (a post with a black head and three lights), picnic tables (table and two benches),
/// shelters (four posts and a roof), fountains (a round basin with a jet), bollards (a short white post with a red band) and gates
/// (a red post with an opened white boom, as a lift gate on a forest road),
/// guideposts (a wooden post with yellow direction plates, as on hiking trails) and information boards (two posts and a panel), waste baskets (a dark bin on a post) and bicycle racks (a row of metal loops). Placed like the traffic signs
/// (`TrafficSignMesh.placement`): within 30 m of the route, moved out of the road when the map puts them nearer.
public enum FurnitureMesh {
    public struct Result: Sendable {
        public var mesh = MeshData()
        /// Things left out because the terrain height there is not loaded yet.
        public var skipped = 0
        public var count = 0
        /// What stands on the guideposts.
        public var labels: [SignLabel] = []
        /// The traffic lights: their lamps are not in the mesh, because they change.
        public var lights: [TrafficLight] = []
        /// The street lamps, for their light (`LampLight`).
        public var lamps: [LampLight.Lamp] = []
    }

    public static let lampHeight: Float = 6
    static let lampArm: Float = 1.4
    public static let signalHeight: Float = 3.5

    public static func build(into mesh: inout MeshData, base: SIMD3<Float>, facing: SIMD2<Float>, toRoad: SIMD2<Float>, kind: FurnitureKind) {
        func unit(_ v: SIMD2<Float>, fallback: SIMD2<Float>) -> SIMD2<Float> {
            let length = simd_length(v)
            return length > 1e-4 ? v / length : fallback
        }
        let f = unit(facing, fallback: SIMD2(0, 1)), r = unit(toRoad, fallback: SIMD2(1, 0))
        let forward = SIMD3<Float>(f.x, 0, f.y)
        let right = SIMD3<Float>(f.y, 0, -f.x)
        let road = SIMD3<Float>(r.x, 0, r.y)
        let roadRight = SIMD3<Float>(r.y, 0, -r.x)
        let metal = ObjectPalette.Index.metal
        switch kind {
        case .lamp:
            mesh.addOrientedBox(base: base, right: right, forward: forward, halfRight: 0.07, halfForward: 0.07, height: lampHeight, paletteIndex: metal)
            let top = base + SIMD3(0, lampHeight - 0.1, 0)
            mesh.addBeam(from: top, to: top + road * lampArm, width: 0.08, height: 0.08, paletteIndex: metal)
            mesh.addOrientedBox(base: top + road * lampArm - SIMD3(0, 0.14, 0), right: roadRight, forward: road, halfRight: 0.14, halfForward: 0.3,
                                height: 0.14, paletteIndex: ObjectPalette.Index.lampGlass)
        case .bench:
            // The seat looks at the road, the back is on the far side.
            let wood = ObjectPalette.Index.wallWood
            mesh.addOrientedBox(base: base + SIMD3(0, 0.42, 0), right: roadRight, forward: road, halfRight: 0.8, halfForward: 0.22, height: 0.06, paletteIndex: wood)
            mesh.addOrientedBox(base: base - road * 0.22 + SIMD3(0, 0.55, 0), right: roadRight, forward: road, halfRight: 0.8, halfForward: 0.03,
                                height: 0.4, paletteIndex: wood)
            for side: Float in [-0.65, 0.65] {
                mesh.addOrientedBox(base: base + roadRight * side, right: roadRight, forward: road, halfRight: 0.04, halfForward: 0.2, height: 0.42,
                                    paletteIndex: metal)
            }
        case .busStop:
            mesh.addOrientedBox(base: base, right: right, forward: forward, halfRight: 0.04, halfForward: 0.04, height: 2.6, paletteIndex: metal)
            mesh.addOrientedBox(base: base + SIMD3(0, 2.1, 0), right: right, forward: forward, halfRight: 0.3, halfForward: 0.02, height: 0.5,
                                paletteIndex: ObjectPalette.Index.flowerYellow)
        case .trafficSignal:
            mesh.addOrientedBox(base: base, right: right, forward: forward, halfRight: 0.06, halfForward: 0.06, height: signalHeight, paletteIndex: metal)
            let headBottom = TrafficLight.headBottom
            mesh.addOrientedBox(base: base + SIMD3(0, headBottom, 0), right: right, forward: forward, halfRight: 0.15, halfForward: 0.12, height: 0.9,
                                paletteIndex: ObjectPalette.Index.tyre)
            // The dark glasses on the face that looks at the rider; the lamp that is on is drawn over its glass (`TrafficLight`).
            for i in 0..<3 {
                mesh.addOrientedBox(base: base + forward * 0.12 + SIMD3(0, headBottom + 0.1 + Float(i) * 0.28, 0), right: right, forward: forward,
                                    halfRight: 0.07, halfForward: 0.01, height: 0.14, paletteIndex: ObjectPalette.Index.window)
            }
        case .picnicTable:
            // Table top with a bench on each long side; the long side runs along the road.
            let wood = ObjectPalette.Index.wallWood
            mesh.addOrientedBox(base: base + SIMD3(0, 0.72, 0), right: roadRight, forward: road, halfRight: 0.9, halfForward: 0.38, height: 0.05, paletteIndex: wood)
            for side: Float in [-1, 1] {
                mesh.addOrientedBox(base: base + road * (0.62 * side) + SIMD3(0, 0.42, 0), right: roadRight, forward: road, halfRight: 0.9, halfForward: 0.14,
                                    height: 0.05, paletteIndex: wood)
            }
            for end: Float in [-0.7, 0.7] {
                mesh.addOrientedBox(base: base + roadRight * end, right: roadRight, forward: road, halfRight: 0.05, halfForward: 0.7, height: 0.72, paletteIndex: wood)
            }
        case .shelter:
            // A hut roof on four posts, open on the road side's view.
            let wood = ObjectPalette.Index.wallWood
            for sx: Float in [-1, 1] {
                for sz: Float in [-1, 1] {
                    mesh.addOrientedBox(base: base + roadRight * (1.5 * sx) + road * (1.0 * sz), right: roadRight, forward: road, halfRight: 0.07, halfForward: 0.07,
                                        height: 2.3, paletteIndex: wood)
                }
            }
            mesh.addOrientedBox(base: base + SIMD3(0, 2.3, 0), right: roadRight, forward: road, halfRight: 1.8, halfForward: 1.3, height: 0.12,
                                paletteIndex: ObjectPalette.Index.roofDark)
            mesh.addOrientedBox(base: base + SIMD3(0, 0.45, 0) - road * 0.85, right: roadRight, forward: road, halfRight: 1.3, halfForward: 0.12, height: 0.06,
                                paletteIndex: wood)
        case .bollard:
            mesh.addOrientedBox(base: base, right: right, forward: forward, halfRight: 0.07, halfForward: 0.07, height: 0.9, paletteIndex: ObjectPalette.Index.postWhite)
            mesh.addOrientedBox(base: base + SIMD3(0, 0.65, 0), right: right, forward: forward, halfRight: 0.075, halfForward: 0.075, height: 0.12,
                                paletteIndex: ObjectPalette.Index.postRed)
        case .gate:
            // The post stands beside the road and the boom is open: it points up and a little over the road.
            mesh.addOrientedBox(base: base, right: right, forward: forward, halfRight: 0.12, halfForward: 0.12, height: 1.3, paletteIndex: ObjectPalette.Index.postRed)
            let hinge = base + SIMD3(0, 1.1, 0)
            mesh.addBeam(from: hinge, to: hinge + road * 0.9 + SIMD3(0, 2.4, 0), width: 0.09, height: 0.09, paletteIndex: ObjectPalette.Index.postWhite)
        case .guidepost:
            let wood = ObjectPalette.Index.wallWood
            mesh.addOrientedBox(base: base, right: right, forward: forward, halfRight: 0.07, halfForward: 0.07, height: 2.3, paletteIndex: wood)
            // Two plates, one above the other, pointing different ways (the arrow ends are cut as a shorter plate).
            for (i, turn) in [Float(0.35), Float(-0.5)].enumerated() {
                let across = right * cos(turn) + forward * sin(turn)
                let ahead = forward * cos(turn) - right * sin(turn)
                mesh.addOrientedBox(base: base + across * 0.35 + SIMD3(0, 1.85 - Float(i) * 0.3, 0), right: ahead, forward: across, halfRight: 0.015,
                                    halfForward: 0.45, height: 0.2, paletteIndex: ObjectPalette.Index.flowerYellow)
            }
        case .infoBoard:
            let wood = ObjectPalette.Index.wallWood
            for side: Float in [-0.9, 0.9] {
                mesh.addOrientedBox(base: base + roadRight * side, right: roadRight, forward: road, halfRight: 0.06, halfForward: 0.06, height: 2.1, paletteIndex: wood)
            }
            mesh.addOrientedBox(base: base + SIMD3(0, 1.1, 0), right: roadRight, forward: road, halfRight: 1.0, halfForward: 0.03, height: 0.9,
                                paletteIndex: ObjectPalette.Index.wallWhite)
            mesh.addOrientedBox(base: base + SIMD3(0, 2.0, 0), right: roadRight, forward: road, halfRight: 1.1, halfForward: 0.1, height: 0.1,
                                paletteIndex: ObjectPalette.Index.roofDark)
        case .wasteBasket:
            mesh.addOrientedBox(base: base, right: right, forward: forward, halfRight: 0.04, halfForward: 0.04, height: 0.9, paletteIndex: metal)
            mesh.addOrientedBox(base: base + SIMD3(0, 0.7, 0), right: right, forward: forward, halfRight: 0.22, halfForward: 0.22, height: 0.5,
                                paletteIndex: ObjectPalette.Index.tyre)
        case .bikeRack:
            // Five loops side by side along the road: two uprights and a top bar each.
            for i in 0..<5 {
                let x = (Float(i) - 2) * 0.5
                let foot = base + roadRight * x
                mesh.addBeam(from: foot, to: foot + SIMD3(0, 0.85, 0), width: 0.05, height: 0.05, paletteIndex: metal)
                mesh.addBeam(from: foot + SIMD3(0, 0.85, 0), to: foot + road * 0.7 + SIMD3(0, 0.85, 0), width: 0.05, height: 0.05, paletteIndex: metal)
                mesh.addBeam(from: foot + road * 0.7 + SIMD3(0, 0.85, 0), to: foot + road * 0.7, width: 0.05, height: 0.05, paletteIndex: metal)
            }
        case .fountain:
            mesh.addCone(base: base, radius: 1.1, height: 0.5, sides: 12, rotation: 0, paletteIndex: ObjectPalette.Index.wallStone, bottom: false)
            mesh.addOrientedBox(base: base + SIMD3(0, 0.5, 0), right: right, forward: forward, halfRight: 0.1, halfForward: 0.1, height: 0.9,
                                paletteIndex: ObjectPalette.Index.wallStone)
            mesh.addCone(base: base + SIMD3(0, 1.4, 0), radius: 0.25, height: 0.3, sides: 8, rotation: 0, paletteIndex: ObjectPalette.Index.window, bottom: false)
        }
    }

    public static func build(furniture: [OSMFurniture], route: LocalRoute, heightAt: (_ east: Double, _ north: Double) -> Double?,
                             reach: Double = 30, limit: Int = 400) -> Result {
        var result = Result()
        for item in furniture {
            guard result.count < limit,
                  let place = TrafficSignMesh.placement(of: item.position, route: route, reach: reach, minimumDistance: 3.0) else { continue }
            guard let h = heightAt(place.position.x, place.position.y) else { result.skipped += 1; continue }
            let base = SIMD3(Float(place.position.x), Float(h) - 0.05, Float(-place.position.y))
            if !item.plates.isEmpty {
                let height = DirectionSignMesh.addPlates(item.plates, base: base, into: &result.mesh, labels: &result.labels)
                result.mesh.addPost(base: base, height: height, halfWidth: 0.06, paletteIndex: ObjectPalette.Index.wallWood)
                result.count += 1
                continue
            }
            build(into: &result.mesh, base: base, facing: place.facing,
                  toRoad: place.toRoad, kind: item.kind)
            if item.kind == .trafficSignal, let along = route.nearest(east: item.position.x, north: item.position.y, limit: reach)?.along {
                result.lights.append(TrafficLight(base: base, facing: place.facing, along: along))
            }
            if item.kind == .lamp, let along = route.nearest(east: item.position.x, north: item.position.y, limit: reach)?.along {
                let road = simd_length(place.toRoad) > 1e-4 ? simd_normalize(place.toRoad) : SIMD2(1, 0)
                result.lamps.append(.init(head: base + SIMD3(road.x * lampArm, lampHeight - 0.17, road.y * lampArm), along: along))
            }
            result.count += 1
        }
        result.lights = TrafficLight.together(result.lights)
        return result
    }
}
