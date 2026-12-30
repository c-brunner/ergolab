// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Laundry on lines beside houses and scarecrows on fields. Made up, always the same for a course.
public enum YardLife {
    /// What must be known about the land and what stands on it.
    public struct Ground {
        public var landClass: (_ place: SIMD2<Double>) -> LandClass, houses: [[SIMD2<Double>]], streets: [[SIMD2<Double>]]
        /// Vineyards and orchards.
        public var rows: [[SIMD2<Double>]]
        /// `nil`: not loaded yet.
        public var heightAt: (_ east: Double, _ north: Double) -> Double?
        public init(landClass: @escaping (_ place: SIMD2<Double>) -> LandClass, houses: [[SIMD2<Double>]] = [], streets: [[SIMD2<Double>]] = [], rows: [[SIMD2<Double>]] = [], heightAt: @escaping (_ east: Double, _ north: Double) -> Double?) {
            self.landClass = landClass; self.houses = houses; self.streets = streets; self.rows = rows; self.heightAt = heightAt
        }
        /// A field without rows, with no house within some metres.
        public func isField(_ p: SIMD2<Double>, clear: Double = 4) -> Bool {
            landClass(p) == .farmland && !rows.contains { PolygonTriangulator.contains($0, p) } && !houses.contains { WaterBirds.isNear($0, p, clear) }
        }
        /// Whether a street runs within `width` metres.
        func hasStreet(near p: SIMD2<Double>, _ width: Double) -> Bool {
            streets.contains { line in
                zip(line, line.dropFirst()).contains { a, b in
                    let d = b - a, length = simd_length_squared(d), t = length > 0 ? min(max(simd_dot(p - a, d) / length, 0), 1) : 0
                    return simd_distance(a + d * t, p) < width
                }
            }
        }
    }

    // MARK: Laundry

    public struct Line: Sendable, Equatable { public var a: SIMD3<Float>, b: SIMD3<Float>, own: Int }
    static let post: Float = 1.95, length = 5.4, houseReach = 55.0, limit = 14

    /// On dry days, not in winter.
    public static func hangsOut(season: LiveSeason, sunElevation: Double, precipitation: PrecipitationKind) -> Bool { season != .winter && precipitation == .none && sunElevation > 0 }

    /// The lines between two distances: one of four houses near the way has one, on the side towards the way if there is room.
    public static func lines(homes: [[SIMD2<Double>]], route: LocalRoute, from start: Double, to end: Double, on ground: Ground) -> [Line] {
        var found: [Line] = []
        for ring in homes where found.count < limit && ring.count >= 3 {
            let middle = ring.reduce(SIMD2<Double>(), +) / Double(ring.count)
            var random = DeterministicRandom(seed: DeterministicRandom.seed(Int((middle.x * 10).rounded()), Int((middle.y * 10).rounded()), 7_517))
            guard random.unit() < 0.25, let near = route.nearest(east: middle.x, north: middle.y, limit: houseReach), near.along >= start, near.along < end else { continue }
            let to = route.point(at: near.along) - middle, first = atan2(to.y, to.x), own = Int(random.unit() * 1000)
            search: for turn in [0.0, 0.6, -0.6, 1.2, -1.2, 1.9, -1.9] {
                let out = SIMD2(cos(first + turn), sin(first + turn)), side = SIMD2(-out.y, out.x), edge = ring.map { simd_dot($0 - middle, out) }.max() ?? 0
                let p = middle + out * (edge + 3.2), a = p - side * length / 2, b = p + side * length / 2
                let probes = [a - side, a, p, b, b + side]
                for q in probes {
                    let land = ground.landClass(q)
                    guard land != .water, land != .forest, land != .farmland, route.distanceToRoute(east: q.x, north: q.y, limit: 12) > 6.5, !ground.hasStreet(near: q, 4.5),
                          !ground.houses.contains(where: { WaterBirds.isNear($0, q, 1.4) }) else { continue search }
                }
                guard let ha = ground.heightAt(a.x, a.y), let hb = ground.heightAt(b.x, b.y), let hp = ground.heightAt(p.x, p.y), abs(ha - hb) < 0.6, abs(hp - (ha + hb) / 2) < 0.25 else { continue }
                found.append(Line(a: SIMD3(Float(a.x), Float(ha), Float(-a.y)), b: SIMD3(Float(b.x), Float(hb), Float(-b.y)), own: own))
                break
            }
        }
        return found
    }

