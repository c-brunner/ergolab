// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Single objects from the map that are seen from far away: wayside crosses and shrines (beside the road, facing it), radio towers and masts,
/// chimneys, water towers, wind turbines, lighthouses and windmills. They are plain boxes, cones and beams in the object palette; the mapped
/// `height` is used when there is one.
public enum LandmarkMesh {
    public struct Result: Sendable {
        public var mesh = MeshData()
        /// Objects left out because the terrain height there is not loaded yet.
        public var skipped = 0
        public var count = 0
        /// Rotors that turn, one per wind turbine and windmill; only filled when `build(landmarks:...)` is asked for `spinning: true`
        /// (otherwise the blades stand still inside `mesh`).
        public var rotors: [Rotor] = []
        /// The red lamps on high things (`WarningLights`).
        public var beacons: [SIMD3<Float>] = []
    }

    /// The blades (or sails) of a wind turbine or a windmill as a mesh of their own, so that the scene can turn them.
    public struct Rotor: Sendable, Equatable {
        /// The hub in scene coordinates (x east, y up, z = -north): the mesh below is built around the origin and sits here.
        public var pivot: SIMD3<Float>
        /// Unit axis to turn about: a positive angle about it turns the rotor clockwise as seen from the front (where the rotor looks).
        public var axis: SIMD3<Float>
        /// Turning speed (radians per second, positive = clockwise from the front).
        public var radiansPerSecond: Float
        /// The blades around the origin, in the position they have at time 0.
        public var mesh: MeshData
    }

    /// Where and how a rotor is drawn, before it is put into a mesh.
    struct RotorSpec {
        var centre: SIMD3<Float>
        var right: SIMD3<Float>
        var forward: SIMD3<Float>
        var blades: Int
        var length: Float
        var phase: Float
        var chord: Float
        var thickness: Float
        var paletteIndex: Int
    }

    /// Turning speed of a rotor in radians per second: a turbine makes about 9 to 16 turns a minute, a windmill 3 to 6, the exact value comes from
    /// the place so that the rotors of a wind park do not turn in step.
    public static func rotorSpeed(kind: LandmarkKind, base: SIMD3<Float>) -> Float {
        let hash = Float(abs(Int(base.x * 11) &+ Int(base.z * 17)) % 8) / 8
        switch kind {
        case .windTurbine: return 0.95 + hash * 0.75
        case .windmill: return 0.32 + hash * 0.3
        default: return 0
        }
    }

    public static let defaultTowerHeight: Double = 35
    public static let defaultChimneyHeight: Double = 40
    public static let defaultWaterTowerHeight: Double = 24
    /// Hub height of a wind turbine, and the height of a lighthouse and of a windmill's tower.
    public static let defaultTurbineHeight: Double = 80
    public static let defaultLighthouseHeight: Double = 25
    public static let defaultWindmillHeight: Double = 10
    /// Nearest a big landmark may stand to the middle of the ride's road (nearer ones are left out).
    public static let roadClearance: Double = 6

    public static func build(into mesh: inout MeshData, base: SIMD3<Float>, facing: SIMD2<Float>, kind: LandmarkKind, height: Double?) {
        if let spec = buildBody(into: &mesh, base: base, facing: facing, kind: kind, height: height) { addRotor(into: &mesh, spec) }
    }

