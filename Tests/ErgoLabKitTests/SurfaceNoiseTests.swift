// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd
import Testing
@testable import ErgoLabKit

/// The noise on the ground and the road, computed here node by node as the shader does it (with noise of the same kind and range, not the same numbers).
@Suite struct SurfaceNoiseTests {
    static let root = "/Root/X"

    /// What a place is like; the names are those of the inputs that the nodes ask for.
    struct Spot {
        var world = SIMD3<Float>.zero, away: Float = 0, grass: Float = 0, loose: Float = 0, rock: Float = 0
        var wet: Float = 0, snow: Float = 0, kind: Float = 0, across: Float = 0.5
        func value(_ name: String) -> Float {
            switch name {
            case "x": world.x
            case "y": world.y
            case "z": world.z
            case "away": away
            case "grass": grass
            case "loose": loose
            case "rock": rock
            case "finishWet": wet
            case "finishSnow": snow
            case "finishKind": kind
            default: 0
            }
        }
    }

    /// The nodes of `SurfaceNoise` for a white surface: what comes out is the factor for the colour.
    struct Graph {
        enum Source { case constant(SIMD4<Float>), input(String), node(Int, Int) }
        struct Node { var id: String, inputs: [String: Source] }
        let nodes: [Node]

        init(_ kind: SurfaceFinish.Place.Kind) {
            func input(_ name: String) -> String { "\(root).inputs:\(name)" }
            var b = ReflectionGraph.Builder(root: root)
            let white = b.colour("ND_combine3_color3", ["float in1 = 1", "float in2 = 1", "float in3 = 1"])
            _ = SurfaceNoise.colour(&b, white, at: .init(kind: kind, world: (input("x"), input("y"), input("z")), eye: (input("x"), input("y"), input("z")), away: input("away"),
                                                         grass: input("grass"), loose: input("loose"), rockEast: input("rock"), rockNorth: input("none"), root: root))
            nodes = b.nodes.map { text in
                var node = Node(id: "", inputs: [:])
                for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                    if line.contains("info:id") { node.id = String(line.split(separator: "\"")[1]) }
                    guard let start = line.range(of: " inputs:") else { continue }
                    let rest = line[start.upperBound...]
                    if let connect = rest.range(of: ".connect = <") {
                        let target = rest[connect.upperBound...].dropLast()
                        if let input = target.range(of: ".inputs:") { node.inputs[String(rest[..<connect.lowerBound])] = .input(String(target[input.upperBound...])) } else {
                            let parts = target.dropFirst(root.count + 2).components(separatedBy: ".outputs:")
                            node.inputs[String(rest[..<connect.lowerBound])] = .node(Int(parts[0])!, ["outx": 0, "outy": 1, "outz": 2][parts[1]] ?? -1)
                        }
                    } else {
                        let parts = rest.components(separatedBy: " = ")
                        node.inputs[parts[0]] = .constant(SIMD4(repeating: Float(parts[1]) ?? 0))
                    }
                }
                return node
            }
        }

        var noises: Int { nodes.count { $0.id.contains("noise") } }