    /// The posts and the line.
    static func addPosts(_ line: Line, into mesh: inout MeshData) {
        typealias I = ObjectPalette.Index
        let up = SIMD3<Float>(0, post, 0), along = simd_normalize((line.b - line.a) * SIMD3(1, 0, 1)), across = SIMD3(-along.z, 0, along.x)
        for foot in [line.a, line.b] {
            mesh.addPost(base: foot - SIMD3(0, 0.15, 0), height: post + 0.2, halfWidth: 0.045, paletteIndex: I.wallWood)
            mesh.addBeam(from: foot + up - across * 0.3, to: foot + up + across * 0.3, width: 0.05, height: 0.05, paletteIndex: I.wallWood)
        }
        mesh.addBeam(from: line.a + up, to: line.b + up, width: 0.012, height: 0.012, paletteIndex: I.metal)
    }

    static let columns = 6, rows = 5, colours = 8
    /// The pieces that hang on the lines, at rest. `uv` = across the piece (0 ... 1) + 2 x its colour; down (0 ... 1) + 2 x a number of its own (0 ..< 16).
    public static func laundry(_ lines: [Line]) -> MeshData {
        var mesh = MeshData()
        for line in lines {
            var random = DeterministicRandom(seed: DeterministicRandom.seed(line.own, 3, 7_523))
            let whole = line.b - line.a, length = simd_length(whole), along = whole / length, level = simd_normalize(whole * SIMD3(1, 0, 1)), across = SIMD3(-level.z, 0, level.x)
            var at: Float = 0.3
            while true {
                let isSheet = random.unit() < 0.35, wide = Float(isSheet ? random.range(1.2, 1.7) : random.range(0.4, 0.75)), high = Float(isSheet ? random.range(1.1, 1.35) : random.range(0.5, 0.85))
                // (Sheets are white or pale.)
                let colour = isSheet ? 0 : Int(random.unit() * Double(colours)), own = Int(random.unit() * 16)
                guard at + wide < length - 0.25 else { break }
                let base = UInt32(mesh.positions.count)
                for r in 0...rows {
                    for c in 0...columns {
                        let u = Float(c) / Float(columns), v = Float(r) / Float(rows)
                        mesh.positions.append(line.a + along * (at + wide * u) + SIMD3(0, post - 0.01 - high * v, 0))
                        mesh.normals.append(across)
                        mesh.uvs.append(SIMD2(u + 2 * Float(colour), v + 2 * Float(own)))
                    }
                }
                for r in 0..<UInt32(rows) {
                    for c in 0..<UInt32(columns) {
                        let a = base + r * UInt32(columns + 1) + c, d = a + UInt32(columns + 1)
                        mesh.indices += [a, d, a + 1, a + 1, d, d + 1]
                    }
                }
                at += wide + Float(random.range(0.08, 0.35))
            }
        }
        return mesh
    }
    /// How far the wind takes the lower edge (m).
    static let swing: Float = 0.3

    // MARK: Scarecrows

    /// The feet of the scarecrows between two distances, on fields where neither bales lie nor a sprinkler turns (`WaterJets`).
    public static func scarecrows(route: LocalRoute, from start: Double, to end: Double, season: LiveSeason, seed: UInt64, on ground: Ground) -> [SIMD3<Float>] {
        guard season != .winter else { return [] }
        var found: [SIMD3<Float>] = []
        for piece in Int((start / FieldLife.spacing).rounded(.up))..<max(Int((end / FieldLife.spacing).rounded(.up)), Int((start / FieldLife.spacing).rounded(.up))) {
            for side in 0...1 {
                var random = DeterministicRandom(seed: DeterministicRandom.seed(piece, side, 7_411))
                let roll = random.unit()
                // (Sprinklers take the rolls below.)
                guard roll >= WaterJets.share, roll < WaterJets.share + 0.3, FieldLife.kind(piece: piece, side: side, land: .farmland, season: .summer, seed: seed) == nil else { continue }
                for _ in 0..<5 {
                    let s = Double(piece) * FieldLife.spacing + random.range(5, 110)
                    guard s < route.totalMeters else { continue }
                    let t = route.tangent(at: s), p = route.point(at: s) + SIMD2(t.y, -t.x) * (side == 0 ? -1 : 1) * random.range(13, 24)
                    guard (0..<6).allSatisfy({ let a = Double($0) * .pi / 3; return ground.isField(p + SIMD2(cos(a), sin(a)) * 4) }), route.distanceToRoute(east: p.x, north: p.y, limit: 20) > 9, !ground.hasStreet(near: p, 5),
                          let h = ground.heightAt(p.x, p.y) else { continue }
                    found.append(SIMD3(Float(p.x), Float(h), Float(-p.y)))
                    break
                }
            }
        }
        return found
    }