    /// Everything of a landmark except the blades of a wind turbine or windmill, which are returned as a description.
    static func buildBody(into mesh: inout MeshData, base: SIMD3<Float>, facing: SIMD2<Float>, kind: LandmarkKind, height: Double?) -> RotorSpec? {
        let length = simd_length(facing)
        let f = length > 1e-4 ? facing / length : SIMD2<Float>(0, 1)
        let forward = SIMD3<Float>(f.x, 0, f.y)
        let right = SIMD3<Float>(f.y, 0, -f.x)
        let wood = ObjectPalette.Index.wallWood
        switch kind {
        case .cross:
            let top = Float(min(max(height ?? 2.4, 1.2), 12))
            mesh.addOrientedBox(base: base, right: right, forward: forward, halfRight: 0.08, halfForward: 0.08, height: top, paletteIndex: wood)
            mesh.addOrientedBox(base: base + SIMD3(0, top * 0.72, 0), right: right, forward: forward, halfRight: top * 0.18, halfForward: 0.07,
                                height: 0.14, paletteIndex: wood)
        case .shrine:
            mesh.addOrientedBox(base: base, right: right, forward: forward, halfRight: 0.06, halfForward: 0.06, height: 1.2, paletteIndex: wood)
            mesh.addOrientedBox(base: base + SIMD3(0, 1.2, 0), right: right, forward: forward, halfRight: 0.4, halfForward: 0.3, height: 0.7,
                                paletteIndex: ObjectPalette.Index.wallWhite)
            mesh.addCone(base: base + SIMD3(0, 1.9, 0), radius: 0.6, height: 0.45, sides: 4, rotation: .pi / 4, paletteIndex: ObjectPalette.Index.roofRed,
                         bottom: false)
        case .tower:
            let top = Float(min(max(height ?? defaultTowerHeight, 8), 300))
            mesh.addOrientedBox(base: base, right: right, forward: forward, halfRight: 0.5, halfForward: 0.5, height: top, paletteIndex: ObjectPalette.Index.metal)
            mesh.addOrientedBox(base: base + SIMD3(0, top * 0.85, 0), right: right, forward: forward, halfRight: 1.6, halfForward: 1.6, height: 1.4,
                                paletteIndex: ObjectPalette.Index.rockDark)
            // Red and white bands at the top, as on a mast.
            let band = top * 0.06
            for i in 0..<3 {
                mesh.addOrientedBox(base: base + SIMD3(0, top - Float(i + 1) * band, 0), right: right, forward: forward, halfRight: 0.55, halfForward: 0.55,
                                    height: band, paletteIndex: i % 2 == 0 ? ObjectPalette.Index.postRed : ObjectPalette.Index.postWhite)
            }
        case .chimney:
            let top = Float(min(max(height ?? defaultChimneyHeight, 8), 300))
            mesh.addOrientedBox(base: base, right: right, forward: forward, halfRight: 1.2, halfForward: 1.2, height: top, paletteIndex: ObjectPalette.Index.wallBrick)
            mesh.addOrientedBox(base: base + SIMD3(0, top - 0.6, 0), right: right, forward: forward, halfRight: 1.35, halfForward: 1.35, height: 0.6,
                                paletteIndex: ObjectPalette.Index.tyre)
        case .waterTower:
            let top = Float(min(max(height ?? defaultWaterTowerHeight, 8), 120))
            let tank = top * 0.3
            mesh.addOrientedBox(base: base, right: right, forward: forward, halfRight: 2.0, halfForward: 2.0, height: top - tank,
                                paletteIndex: ObjectPalette.Index.wallConcrete)
            mesh.addOrientedBox(base: base + SIMD3(0, top - tank, 0), right: right, forward: forward, halfRight: 5.0, halfForward: 5.0, height: tank,
                                paletteIndex: ObjectPalette.Index.wallConcrete)
            mesh.addCone(base: base + SIMD3(0, top, 0), radius: 6.5, height: 2.5, sides: 8, rotation: 0, paletteIndex: ObjectPalette.Index.roofGrey, bottom: false)
        case .windTurbine:
            // A tapering white tower, a nacelle on top and three blades in a plane that is turned to `facing`; the blades' angle differs from
            // turbine to turbine (they stand still).
            let hub = Float(min(max(height ?? defaultTurbineHeight, 20), 200))
            let blade = min(max(hub * 0.5, 15), 80)
            let white = ObjectPalette.Index.wallWhite
            mesh.addCone(base: base, radius: 2.0, height: hub, sides: 8, rotation: 0, paletteIndex: white, bottom: false)
            mesh.addOrientedBox(base: base + SIMD3(0, hub - 1.0, 0), right: right, forward: forward, halfRight: 0.9, halfForward: 2.2, height: 2.2, paletteIndex: white)
            let centre = base + SIMD3(0, hub, 0) + forward * 2.6
            let phase = Float(abs(Int(base.x * 7) &+ Int(base.z * 13)) % 120) * .pi / 180
            return RotorSpec(centre: centre, right: right, forward: forward, blades: 3, length: blade, phase: phase, chord: 1.1, thickness: 0.3, paletteIndex: white)
        case .lighthouse:
            let top = Float(min(max(height ?? defaultLighthouseHeight, 8), 80))
            mesh.addOrientedBox(base: base, right: right, forward: forward, halfRight: 2.4, halfForward: 2.4, height: top * 0.55, paletteIndex: ObjectPalette.Index.wallWhite)
            mesh.addOrientedBox(base: base + SIMD3(0, top * 0.55, 0), right: right, forward: forward, halfRight: 2.0, halfForward: 2.0, height: top * 0.2,
                                paletteIndex: ObjectPalette.Index.postRed)
            mesh.addOrientedBox(base: base + SIMD3(0, top * 0.75, 0), right: right, forward: forward, halfRight: 1.7, halfForward: 1.7, height: top * 0.17,
                                paletteIndex: ObjectPalette.Index.wallWhite)
            mesh.addOrientedBox(base: base + SIMD3(0, top * 0.92, 0), right: right, forward: forward, halfRight: 2.2, halfForward: 2.2, height: 0.3, paletteIndex: ObjectPalette.Index.metal)
            mesh.addOrientedBox(base: base + SIMD3(0, top * 0.92 + 0.3, 0), right: right, forward: forward, halfRight: 1.2, halfForward: 1.2, height: top * 0.08 - 0.3,
                                paletteIndex: ObjectPalette.Index.window)
            mesh.addCone(base: base + SIMD3(0, top, 0), radius: 1.6, height: 3, sides: 8, rotation: 0, paletteIndex: ObjectPalette.Index.roofRed, bottom: false)
        case .windmill:
            let top = Float(min(max(height ?? defaultWindmillHeight, 5), 40))
            mesh.addCone(base: base, radius: top * 0.42, height: top * 1.15, sides: 8, rotation: 0, paletteIndex: ObjectPalette.Index.wallWhite, bottom: false)
            mesh.addCone(base: base + SIMD3(0, top * 0.78, 0), radius: top * 0.33, height: top * 0.45, sides: 8, rotation: 0, paletteIndex: ObjectPalette.Index.roofDark,
                         bottom: false)
            let centre = base + SIMD3(0, top * 0.8, 0) + forward * (top * 0.3)
            return RotorSpec(centre: centre, right: right, forward: forward, blades: 4, length: top * 0.9, phase: 0.35, chord: top * 0.14, thickness: 0.15,
                             paletteIndex: wood)
        }
        return nil
    }

