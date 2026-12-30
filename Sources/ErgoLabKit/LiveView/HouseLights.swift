// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The light of televisions in dark windows of homes: bluish, it changes softly and irregularly.
public enum Televisions {
    /// One room of a house: its windows, and a number of its own.
    public struct Room: Sendable, Equatable { public var windows: [BuildingMesh.Window], own: Int }
    static let reach = 95.0, limit = 16, numbers = 32

    /// 0 ... 1: how many of the televisions are on. In the evening all of them, then fewer and fewer until half an hour after midnight.
    public static func share(solarHour: Double, sunElevation: Double) -> Double {
        guard NightSky.lamps(sunElevation: sunElevation) > 0.1 else { return 0 }
        let hour = solarHour < 12 ? solarHour + 24 : solarHour
        return hour < 16 ? 0 : smoothstep(24.5, 21.5, hour)
    }

    /// Windows without a lamp behind them, in some of the homes where somebody is in, on the side towards the way.
    public static func rooms(homes: [BuildingMesh.Home], route: LocalRoute, from start: Double, to end: Double, share: Double) -> [Room] {
        var rooms: [Room] = []
        for home in homes where home.isSomebodyIn && rooms.count < limit {
            var random = home.random(9_101)
            guard random.unit() < 0.45, random.unit() < share, let toWay = VillagePlaces.towardsWay(home.middle, route: route, from: start, to: end, within: reach) else { continue }
            let own = Int(random.unit() * Double(numbers)), pick = random.unit(), isWide = random.unit() < 0.5
            let seen = home.windows.filter { !$0.isLit && Double($0.outward.x) * toWay.x - Double($0.outward.z) * toWay.y > 0.25 && $0.storey < 2 }
            guard !seen.isEmpty else { continue }
            let first = seen[min(Int(pick * Double(seen.count)), seen.count - 1)]
            // (A large room has two windows.)
            let second = isWide ? seen.first { $0 != first && $0.wall == first.wall && $0.storey == first.storey && simd_distance($0.centre, first.centre) < 4.5 } : nil
            rooms.append(Room(windows: [first] + (second.map { [$0] } ?? []), own: own))
        }
        return rooms
    }

    /// A pane just before the glass. `uv` = across (0 ... 1) + 2 x the number of the room; up (0 ... 1).
    public static func mesh(_ rooms: [Room]) -> MeshData {
        var mesh = MeshData()
        for room in rooms {
            for window in room.windows {
                let c = window.centre + window.outward * 0.02, across = SIMD3(-window.outward.z, 0, window.outward.x) * (BuildingMesh.Window.size.x / 2), up = SIMD3<Float>(0, BuildingMesh.Window.size.y / 2, 0), n = 2 * Float(room.own)
                mesh.addTexturedQuad(c - across - up, c + across - up, c + across + up, c - across + up, uvA: SIMD2(n, 0), uvB: SIMD2(n + 1, 0), uvC: SIMD2(n + 1, 1), uvD: SIMD2(n, 1), awayFrom: c - window.outward)
            }
        }
        return mesh
    }

    /// The waves that make the light: how strong, how fast (radians a second) and how much later in each next room. All slow: nothing flashes.
    static let waves: [(strength: Float, speed: Float, shift: Float)] = [(0.13, 1.13, 1.7), (0.11, 2.31, 2.9), (0.08, 3.67, 0.8), (0.1, 0.41, 4.1)]
    static let middle: Float = 0.58
    /// How bright the light of a room is (the graph makes the same).
    public static func light(own: Int, time: Double) -> Float { waves.reduce(middle) { $0 + $1.strength * Float(sin(time * Double($1.speed) + Double(own) * Double($1.shift))) } }
}

/// Strings of small warm lights along the eaves of some homes in winter. They stand still and do not blink.
public enum EaveLights {
    static let reach = 150.0, limit = 1_600, spacing: Float = 0.42
    /// Half the size of the shine of a lamp (m), and as a part of the distance: from about 30 m on a lamp looks equally large, or it would flicker.
    static let size: Float = 0.09, angle: Float = 0.0027

    /// In winter from dusk until eleven.
    public static func shine(season: LiveSeason, solarHour: Double, sunElevation: Double) -> Bool { season == .winter && solarHour > 12 && solarHour < 23 && NightSky.lamps(sunElevation: sunElevation) > 0.05 }

    /// The lamps of a piece, house by house: all eaves of a house have them or none.
    public static func lamps(homes: [BuildingMesh.Home], route: LocalRoute, from start: Double, to end: Double) -> [[SIMD3<Float>]] {
        var all: [[SIMD3<Float>]] = [], count = 0
        for home in homes where home.isSomebodyIn && !home.eaves.isEmpty && count < limit {
            var random = home.random(9_103)
            guard random.unit() < 0.3, VillagePlaces.towardsWay(home.middle, route: route, from: start, to: end, within: reach) != nil else { continue }
            var lamps: [SIMD3<Float>] = []
            for eave in home.eaves {
                let whole = eave.b - eave.a, length = simd_length(whole), number = Int(length / spacing)
                guard number >= 3 else { continue }
                // (Before the board and above its lower edge, from which the icicles hang.)
                let out = simd_normalize(SIMD3(-whole.z, 0, whole.x)) * 0.05 + SIMD3(0, 0.05, 0)
                for k in 0...number { lamps.append(eave.a + whole * (Float(k) / Float(number)) + out) }
            }
            guard !lamps.isEmpty, count + lamps.count <= limit else { continue }
            count += lamps.count
            all.append(lamps)
        }
        return all
    }

