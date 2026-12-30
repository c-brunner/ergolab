// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Crystals that glint on snow in the sun, near the rider. They lie at made-up places of the ground, always the same ones; each one flashes
/// when it is seen from just the right side (`SnowGlintGraph`), so they sparkle while the rider moves and rest when the rider stands.
public enum SnowGlints {
    static let reach: Float = 38, numbers = 128
    static let spacing = 4.0, ahead = 42.0, behind = 4.0, widest = 15.0, places = 260
    /// Above the snow, and how far over the snow line the ground is white without gaps (m).
    static let lift = 0.03, sure = 150.0
    /// After how many metres of the ride they are looked up again.
    public static let renew = 8.0

    public static func shine(sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Bool {
        sunElevation > 2 && precipitation == .none && !sky.hasObjectHaze && sky.sunVisibility > 0.5
    }

    /// `isOpen`: whether snow lies there untouched (not on water, not in a wood or a town).
    public static func spots(route: LocalRoute, at distance: Double, snowLine: Double, halfWidth: (Double) -> Double, isOpen: (_ east: Double, _ north: Double) -> Bool,
                             heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Floaters.Spot] {
        let first = max(Int(((distance - behind) / spacing).rounded(.down)), 0), last = Int((min(distance + ahead, route.totalMeters) / spacing).rounded(.down))
        guard first <= last else { return [] }
        return (first...last).flatMap { piece -> [Floaters.Spot] in
            var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 2, 6_607))
            return (0..<places).compactMap { _ in
                let s = min((Double(piece) + random.unit()) * spacing, route.totalMeters), side = random.unit() < 0.5 ? -1.0 : 1.0, out = random.unit(), own = Int(random.unit() * Double(numbers))
                // (More of them near the way.)
                let half = halfWidth(s) + 0.9, across = half + (widest - half) * out * (0.4 + 0.6 * out), t = route.tangent(at: s), p = route.point(at: s) + SIMD2(t.y, -t.x) * across * side
                // (In a bend a place can lie on another part of the way.)
                guard isOpen(p.x, p.y), route.distanceToRoute(east: p.x, north: p.y, limit: half) >= half - 0.3, let ground = heightAt(p.x, p.y), ground > snowLine + sure else { return nil }
                return Floaters.Spot(place: SIMD3(Float(p.x), Float(ground + lift), Float(-p.y)), own: own)
            }
        }
    }
    public static func mesh(_ spots: [Floaters.Spot]) -> MeshData { Floaters.mesh(spots) }
}

/// The material of `SnowGlints`: a graph of shader nodes as USD text. A crystal that does not flash has no size.
public enum SnowGlintGraph {
    public static let materialPath = "/Root/Glint"
    /// How bright they are, and the direction to the sun on the map.
    public enum Input: String, CaseIterable, Sendable { case light, sunEast, sunSouth }