        func factor(_ spot: Spot) -> SIMD3<Float> {
            var values = [SIMD4<Float>](repeating: .zero, count: nodes.count)
            for (index, node) in nodes.enumerated() {
                func at(_ name: String) -> SIMD4<Float> {
                    switch node.inputs[name] {
                    case .constant(let v): return v
                    case .input(let name): return SIMD4(repeating: spot.value(name))
                    case .node(let n, let part): return part < 0 ? values[n] : SIMD4(repeating: values[n][part])
                    case nil: Issue.record("\(node.id) without \(name)"); return .zero
                    }
                }
                switch node.id {
                case "ND_add_float": values[index] = at("in1") + at("in2")
                case "ND_subtract_float": values[index] = at("in1") - at("in2")
                case "ND_multiply_float", "ND_multiply_color3": values[index] = at("in1") * at("in2")
                case "ND_absval_float": values[index] = abs(at("in"))
                case "ND_clamp_float": values[index] = simd_clamp(at("in"), at("low"), at("high"))
                case "ND_smoothstep_float": values[index] = SIMD4(repeating: smoothstep(at("low").x, at("high").x, at("in").x))
                case "ND_combine2_vector2": values[index] = SIMD4(at("in1").x, at("in2").x, 0, 0)
                case "ND_combine3_vector3", "ND_combine3_color3": values[index] = SIMD4(at("in1").x, at("in2").x, at("in3").x, 0)
                case "ND_separate2_vector2", "ND_separate3_vector3": values[index] = at("in")
                case "ND_texcoord_vector2": values[index] = SIMD4(spot.across, 0, 0, 0)
                case "ND_noise2d_vector3": let p = at("texcoord"); values[index] = SIMD4(Self.noise(p.x, p.y, 1), Self.noise(p.x, p.y, 2), Self.noise(p.x, p.y, 3), 0)
                case "ND_noise2d_float": let p = at("texcoord"); values[index] = SIMD4(repeating: Self.noise(p.x, p.y, 4))
                default: Issue.record("unknown node \(node.id)")
                }
            }
            let last = values[nodes.count - 1]
            return SIMD3(last.x, last.y, last.z)
        }