    static func addRotor(into mesh: inout MeshData, _ spec: RotorSpec) {
        addRotor(into: &mesh, centre: spec.centre, right: spec.right, blades: spec.blades, length: spec.length, phase: spec.phase, chord: spec.chord,
                 thickness: spec.thickness, paletteIndex: spec.paletteIndex)
    }

    /// Blades (or sails) around a hub: beams in the plane spanned by `right` and up, `length` long from `centre`, the first one turned `phase` radians
    /// from straight up. A blade is thick near the hub and thin at the tip (two beams).
    static func addRotor(into mesh: inout MeshData, centre: SIMD3<Float>, right: SIMD3<Float>, blades: Int, length: Float, phase: Float, chord: Float,
                         thickness: Float, paletteIndex: Int) {
        for i in 0..<blades {
            let angle = phase + Float(i) * 2 * .pi / Float(blades)
            let direction = right * sin(angle) + SIMD3<Float>(0, 1, 0) * cos(angle)
            let middle = centre + direction * (length * 0.4)
            mesh.addBeam(from: centre, to: middle, width: thickness, height: chord, paletteIndex: paletteIndex)
            mesh.addBeam(from: middle, to: centre + direction * length, width: thickness, height: chord * 0.45, paletteIndex: paletteIndex)
        }
    }

    /// With `spinning` the blades of wind turbines and windmills are not put into `mesh` but returned in `rotors`, to be turned by the scene.
    public static func build(landmarks: [OSMLandmark], route: LocalRoute, reach: Double = 30, limit: Int = 200, spinning: Bool = false,
                             heightAt: (_ east: Double, _ north: Double) -> Double?) -> Result {
        var result = Result()
        for landmark in landmarks {
            guard result.count < limit else { break }
            var position = landmark.position
            var facing = SIMD2<Float>(0, 1)
            if landmark.kind == .windTurbine || landmark.kind == .windmill {
                // The rotor looks in a direction that differs from place to place (a hash of the position).
                let angle = Float(abs(Int(landmark.position.x * 3) &+ Int(landmark.position.y * 5)) % 360) * .pi / 180
                facing = SIMD2(sin(angle), cos(angle))
            }
            switch landmark.kind {
            case .cross, .shrine:
                // Small things stand beside the road and look at it (like the signs); far from the route they are not drawn.
                guard let place = TrafficSignMesh.placement(of: landmark.position, route: route, reach: reach, minimumDistance: 3.0) else { continue }
                position = place.position
                facing = place.toRoad
            case .tower, .chimney, .waterTower, .windTurbine, .lighthouse, .windmill:
                // Big ones are seen from far away, so they are drawn wherever they are, but never on the road.
                if !route.isEmpty, route.distanceToRoute(east: position.x, north: position.y, limit: roadClearance + 1) < roadClearance { continue }
            }
            guard let h = heightAt(position.x, position.y) else { result.skipped += 1; continue }
            let base = SIMD3<Float>(Float(position.x), Float(h) - 0.05, Float(-position.y))
            // (Without a height in the map: the height that is drawn.)
            let top: Double? = switch landmark.kind { case .windTurbine: min(max(landmark.height ?? defaultTurbineHeight, 20), 200); case .tower: min(max(landmark.height ?? defaultTowerHeight, 8), 300); case .chimney: min(max(landmark.height ?? defaultChimneyHeight, 8), 300); default: nil }
            if let top, let lamp = WarningLights.height(landmark.kind, top: Float(top)) { result.beacons.append(base + SIMD3(0, lamp, 0)) }
            if let spec = buildBody(into: &result.mesh, base: base, facing: facing, kind: landmark.kind, height: landmark.height) {
                if spinning {
                    var blades = MeshData()
                    addRotor(into: &blades, centre: .zero, right: spec.right, blades: spec.blades, length: spec.length, phase: spec.phase, chord: spec.chord,
                             thickness: spec.thickness, paletteIndex: spec.paletteIndex)
                    // Positive angles in `addRotor` run from up towards `right`: clockwise from the front, which is a turn about minus `forward`.
                    result.rotors.append(Rotor(pivot: spec.centre, axis: -spec.forward, radiansPerSecond: rotorSpeed(kind: landmark.kind, base: base), mesh: blades))
                } else {
                    addRotor(into: &result.mesh, spec)
                }
            }
            result.count += 1
        }
        return result
    }
}
