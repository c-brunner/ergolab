// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Rows of coloured beehives on a low stand at the sunny edge of a wood, and bees in front of them on warm days.
public enum Beehives {
    public struct Row: Sendable, Equatable {
        /// The middle of the row, the height of the ground there and the way the entrances look (away from the wood).
        public var place: SIMD2<Double>, height: Double, facing: SIMD2<Double>
        /// The lowest and the highest ground under it.
        public var low: Double, high: Double
        public var count: Int, own: Int
    }
    /// One row at most in a piece of this length (m); how far from the way; metres from one hive to the next; metres from the first trees.
    static let spacing = 400.0, away = 8.0...55.0, step = 0.66, clear = 4.5
    static let share = 0.65

    /// Warm and dry, with the sun well up and no fog.
    public static func fly(season: LiveSeason, sunElevation: Double, sky: SkyConditions, precipitation: PrecipitationKind) -> Bool {
        season != .winter && precipitation == .none && sunElevation > 10 && !sky.hasObjectHaze
    }

    static func rows(route: LocalRoute, from start: Double, to end: Double, isSouth: Bool, on ground: WoodEdge.Ground) -> [Row] {
        var found: [Row] = []
        for piece in Int((start / spacing).rounded(.up))..<max(Int((end / spacing).rounded(.up)), Int((start / spacing).rounded(.up))) {
            var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, 1, 8_101))
            guard random.unit() < share else { continue }
            let from = Double(piece) * spacing, count = 3 + Int(random.unit() * 5.99), own = Int(random.unit() * 1000), length = Double(count) * step
            // (The side of the wood that has the sun at midday.)
            let edges = WoodEdge.edges(route: route, from: max(from, start) + 12, to: min(from + spacing, end) - 12, reach: away.upperBound, on: ground).filter { ($0.toWood.y > 0.35) != isSouth && abs($0.toWood.y) > 0.35 }
            guard !edges.isEmpty else { continue }
            let first = Int(random.unit() * Double(edges.count))
            for k in edges.indices {
                let edge = edges[(first + k) % edges.count], facing = -edge.toWood, side = SIMD2(facing.y, -facing.x)
                guard let place = WoodEdge.before(edge, clear: clear, on: ground), away.contains(route.distanceToRoute(east: place.x, north: place.y, limit: 80)) else { continue }
                let probes = [-0.5, 0, 0.5].flatMap { [place + side * length * $0, place + side * length * $0 + facing * 2] }
                guard probes.allSatisfy(ground.isOpen), ground.isFree(probes, houses: 14, streets: 8), probes.allSatisfy({ route.distanceToRoute(east: $0.x, north: $0.y) > ground.halfWidth(edge.along) + 3 }) else { continue }
                let heights = (probes + [place]).map { ground.yard.heightAt($0.x, $0.y) }
                // (Not known yet: nothing in this piece, or it would stand elsewhere later.)
                guard heights.allSatisfy({ $0 != nil }) else { break }
                let known = heights.compactMap { $0 }, low = known.min()!, high = known.max()!
                guard high - low < 0.8 else { continue }
                found.append(Row(place: place, height: known.last!, facing: facing, low: low, high: high, count: count, own: own))
                break
            }
        }
        return found
    }

    private typealias I = ObjectPalette.Index
    /// The front of a hive and its darker sides.
    static let paints = [(I.flowerBlue, I.frame), (I.wallYellow, I.curtain), (I.frameWhite, I.trimLight), (I.shutterGreen, I.coniferDark), (I.wallWood, I.balconyWood), (I.wallBrick, I.shutterRed)]
    /// The boards that the hives stand on, above the highest ground under them (m).
    static let stand: Float = 0.32

    static func add(_ row: Row, hasSnow: Bool, into mesh: inout MeshData) {
        let base = Placement(at: row.place, height: row.high, facing: row.facing), half = Float(row.count) * Float(step) / 2, foot = Float(row.low - row.high) - 0.35
        for z in [Float(-0.19), 0.19] { mesh.addBox(base, x: -half...half, y: (stand - 0.08)...stand, z: (z - 0.04)...(z + 0.04), front: I.balconyWood, side: I.trunk, top: I.wallWood) }
        for k in 0...max(row.count / 2, 1) {
            let x = -half + 0.12 + (2 * half - 0.24) * Float(k) / Float(max(row.count / 2, 1))
            for z in [Float(-0.19), 0.19] { mesh.addBox(base, x: (x - 0.04)...(x + 0.04), y: foot...(stand - 0.08), z: (z - 0.04)...(z + 0.04), front: I.trunk, side: I.trunk, top: I.trunk) }
        }
        for n in 0..<row.count {
            var random = DeterministicRandom(seed: DeterministicRandom.seed(row.own, n, 8_111))
            let x = -half + (Float(n) + 0.5) * Float(step) + Float(random.range(-0.04, 0.04)), paint = paints[(row.own + n * 5 + Int(random.unit() * 2)) % paints.count], floors = random.unit() < 0.45 ? 3 : 2
            var y = stand
            // The board where they land, and the slit above it.
            mesh.addBox(base, x: (x - 0.2)...(x + 0.2), y: y...(y + 0.03), z: -0.37...0.25, front: I.balconyWood, side: I.trunk, top: hasSnow ? I.snow : I.wallWood)
            mesh.addBox(base, x: (x - 0.13)...(x + 0.13), y: (y + 0.03)...(y + 0.055), z: -0.262 ... -0.2, front: I.tyre, side: I.tyre, top: I.tyre)
            for floor in 0..<floors {
                let high: Float = floor == 2 ? 0.17 : 0.24
                mesh.addBox(base, x: (x - 0.22)...(x + 0.22), y: (y + 0.03)...(y + 0.03 + high), z: -0.255...0.255, front: paint.0, side: paint.1, top: paint.1)
                // (A dark line between two boxes, and the grip.)
                mesh.addBox(base, x: (x - 0.224)...(x + 0.224), y: (y + 0.02 + high)...(y + 0.035 + high), z: -0.259...0.259, front: I.trunk, side: I.trunk, top: I.trunk)
                mesh.addBox(base, x: (x - 0.06)...(x + 0.06), y: (y + high * 0.72)...(y + high * 0.72 + 0.025), z: -0.262...0.262, front: paint.1, side: paint.1, top: paint.1)
                y += high
            }
            mesh.addBox(base, x: (x - 0.25)...(x + 0.25), y: (y + 0.03)...(y + 0.1), z: -0.29...0.29, front: I.metal, side: I.plinth, top: hasSnow ? I.snow : I.metal)
            if hasSnow { mesh.addBox(base, x: (x - 0.25)...(x + 0.25), y: (y + 0.1)...(y + 0.2), z: -0.29...0.29, front: I.snow, side: I.snow, top: I.snow) }
            // A stone against the wind.
            else if random.unit() < 0.5 { mesh.addRock(center: base.point(x, y + 0.13, 0.03), scale: SIMD3(0.1, 0.05, 0.08), seed: UInt64(row.own + n), paletteA: I.rock, paletteB: I.rockDark) }
        }
    }

    // MARK: Bees

    /// The bees of a row: squares whose corners all lie in front of an entrance; the normal is the way that it looks; uv: the corner, and in y in steps of 2 a number of its own.
    static func bees(_ row: Row) -> MeshData {
        var mesh = MeshData(), random = DeterministicRandom(seed: DeterministicRandom.seed(row.own, row.count, 8_117))
        let base = Placement(at: row.place, height: row.high, facing: row.facing), half = Float(row.count) * Float(step) / 2
        for _ in 0..<(6 + 2 * row.count) {
            let place = base.point(-half + (Float(Int(random.unit() * Double(row.count))) + 0.5) * Float(step), stand + 0.25, -0.35), own = Float(Int(random.unit() * 64)), first = UInt32(mesh.positions.count)
            for (x, y) in [(Float(0), Float(0)), (1, 0), (1, 1), (0, 1)] {
                mesh.positions.append(place)
                mesh.normals.append(base.ahead)
                mesh.uvs.append(SIMD2(x, y + 2 * own))
            }
            mesh.indices += [first, first + 1, first + 2, first, first + 2, first + 3]
        }
        return mesh
    }
    /// How far the bees go from their place (m), for the bounds of the mesh.
    public static let roam: Float = 3
}