    /// Old clothes on two poles, straw at the hands, a hat; it looks towards `facing` (a direction on the ground).
    static func addScarecrow(at foot: SIMD3<Float>, facing: SIMD3<Float>, own: Int, into mesh: inout MeshData) {
        typealias I = ObjectPalette.Index
        let forward = simd_normalize(facing * SIMD3(1, 0, 1)), right = SIMD3(-forward.z, 0, forward.x), up = SIMD3<Float>(0, 1, 0)
        let shirt = [I.flowerBlue, I.shutterRed, I.shutterGreen][own % 3], tilt = (Float(own % 7) - 3) * 0.02, spine = simd_normalize(up + right * tilt)
        let shoulders = foot + spine * 1.45
        mesh.addBeam(from: foot - up * 0.15, to: foot + spine * 1.75, width: 0.06, height: 0.06, paletteIndex: I.trunk)
        mesh.addBeam(from: shoulders - right * 0.85, to: shoulders + right * 0.85, width: 0.05, height: 0.05, paletteIndex: I.trunk)
        mesh.addEllipsoid(center: foot + spine * 1.18, radii: SIMD3(0.23, 0.4, 0.15), axisX: right, axisY: spine, axisZ: -forward, sides: 9, rings: 7, paletteIndex: shirt)
        for side: Float in [-1, 1] {
            // Wide sleeves that hang a little, straw at their ends.
            mesh.addCapsule(from: shoulders + right * side * 0.12 - up * 0.04, to: shoulders + right * side * 0.68 - up * 0.07, radius: 0.085, sides: 7, paletteIndex: shirt)
            for k in 0..<4 {
                let a = Float(k) * 1.57 + 0.3
                mesh.addBeam(from: shoulders + right * side * 0.7 - up * 0.05, to: shoulders + right * side * 0.95 + (up * sin(a) + forward * cos(a)) * 0.09 - up * 0.1, width: 0.018, height: 0.018, paletteIndex: I.wallYellow)
            }
            mesh.addCapsule(from: foot + spine * 0.85 + right * side * 0.09, to: foot + spine * 0.35 + right * side * 0.13, radius: 0.08, sides: 7, paletteIndex: I.balconyWood)
        }
        let head = foot + spine * 1.72
        mesh.addEllipsoid(center: head, radii: SIMD3(0.13, 0.15, 0.13), axisX: right, axisY: spine, axisZ: -forward, sides: 9, rings: 7, paletteIndex: I.wallBeige)
        mesh.addEllipsoid(center: head + spine * 0.1, radii: SIMD3(0.29, 0.02, 0.29), axisX: right, axisY: spine, axisZ: -forward, sides: 12, rings: 4, paletteIndex: I.shutterBrown)
        mesh.addCone(base: head + spine * 0.1, radius: 0.15, height: 0.22, sides: 9, rotation: 0, paletteIndex: I.shutterBrown, bottom: false)
    }

    // MARK: A piece of the course

    public struct Piece: Sendable {
        /// Stands, posts and scarecrows; then what moves.
        public var mesh = MeshData(), water = MeshData(), laundry = MeshData()
        public var sprinklers = 0, lines = 0, scarecrows = 0
        /// A height was missing: it has to be made again.
        public var isOpen = false
        public init() {}
    }
    public struct Wishes: Sendable { public var sprinklers: Bool, laundry: Bool, scarecrows: Bool; public init(sprinklers: Bool, laundry: Bool, scarecrows: Bool) { self.sprinklers = sprinklers; self.laundry = laundry; self.scarecrows = scarecrows } }