        static func hash(_ x: Int, _ y: Int, _ z: Int) -> Int {
            var h = UInt64(bitPattern: Int64(x &* 73_856_093 ^ y &* 19_349_663 ^ z &* 83_492_791))
            h = (h ^ (h >> 30)) &* 0xbf58476d1ce4e5b9; h = (h ^ (h >> 27)) &* 0x94d049bb133111eb
            return Int((h ^ (h >> 31)) & 15)
        }
        static func ease(_ t: Float) -> Float { t * t * t * (t * (t * 6 - 15) + 10) }
        /// Gradient noise as in MaterialX, in the plane.
        static func noise(_ x: Float, _ y: Float, _ channel: Int) -> Float {
            let i = Int(x.rounded(.down)), j = Int(y.rounded(.down)), fx = x - Float(i), fy = y - Float(j), u = ease(fx), v = ease(fy)
            func slope(_ di: Int, _ dj: Int) -> Float {
                let h = hash(i + di, j + dj, channel) & 7, x = fx - Float(di), y = fy - Float(dj), a = h < 4 ? x : y, b = 2 * (h < 4 ? y : x)
                return (h & 1 != 0 ? -a : a) + (h & 2 != 0 ? -b : b)
            }
            let low = slope(0, 0) * (1 - u) + slope(1, 0) * u, high = slope(0, 1) * (1 - u) + slope(1, 1) * u
            return 0.6616 * (low * (1 - v) + high * v)
        }
    }

    /// The factors at many places of one kind.
    static func factors(_ graph: Graph, count: Int = 1500, _ make: (SIMD3<Float>, Float) -> Spot) -> [SIMD3<Float>] {
        var random = DeterministicRandom(seed: 5)
        return (0..<count).map { _ in
            let world = SIMD3(Float(random.unit()) * 4000 - 2000, Float(random.unit()) * 300, Float(random.unit()) * 4000 - 2000)
            return graph.factor(make(world, Float(random.unit())))
        }
    }
    static func mean(_ all: [SIMD3<Float>]) -> SIMD3<Float> { all.reduce(.zero, +) / Float(all.count) }
    static func spread(_ all: [SIMD3<Float>]) -> Float { let m = mean(all); return (all.reduce(0) { $0 + simd_length_squared($1 - m) } / Float(all.count) / 3).squareRoot() }

    @Test func theGroundGetsPatchesButIsAsBrightAsBefore() {
        let graph = Graph(.ground), brightness = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        // (Weighted with the colour of the ground: earth has more red than grass, but it is not brighter.)
        for (name, colour, make) in [("grass", SIMD3<Float>(0.14, 0.23, 0.05), { Spot(world: $0, grass: 1) }), ("loose", SIMD3(0.3, 0.28, 0.23), { Spot(world: $0, loose: 1) }),
                                     ("rock", SIMD3(0.3, 0.28, 0.23), { Spot(world: $0, rock: 1) })] as [(String, SIMD3<Float>, (SIMD3<Float>) -> Spot)] {
            let all = Self.factors(graph) { world, _ in make(world) }, change = simd_dot(Self.mean(all) * colour, brightness) / simd_dot(colour, brightness)
            #expect(abs(change - 1) < 0.02, "\(name): \(change)")
            #expect(Self.spread(all) > 0.05, "\(name): \(Self.spread(all))")
        }
    }

    @Test func theRoadGetsMudButIsAsBrightAsBefore() {
        let graph = Graph(.road)
        func all(_ surface: RoadSurface, wet: Float) -> [SIMD3<Float>] {
            Self.factors(graph) { world, across in Spot(world: world, wet: wet, kind: surface.finishCode, across: across) }
        }
        for surface in RoadSurface.allCases {
            let dry = all(surface, wet: 0), rain = all(surface, wet: 1)
            #expect(abs(simd_reduce_add(Self.mean(dry)) / 3 - 1) < 0.02 && abs(simd_reduce_add(Self.mean(rain)) / 3 - 1) < 0.03, "\(surface): \(Self.mean(dry)) \(Self.mean(rain))")
            if surface == .boardwalk { #expect(dry.allSatisfy { $0 == .one }) } else { #expect(Self.spread(rain) > 1.3 * Self.spread(dry), "\(surface)") }
        }
        let spreads = [RoadSurface.asphalt, .gravel, .mud].map { Self.spread(all($0, wet: 0)) }
        #expect(spreads[0] < 0.05 && spreads[0] < spreads[1] && spreads[1] < spreads[2] && spreads[2] > 0.1, "\(spreads)")
    }

    @Test func nothingIsLeftFarAwayNorUnderSnow() {
        let ground = Graph(.ground), road = Graph(.road)
        #expect(SurfaceNoise.wide.end < 500 && SurfaceNoise.middle.end < SurfaceNoise.wide.end && SurfaceNoise.fine.end < SurfaceNoise.middle.end)
        let far = Self.factors(ground, count: 200) { world, _ in Spot(world: world, away: 485, grass: 0.5, loose: 0.2, rock: 0.3) }
        let winter = Self.factors(ground, count: 200) { world, _ in Spot(world: world, grass: 0.5, loose: 0.2, rock: 0.3, snow: 1) }
        let farRoad = Self.factors(road, count: 200) { world, across in Spot(world: world, away: 175, wet: 1, kind: RoadSurface.mud.finishCode, across: across) }
        let winterRoad = Self.factors(road, count: 200) { world, across in Spot(world: world, wet: 1, snow: 1, kind: RoadSurface.mud.finishCode, across: across) }
        for all in [far, winter, farRoad, winterRoad] { #expect(all.allSatisfy { $0 == .one }) }
    }

    @Test func theNoiseStaysCheap() {
        #expect(Graph(.ground).noises <= 3 && Graph(.road).noises <= 3)
        #expect(Graph(.ground).nodes.count < 150 && Graph(.road).nodes.count < 220, "\(Graph(.ground).nodes.count) \(Graph(.road).nodes.count)")
    }

    @Test func theGraphsAreWhole() {
        #expect(GraphText(GroundGraph.usda(finish: .noise), material: GroundGraph.materialPath).isWhole)
        for (lit, ragged) in [(false, false), (true, false), (false, true)] { #expect(GraphText(RoadGraph.usda(lit: lit, ragged: ragged, finish: .noise), material: RoadGraph.materialPath).isWhole) }
    }
}