    /// Four points at the place of each lamp; the graph draws them apart. `uv`: the corner.
    public static func mesh(_ lamps: [SIMD3<Float>]) -> MeshData {
        var mesh = MeshData()
        for lamp in lamps {
            let base = UInt32(mesh.positions.count)
            for corner in [SIMD2<Float>(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)] {
                mesh.positions.append(lamp)
                mesh.normals.append(SIMD3(0, 1, 0))
                mesh.uvs.append(corner)
            }
            mesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        return mesh
    }
}

/// The materials of both: graphs of shader nodes as USD text. They come out of the distance and out of the fog.
public enum HouseLightGraph {
    public enum Kind: String, CaseIterable, Sendable {
        case television, eaves
        /// From how far on it is seen (m).
        var reach: (near: Float, far: Float) { self == .television ? (330, 480) : (650, 880) }
    }
    public static let materialPath = "/Root/HouseLight"
    /// How bright it is (0 ... 1), how much the fog hides far away (0 ... 1), and one through the metres in which the fog closes.
    public enum Input: String, CaseIterable, Sendable { case light, fog, closing }

    public static func usda(_ kind: Kind) -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        func input(_ i: Input) -> String { "\(materialPath).inputs:\(i.rawValue)" }
        func not(_ value: String) -> String { b.plus(b.times(value, -1), 1) }
        func floor(_ value: String) -> String { b.number("ND_floor_float", ["float in -> \(value)"]) }
        func over(_ x: String, _ y: String) -> String { b.number("ND_divide_float", ["float in1 -> \(x)", "float in2 -> \(y)"]) }
        func length(_ x: String, _ y: String) -> String { b.number("ND_sqrt_float", ["float in -> " + b.plus(b.times(x, x), b.times(y, y))]) }
        func step(_ value: String, _ low: Float, _ high: Float) -> String { b.number("ND_smoothstep_float", ["float in -> \(value)", "float low = \(low)", "float high = \(high)"]) }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let place = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""])), eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
        let dx = b.minus(eye.x, place.x), dz = b.minus(eye.z, place.z), flat = b.number("ND_max_float", ["float in1 -> " + length(dx, dz), "float in2 = 0.1"])
        // What is left of it through the fog.
        let gone = not(b.number("ND_exp_float", ["float in -> " + b.times(b.times(flat, input(.closing)), -1)])), clear = b.times(not(b.times(gone, input(.fog))), not(step(flat, kind.reach.near, kind.reach.far)))
        var vertex = "", colour: String, opacity: String
        switch kind {
        case .television:
            let own = floor(b.times(b.plus(uv + "outx", 0.5), 0.5)), time = b.number("ND_time_float", [])
            func wave(_ speed: Float, _ shift: Float) -> String { b.number("ND_sin_float", ["float in -> " + b.plus(b.times(time, speed), b.times(own, shift))]) }
            var light = b.plus(b.times(time, 0), Televisions.middle)
            for one in Televisions.waves { light = b.plus(light, b.times(wave(one.speed, one.shift), one.strength)) }
            // More blue or more white, slower still; the ceiling is darker than the wall behind the picture.
            let white = b.plus(b.times(wave(0.53, 2.3), 0.5), 0.5), shade = b.times(light, b.plus(b.times(uv + "outy", -0.3), 1))
            colour = b.colour("ND_combine3_color3", ["float in1 -> " + b.times(shade, b.plus(b.times(white, 0.2), 0.17)), "float in2 -> " + b.times(shade, b.plus(b.times(white, 0.18), 0.4)), "float in3 -> " + b.times(shade, 0.95)])
            opacity = b.clamp(b.times(clear, input(.light)), 0, 1)
        case .eaves:
            // A square that faces the eye, a little before its place, or the roof would cut pieces out of the large ones far away.
            let half = b.clamp(b.times(flat, EaveLights.angle), EaveLights.size, 2), x = b.times(b.plus(uv + "outx", -0.5), 2), y = b.times(b.plus(uv + "outy", -0.5), 2)
            let across = b.times(x, half), ex = over(dx, flat), ez = over(dz, flat)
            let offset = b.vector("ND_combine3_vector3", ["float in1 -> " + b.plus(b.times(ez, across), b.times(ex, half)), "float in2 -> " + b.times(y, half), "float in3 -> " + b.plus(b.times(b.times(ex, across), -1), b.times(ez, half))])
            vertex = b.add("ND_realitykit_geometrymodifier_2_0_vertexshader", [("token", "out")], ["float3 modelPositionOffset -> \(offset)"]) + "out"
            // The larger it is drawn than it is, the fainter: far away the lamps run into a line that must not outshine the windows.
            let thin = b.number("ND_sqrt_float", ["float in -> " + b.number("ND_divide_float", ["float in1 = \(EaveLights.size)", "float in2 -> \(half)"])])
            let dot = not(step(length(x, y), 0.1, 1))
            colour = b.colour("ND_combine3_color3", ["float in1 = 1", "float in2 = 0.66", "float in3 = 0.27"])
            opacity = b.clamp(b.times(b.times(b.times(dot, thin), clear), input(.light)), 0, 1)
        }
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
            def Material "HouseLight"
            {
                float inputs:light = 1
                float inputs:fog = 0
                float inputs:closing = 0.002
                token outputs:mtlx:surface.connect = <\(surface)>
        \(vertex.isEmpty ? "" : "        token outputs:realitykit:vertex.connect = <\(vertex)>")

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