    public static func usda() -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        func path(_ i: Input) -> String { "\(materialPath).inputs:\(i.rawValue)" }
        func not(_ value: String) -> String { b.plus(b.times(value, -1), 1) }
        func floor(_ value: String) -> String { b.number("ND_floor_float", ["float in -> \(value)"]) }
        func over(_ x: String, _ y: String) -> String { b.number("ND_divide_float", ["float in1 -> \(x)", "float in2 -> \(y)"]) }
        func root(_ value: String) -> String { b.number("ND_sqrt_float", ["float in -> \(value)"]) }
        func step(_ value: String, _ low: Float, _ high: Float) -> String { b.number("ND_smoothstep_float", ["float in -> \(value)", "float low = \(low)", "float high = \(high)"]) }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let own = floor(b.times(b.plus(uv + "outy", 0.5), 0.5)), x = b.times(b.plus(uv + "outx", -0.5), 2), y = b.times(b.plus(b.minus(uv + "outy", b.times(own, 2)), -0.5), 2)
        let place = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""])), eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let dx = b.minus(eye.x, place.x), dy = b.minus(eye.y, place.y), dz = b.minus(eye.z, place.z), level = b.plus(b.times(dx, dx), b.times(dz, dz))
        let flat = b.number("ND_max_float", ["float in1 -> " + root(level), "float in2 = 0.1"]), away = b.number("ND_max_float", ["float in1 -> " + root(b.plus(level, b.times(dy, dy))), "float in2 = 0.1"])
        // Each crystal has its own sides that flash; they pass by as the eye moves.
        let turn = b.plus(b.plus(b.times(over(dx, away), 23), b.times(over(dz, away), 29)), b.plus(b.times(over(dy, away), 37), b.times(own, 0.618)))
        let part = b.plus(b.minus(turn, floor(turn)), -0.5), flash = not(step(b.number("ND_absval_float", ["float in -> \(part)"]), 0.01, 0.08))
        // Most of them towards the sun.
        let towards = b.times(b.plus(b.times(over(dx, flat), path(.sunEast)), b.times(over(dz, flat), path(.sunSouth))), -1)
        let shown = b.times(b.times(flash, b.plus(b.times(step(towards, -0.4, 0.7), 0.6), 0.4)), b.times(step(flat, 1.5, 3), not(step(flat, SnowGlints.reach * 0.55, SnowGlints.reach))))
        // (Equally large for the eye near and far; some larger than others.)
        let size = b.plus(b.times(b.number("ND_sin_float", ["float in -> " + b.times(own, 2.3)]), 0.0035), 0.0095), half = b.times(b.times(flat, size), shown)
        // (And 0.6 m towards the eye: on a slope the drawn ground can lie some centimetres over the place. Nobody sees that on this line.)
        let across = b.times(x, half), near = b.number("ND_divide_float", ["float in1 = 0.6", "float in2 -> \(away)"])
        let offset = b.vector("ND_combine3_vector3", ["float in1 -> " + b.plus(b.times(over(dz, flat), across), b.times(dx, near)), "float in2 -> " + b.plus(b.times(b.plus(y, 0.6), half), b.times(dy, near)),
                                                      "float in3 -> " + b.plus(b.times(b.times(over(dx, flat), across), -1), b.times(dz, near))])
        // A small star: a bright middle and four thin rays.
        let ax = b.number("ND_absval_float", ["float in -> \(x)"]), ay = b.number("ND_absval_float", ["float in -> \(y)"])
        let middle = not(step(root(b.plus(b.times(x, x), b.times(y, y))), 0.05, 0.55)), rays = b.times(not(step(b.times(ax, ay), 0, 0.045)), not(step(b.plus(ax, ay), 0.3, 1)))
        let opacity = b.clamp(b.plus(middle, b.times(rays, 0.7)), 0, 1), light = path(.light)
        let colour = b.colour("ND_combine3_color3", ["float in1 -> \(light)", "float in2 -> \(light)", "float in3 -> \(light)"])
        let vertex = b.add("ND_realitykit_geometrymodifier_2_0_vertexshader", [("token", "out")], ["float3 modelPositionOffset -> \(offset)"]) + "out"
        let surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")], ["color3f color -> \(colour)", "float opacity -> \(opacity)", "bool applyPostProcessToneMap = 1"]) + "out"
        return """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "Glint"
            {
                float inputs:light = 1
                float inputs:sunEast = 0
                float inputs:sunSouth = 1
                token outputs:mtlx:surface.connect = <\(surface)>
                token outputs:realitykit:vertex.connect = <\(vertex)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}

/// Icicles under the eaves of houses near the way in winter.
public enum Icicles {
    static let reach = 45.0, limit = 2_400, longest: Float = 0.75

    /// `eaves`: the lower edges of the roofs (`BuildingMesh.Result.eaves`). They hang in groups; two of three houses have some.
    public static func mesh(eaves: [BuildingMesh.Eave], near route: LocalRoute) -> MeshData {
        var mesh = MeshData(), count = 0
        for eave in eaves {
            let a = eave.a, b = eave.b, length = simd_distance(a, b), middle = (a + b) / 2
            var random = DeterministicRandom(seed: DeterministicRandom.seed(Int((middle.x * 10).rounded()), Int((middle.z * 10).rounded()), 7_013))
            guard random.unit() < 0.66, length > 1, count < limit, route.distanceToRoute(east: Double(middle.x), north: Double(-middle.z), limit: reach) < reach else { continue }
            var at: Float = 0.1
            while at < length - 0.1, count < limit {
                let p = a + (b - a) * (at / length), group = Float(ValueNoise.fbm(Double(p.x) / 1.7, Double(p.z) / 1.7, octaves: 2, seed: 31)), own = Float(random.unit())
                at += 0.09 + 0.16 * Float(random.unit())
                let size = longest * smoothstep(0.38, 0.75, group) * (0.35 + 0.65 * own * own)
                guard size > 0.07 else { continue }
                count += 1
                // (A little into the board that they hang on.)
                mesh.addCone(base: p + SIMD3(0, 0.02, 0), radius: 0.014 + 0.035 * size, height: -size, sides: 4, rotation: own * 3, paletteIndex: ObjectPalette.Index.water, bottom: false)
            }
        }
        return mesh
    }
}

/// Snow that slides off a conifer near the way now and then: it falls through the branches as a cloud of powder.
public struct SnowSlides: Sendable {
    public struct Tree: Sendable, Equatable {
        public var foot: SIMD3<Float>, height: Float, radius: Float
        public init(foot: SIMD3<Float>, height: Float, radius: Float) { self.foot = foot; self.height = height; self.radius = radius }
    }
    /// How far ahead and beside the rider the tree stands (m), seconds of a fall, puffs of a fall.
    static let near: Float = 9, far: Float = 42, beside: Float = 20, fall = 1.1, amount = 34
    private var random = DeterministicRandom(seed: 8_117), wait = 3.0, time = 0.0, made = 0
    public private(set) var tree: Tree?
    public private(set) var count = 0
    private var side: Float = 0
    public init() {}
    public mutating func reset() { self = SnowSlides() }

    public static func canFall(precipitation: PrecipitationKind) -> Bool { precipitation != .rain }

    /// The places where a puff starts in this frame. `trees`: looked up only when a new fall begins.
    public mutating func step(_ dt: Double, rider: SIMD3<Float>, forward: SIMD3<Float>, trees: () -> [Tree]) -> [SIMD3<Float>] {
        let dt = min(max(dt, 0), 0.1)
        guard let tree else {
            wait -= dt
            guard wait <= 0 else { return [] }
            wait = random.range(9, 26)
            let ahead = simd_normalize(SIMD3(forward.x, 0, forward.z))
            let found = trees().filter { tree in
                let d = (tree.foot - rider) * SIMD3(1, 0, 1), along = simd_dot(d, ahead)
                return tree.height > 5 && along > Self.near && along < Self.far && simd_length(d - ahead * along) < Self.beside
            }
            guard !found.isEmpty else { wait = 2; return [] }
            self.tree = found[min(Int(random.unit() * Double(found.count)), found.count - 1)]
            // (On the side of the tree that the rider sees.)
            let d = rider - self.tree!.foot
            side = atan2(d.z, d.x) + Float(random.range(-0.7, 0.7))
            (time, made) = (0, 0)
            count += 1
            return []
        }
        time += dt
        var places: [SIMD3<Float>] = []
        let wanted = min(Int(time / Self.fall * Double(Self.amount)), Self.amount)
        while made < wanted {
            // It begins high up and gets faster; the crown is wider further down.
            let t = Float(made) / Float(Self.amount), up = 0.85 - 0.68 * t * t * (0.6 + 0.4 * t), angle = side + Float(random.range(-0.45, 0.45))
            let out = tree.radius * (1 - up) * 1.05 + 0.45
            places.append(tree.foot + SIMD3(cos(angle) * out, tree.height * up, sin(angle) * out))
            made += 1
        }
        if made == Self.amount { self.tree = nil }
        return places
    }
}