/// The material of the bees: a graph of shader nodes as USD text. Dark specks that dart about in front of the hives; not to be seen from far away.
public enum BeeGraph {
    public static let materialPath = "/Root/Bee"
    /// How bright they are.
    public enum Input: String, CaseIterable, Sendable { case light }

    public static func usda() -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        let light = "\(materialPath).inputs:\(Input.light.rawValue)"
        func not(_ value: String) -> String { b.plus(b.times(value, -1), 1) }
        func sine(_ value: String) -> String { b.number("ND_sin_float", ["float in -> \(value)"]) }
        func over(_ x: String, _ y: String) -> String { b.number("ND_divide_float", ["float in1 -> \(x)", "float in2 -> \(y)"]) }
        func length(_ x: String, _ y: String) -> String { b.number("ND_sqrt_float", ["float in -> " + b.plus(b.times(x, x), b.times(y, y))]) }
        func step(_ value: String, _ low: Float, _ high: Float) -> String { b.number("ND_smoothstep_float", ["float in -> \(value)", "float low = \(low)", "float high = \(high)"]) }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let own = b.number("ND_floor_float", ["float in -> " + b.times(b.plus(uv + "outy", 0.5), 0.5)]), time = b.number("ND_time_float", [])
        let x = b.times(b.plus(uv + "outx", -0.5), 2), y = b.times(b.plus(b.minus(uv + "outy", b.times(own, 2)), -0.5), 2)
        func swing(_ speed: Float, _ shift: Float) -> String { sine(b.plus(b.times(time, speed), b.times(own, shift))) }
        // Out of the slit and back, from side to side and up and down, with small quick turns.
        let out = b.plus(b.plus(b.times(swing(1.3, 2.4), 0.95), b.times(swing(7.7, 1.1), 0.09)), 0.95), aside = b.plus(b.times(swing(1.9, 1.7), 0.8), b.times(swing(9.1, 2.9), 0.11)), up = b.plus(b.plus(b.times(swing(1.57, 3.1), 0.42), b.times(swing(11.3, 0.7), 0.06)), 0.3)
        let ahead = b.parts(b.vector("ND_normal_vector3", ["string space = \"object\""]))
        let place = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""])), eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let dx = b.minus(eye.x, place.x), dz = b.minus(eye.z, place.z), flat = b.number("ND_max_float", ["float in1 -> " + length(dx, dz), "float in2 = 0.5"])
        // (Real ones would be smaller than a pixel a few metres away: they get larger with the distance.)
        let size = b.plus(b.times(flat, 0.0016), 0.009), across = b.times(x, size), upward = b.times(y, b.times(size, 0.8))
        let east = b.plus(b.times(ahead.x, out), b.times(b.times(ahead.z, aside), -1)), south = b.plus(b.times(ahead.z, out), b.times(ahead.x, aside))
        let offset = b.vector("ND_combine3_vector3", ["float in1 -> " + b.plus(east, b.times(over(dz, flat), across)), "float in2 -> " + b.plus(up, upward), "float in3 -> " + b.plus(south, b.times(over(dx, flat), b.times(across, -1)))])
        let opacity = b.clamp(b.times(b.times(not(step(length(x, y), 0.45, 1)), not(step(flat, 24, 42))), 0.9), 0, 1)
        let colour = b.colour("ND_combine3_color3", ["float in1 -> " + b.times(light, 0.13), "float in2 -> " + b.times(light, 0.07), "float in3 -> " + b.times(light, 0.02)])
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
            def Material "Bee"
            {
                float inputs:light = 1
                token outputs:mtlx:surface.connect = <\(surface)>
                token outputs:realitykit:vertex.connect = <\(vertex)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