    public static func piece(route: LocalRoute, from start: Double, to end: Double, season: LiveSeason, seed: UInt64, wishes: Wishes, homes: [[SIMD2<Double>]], on ground: Ground) -> Piece {
        var piece = Piece(), isOpen = false, ground = ground
        let heightAt = ground.heightAt
        ground.heightAt = { east, north in let h = heightAt(east, north); if h == nil { isOpen = true }; return h }
        if wishes.sprinklers {
            let feet = WaterJets.sprinklers(route: route, from: start, to: end, seed: seed, isFree: { ground.isField($0) }, heightAt: ground.heightAt)
            for foot in feet { WaterJets.addStand(at: foot, into: &piece.mesh) }
            piece.water = WaterJets.mesh(.sprinkler, at: feet.map { $0 + SIMD3(0, WaterJets.nozzle, 0) })
            piece.sprinklers = feet.count
        }
        if wishes.laundry {
            let lines = lines(homes: homes, route: route, from: start, to: end, on: ground)
            for line in lines { addPosts(line, into: &piece.mesh) }
            piece.laundry = laundry(lines)
            piece.lines = lines.count
        }
        if wishes.scarecrows {
            for (n, foot) in scarecrows(route: route, from: start, to: end, season: season, seed: seed, on: ground).enumerated() {
                let near = route.nearest(east: Double(foot.x), north: Double(-foot.z), limit: 60).map { route.point(at: $0.along) } ?? SIMD2(Double(foot.x), Double(-foot.z) + 1)
                addScarecrow(at: foot, facing: SIMD3(Float(near.x), 0, Float(-near.y)) - foot, own: n + Int(abs(foot.x)) % 5, into: &piece.mesh)
                piece.scarecrows += 1
            }
        }
        piece.isOpen = isOpen
        return piece
    }
}

/// The material of the laundry: a graph of shader nodes as USD text. The wind moves the lower edge more than the upper one.
public enum LaundryGraph {
    public static let materialPath = "/Root/Laundry"

    public static func usda() -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        let light = "\(materialPath).inputs:\(WaterJetGraph.Input.light.rawValue)"
        func floor(_ value: String) -> String { b.number("ND_floor_float", ["float in -> \(value)"]) }
        func sine(_ value: String) -> String { b.number("ND_sin_float", ["float in -> \(value)"]) }
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let colour = floor(b.times(b.plus(uv + "outx", 0.5), 0.5)), own = floor(b.times(b.plus(uv + "outy", 0.5), 0.5))
        let u = b.minus(uv + "outx", b.times(colour, 2)), v = b.minus(uv + "outy", b.times(own, 2)), time = b.number("ND_time_float", [])
        // A slow swing in the gusts, and a small wave that runs through the cloth.
        let gust = b.plus(b.times(sine(b.plus(b.times(time, 0.9), b.times(own, 0.2))), 0.5), 0.55), swing = b.plus(b.times(sine(b.plus(b.times(time, 2.3), b.times(own, 0.7))), 0.35), 0.5)
        let wave = b.plus(b.plus(b.times(time, 4.1), b.times(u, 4.5)), b.plus(b.times(v, -3.2), b.times(own, 1.9)))
        let out = b.times(b.plus(b.times(b.times(gust, swing), YardLife.swing), b.times(sine(wave), 0.045)), b.times(v, b.plus(b.times(v, 0.4), 0.6)))
        let normal = b.parts(b.vector("ND_normal_vector3", ["string space = \"object\""]))
        let offset = b.vector("ND_combine3_vector3", ["float in1 -> " + b.times(normal.x, out), "float in2 -> " + b.times(b.times(out, out), 0.5), "float in3 -> " + b.times(normal.z, out)])
        // White (number 0) or a soft colour; the folds are a little darker.
        let isWhite = b.plus(b.times(b.clamp(colour, 0, 1), -1), 1), fold = b.plus(b.times(b.number("ND_cos_float", ["float in -> \(wave)"]), 0.09), 0.91), shade = b.times(b.times(fold, light), 0.9)
        func part(_ shift: Float) -> String {
            let tone = b.plus(b.times(sine(b.plus(b.times(colour, 2.4), shift)), 0.33), 0.5)
            return b.times(shade, b.plus(b.times(b.minus(b.plus(b.times(tone, 0), 1), tone), isWhite), tone))
        }
        let paint = b.colour("ND_combine3_color3", ["float in1 -> " + part(0), "float in2 -> " + part(1.9), "float in3 -> " + part(3.7)])
        let vertex = b.add("ND_realitykit_geometrymodifier_2_0_vertexshader", [("token", "out")], ["float3 modelPositionOffset -> \(offset)"]) + "out"
        let surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")], ["color3f color -> \(paint)", "bool applyPostProcessToneMap = 1"]) + "out"
        return """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "Laundry"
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
