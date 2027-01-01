// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The colours of a zoom 14 terrain tile as they are drawn (light, shadow of the mountains and fog are in them), to be looked up at a place.
public struct GroundPicture: Sendable {
    public var size: Int
    public var pixels: [UInt8]
    public init(size: Int, pixels: [UInt8]) { self.size = size; self.pixels = pixels }

    /// `x`, `y`: 0 ... 1 from the north-western corner of the tile. Between the pixels like the graphics chip does it.
    public func colour(_ x: Double, _ y: Double) -> SIMD3<Float> {
        let fx = min(max(x * Double(size) - 0.5, 0), Double(size - 1)), fy = min(max(y * Double(size) - 0.5, 0), Double(size - 1))
        let ix = min(Int(fx), size - 1), iy = min(Int(fy), size - 1), jx = min(ix + 1, size - 1), jy = min(iy + 1, size - 1)
        func at(_ i: Int, _ j: Int) -> SIMD3<Float> {
            let k = (j * size + i) * 4
            return SIMD3(Float(pixels[k]), Float(pixels[k + 1]), Float(pixels[k + 2])) / 255
        }
        let tx = Float(fx - Double(ix)), ty = Float(fy - Double(iy))
        return mix(mix(at(ix, iy), at(jx, iy), tx), mix(at(ix, jy), at(jx, jy), tx), ty)
    }
}

/// Dense grass beside the way, only near the rider: tufts of real blades, close together at the edge of the way and thinner further out. The foot of a
/// blade has the colour of the ground it stands on, its tip is lighter, so the grass has no visible border and fits every light, season and fog.
public enum GrassMesh {
    /// The route is cut into pieces of this length (m).
    public static let length = 20.0
    /// Metres of grass beside the way, and how far ahead of and behind the rider it is drawn.
    static let reach = 11.0
    public static let ahead = 95.0, behind = 25.0
    /// Tufts on each side of a piece at full density.
    static let tufts = 900
    /// Texture: one column for each colour (cells of ground in three shades, then flowers), from the foot (last row) to the tip (first row).
    public static let textureWidth = 256, textureHeight = 16
    private static let cellsAlong = 8, cellsAcross = 5, shades = 3
    /// Coordinate at the foot and at the tip: not on the rim of the texture, which repeats.
    static let footV: Float = 0.06, tipV: Float = 0.94

    public struct Piece: Sendable {
        public var mesh = MeshData()
        /// `textureWidth` x `textureHeight` RGBA pixels.
        public var pixels: [UInt8] = []
    }

    /// What grass must not grow on.
    public struct Obstacles: Sendable {
        /// Lines with half their width: streets, railways, streams.
        public var lines: [(points: [SIMD2<Double>], half: Double)] = []
        /// Outlines: houses, water.
        public var areas: [[SIMD2<Double>]] = []
        public init() {}

        /// The streets, railways and houses of the detail data and the water of the land cover data. The street that is the ride's own road is
        /// left out like it is in the picture (`StreetMesh`).
        public init(details: OSMData?, land: OSMData?, route: LocalRoute, surfaces: RouteSurfaces, reach: Double = 40) {
            if let details {
                var contacts: [StreetMesh.RouteContact] = []
                for street in StreetMesh.snapped(details.streets, route: route) where StreetMesh.isNear(street.points, route: route, reach: reach) {
                    let isPath = street.kind == .path, walk = street.sidewalks == .none ? 0 : StreetMesh.pavementWidth
                    for run in StreetMesh.streetRuns(street.points, route: route, clearance: isPath ? 4.5 : 9, halfRoad: 3, spacing: 3, isPath: isPath,
                                                     width: street.kind.width, surfaces: surfaces, contacts: &contacts) {
                        lines.append((run, street.kind.width / 2 + walk + 0.35))
                    }
                }
                for line in details.railways where !line.isTunnel { lines.append((line.points, 2.3)) }
                areas = details.buildings.map(\.ring)
            }
            if let land {
                for stream in land.waterways where !stream.isCovered { lines.append((stream.points, stream.width / 2 + 0.4)) }
                areas += land.polygons.filter { $0.landClass == .water }.map(\.ring)
            }
        }

        /// Only what comes near a box.
        func near(_ low: SIMD2<Double>, _ high: SIMD2<Double>) -> Obstacles {
            func touches(_ points: [SIMD2<Double>], _ margin: Double) -> Bool {
                guard var a = points.first else { return false }
                var b = a
                for p in points { a = simd_min(a, p); b = simd_max(b, p) }
                return a.x - margin <= high.x && b.x + margin >= low.x && a.y - margin <= high.y && b.y + margin >= low.y
            }
            var result = Obstacles()
            for line in lines where touches(line.points, line.half) {
                for i in 0..<max(line.points.count - 1, 0) where touches([line.points[i], line.points[i + 1]], line.half) {
                    result.lines.append(([line.points[i], line.points[i + 1]], line.half))
                }
            }
            result.areas = areas.filter { touches($0, 1) }
            return result
        }

        /// Whether a thing that needs `margin` metres around its foot would stand on a street or a track (or its foot in a house or in water).
        func blocks(_ p: SIMD2<Double>, margin: Double = 0) -> Bool {
            for line in lines {
                let a = line.points[0], d = line.points[1] - a, t = min(max(simd_dot(p - a, d) / max(simd_length_squared(d), 1e-9), 0), 1)
                if simd_length(p - a - d * t) < line.half + margin { return true }
            }
            return areas.contains { PolygonTriangulator.contains($0, p) }
        }
    }

    /// The grass of piece `index`. `nil` while the ground there is not known. `ground` gives the colour of the drawn ground.
    public static func build(route: LocalRoute, index: Int, params: SceneryParams, landCover: LandCoverMap?, obstacles: Obstacles,
                             heightAt: (_ east: Double, _ north: Double) -> Double?, ground: (_ east: Double, _ north: Double) -> SIMD3<Float>?) -> Piece? {
        let start = Double(index) * length, end = min(start + length, route.totalMeters)
        guard end > start else { return nil }
        let surfaces = params.surfaces, treeline = SeasonRules.treeline(latitude: params.latitude)
        let snowLine = SeasonRules.snowLine(season: params.season, latitude: params.latitude)
        func place(_ s: Double, _ lateral: Double) -> SIMD2<Double> {
            let p = route.point(at: s), t = route.tangent(at: s)
            return SIMD2(p.x + t.y * lateral, p.y - t.x * lateral)
        }
        var low = SIMD2<Double>(repeating: .infinity), high = SIMD2<Double>(repeating: -.infinity)
        for s in [start, (start + end) / 2, end] { for l in [-reach - 5, reach + 5] { let p = place(s, l); low = simd_min(low, p); high = simd_max(high, p) } }
        let obstacles = obstacles.near(low, high)

        // The cells of ground: how much grass grows there, and its colours.
        struct Cell { var cover = 0.0; var tall: Float = 1 }
        var cells = [Cell](repeating: Cell(), count: cellsAlong * cellsAcross * 2)
        var piece = Piece()
        piece.pixels = [UInt8](repeating: 255, count: textureWidth * textureHeight * 4)
        func paint(_ column: Int, _ foot: SIMD3<Float>, _ tip: SIMD3<Float>) {
            for row in 0..<textureHeight {
                let share = 1 - Float(row) / Float(textureHeight - 1)
                let rgba = bytes(mix(foot, tip, share * share * 0.35 + share * 0.65)), k = (row * textureWidth + column) * 4
                piece.pixels[k] = rgba[0]; piece.pixels[k + 1] = rgba[1]; piece.pixels[k + 2] = rgba[2]
            }
        }
        let meadow = GroundClassifier.meadowColours(params.season).light
        func luminance(_ c: SIMD3<Float>) -> Float { c.x * 0.3 + c.y * 0.59 + c.z * 0.11 }
        var light: Float = 0, lit: Float = 0
        for i in 0..<cellsAlong {
            for j in 0..<(cellsAcross * 2) {
                let s = start + (Double(i) + 0.5) / Double(cellsAlong) * length, half = surfaces.width(at: s) / 2
                let side = j < cellsAcross ? -1.0 : 1.0, across = (Double(j % cellsAcross) + 0.5) / Double(cellsAcross) * reach
                let p = place(s, side * (half + across)), cell = i * cellsAcross * 2 + j
                guard let h = heightAt(p.x, p.y), let colour = ground(p.x, p.y), let e = heightAt(p.x + 3, p.y), let w = heightAt(p.x - 3, p.y),
                      let n = heightAt(p.x, p.y + 3), let o = heightAt(p.x, p.y - 3) else { return nil }
                let land = landCover?.landClass(east: p.x, north: p.y) ?? .unknown
                let lawn = land == .urban ? Double(GroundClassifier.lawn(east: p.x, north: p.y)) : 0
                if land.allowsGrass || lawn > 0.3 {
                    let slope = atan(hypot((e - w) / 6, (n - o) / 6)) * 180 / .pi
                    var cover = SceneryRules.meadowCover(altitude: h, slopeDegrees: slope, treeline: treeline, snowLine: snowLine)
                    if land == .forest { cover *= 0.7 }
                    if land == .farmland { cover *= 0.8 }
                    if land == .urban { cover *= lawn }
                    cells[cell].cover = cover
                    // Short grass above the trees and in their shade; lawns are mown.
                    cells[cell].tall = (h > treeline ? 0.6 : 1) * (land == .forest ? 0.7 : 1) * (land == .urban ? 0.6 : 1) * (params.season == .winter ? 0.7 : 1)
                }
                for shade in 0..<shades {
                    // (The colour of the ground holds its light: a tip in the shade of a mountain stays dark.)
                    let tone: SIMD3<Float> = [SIMD3(1.22, 1.24, 1.05), SIMD3(1.42, 1.4, 1.15), SIMD3(1.66, 1.5, 1.2)][shade]
                    paint(cell * shades + shade, colour * [0.94, 1, 0.97][shade], simd_min(colour * tone, SIMD3(repeating: 0.96)))
                }
                light += luminance(colour); lit += 1
            }
        }
        let brightness = min(max(light / max(lit, 1) / luminance(meadow), 0.3), 1.1)
        typealias Index = ObjectPalette.Index
        let flowers = [Index.flowerYellow, Index.flowerWhite, Index.flowerBlue, Index.flowerPink, Index.flowerRed], palette = ObjectPalette.colors(season: params.season)
        let firstFlower = cells.count * shades
        for (k, flower) in flowers.enumerated() { paint(firstFlower + k, palette[flower] * brightness, palette[flower] * brightness) }
        func u(_ column: Int) -> Float { (Float(column) + 0.5) / Float(textureWidth) }

        // There is no ground inside a tunnel (`TunnelCut`).
        let tunnels = (landCover?.tunnels).map { TunnelMesh.routeIntervals(route: route, tunnels: $0, from: start - RoadLevels.reach, to: end + RoadLevels.reach) } ?? []
        let tube = Double(TunnelMesh.sideRoom + TunnelMesh.thickness)
        let blooming = params.season == .spring || params.season == .summer
        for side in [-1.0, 1.0] {
            var random = DeterministicRandom(seed: DeterministicRandom.seed(index, side > 0 ? 61 : 62, params.seed))
            for _ in 0..<tufts {
                let s = start + random.unit() * (end - start), out = pow(random.unit(), 1.7), roll = random.unit(), size = Float(random.unit()), turn = Float(random.unit())
                let shade = min(Int(random.unit() * 3), 2), bloom = random.unit(), kind = random.unit()
                let half = surfaces.width(at: s) / 2, isPath = surfaces.isPath(at: s), gap = isPath ? 0.02 : 0.3
                let i = min(Int((s - start) / length * Double(cellsAlong)), cellsAlong - 1), j = min(Int(out * Double(cellsAcross)), cellsAcross - 1)
                let cell = i * cellsAcross * 2 + j + (side > 0 ? cellsAcross : 0)
                guard roll < params.density * cells[cell].cover else { continue }
                if gap + out * reach < tube, tunnels.contains(where: { $0.contains(s) }) { continue }
                let p = place(s, side * (half + gap + out * reach))
                guard route.distanceToRoute(east: p.x, north: p.y) > half + gap * 0.7, !obstacles.blocks(p), let h = heightAt(p.x, p.y) else { continue }
                let foot = SIMD3<Float>(Float(p.x), Float(h - params.baseHeight - surfaces.trench(route: route, east: p.x, north: p.y)) - 0.03, Float(-p.y))
                // Low at the edge of a path. (Beside a road the ground is drawn up to 0.8 m lower than the road: low grass would be hidden.)
                let edge: Float = isPath ? 0.45 + 0.55 * Float(min(out * reach / 1.8, 1)) : 1
                let height = (0.26 + 0.38 * size) * cells[cell].tall * edge
                addTuft(at: foot, height: height, turn: turn, blades: out < 0.45 ? 5 : 4, isFine: out < 0.35, u: u(cell * shades + shade), into: &piece.mesh)
                guard blooming, bloom < 0.16, height > 0.14 else { continue }
                // Flowers in patches of one colour.
                let patch = ValueNoise.fbm(p.x / 12, p.y / 12, octaves: 2, seed: params.seed &+ 55)
                guard patch > 0.5 || bloom < 0.02 else { continue }
                let colour = min(Int(ValueNoise.noise(p.x / 30, p.y / 30, seed: params.seed &+ 78) * 5), 4)
                addFlower(at: foot + SIMD3(0.05, height * 0.9, 0.03), size: 0.03 + 0.025 * Float(kind), turn: turn * 6, u: u(firstFlower + max(colour, 0)), into: &piece.mesh)
            }
        }
        return piece
    }

    private static func addTriangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, u: Float, _ v: SIMD3<Float>, into mesh: inout MeshData) {
        let base = UInt32(mesh.positions.count)
        mesh.positions += [a, b, c]
        mesh.normals += [SIMD3(0, 1, 0), SIMD3(0, 1, 0), SIMD3(0, 1, 0)]
        mesh.uvs += [SIMD2(u, v.x), SIMD2(u, v.y), SIMD2(u, v.z)]
        mesh.indices += [base, base + 1, base + 2]
    }

    /// Blades that lean out of one place, each a narrow strip that ends in a tip (seen from both sides). `isFine`: bent, with a joint in the middle.
    private static func addTuft(at foot: SIMD3<Float>, height: Float, turn: Float, blades: Int, isFine: Bool, u: Float, into mesh: inout MeshData) {
        for blade in 0..<blades {
            let angle = (turn + Float(blade) / Float(blades)) * 2 * .pi + Float(blade * blade) * 0.7
            let out = SIMD3<Float>(cos(angle), 0, sin(angle)), across = SIMD3<Float>(-out.z, 0, out.x) * (0.014 + 0.036 * height)
            let long = height * (0.75 + 0.25 * Float((blade * 7) % 5) / 4), root = foot + out * 0.05
            let tip = root + out * long * 0.55 + SIMD3(0, long, 0)
            if isFine {
                let middle = root + out * long * 0.16 + SIMD3(0, long * 0.58, 0), v = footV + (tipV - footV) * 0.58
                addTriangle(root - across, root + across, middle + across * 0.75, u: u, SIMD3(footV, footV, v), into: &mesh)
                addTriangle(root - across, middle + across * 0.75, middle - across * 0.75, u: u, SIMD3(footV, v, v), into: &mesh)
                addTriangle(middle - across * 0.75, middle + across * 0.75, tip, u: u, SIMD3(v, v, tipV), into: &mesh)
            } else {
                addTriangle(root - across * 1.2, root + across * 1.2, tip, u: u, SIMD3(footV, footV, tipV), into: &mesh)
            }
        }
    }

    /// A small round blossom: two crossed squares standing on a corner, moving like the tips of the grass.
    private static func addFlower(at p: SIMD3<Float>, size: Float, turn: Float, u: Float, into mesh: inout MeshData) {
        for k in 0..<2 {
            let a = turn + Float(k) * .pi / 2, d = SIMD3<Float>(cos(a), 0, sin(a)) * size
            let up = SIMD3<Float>(0, size * 0.75, 0)
            addTriangle(p - d, p + d, p + up, u: u, SIMD3(repeating: tipV), into: &mesh)
            addTriangle(p - d, p + d, p - up, u: u, SIMD3(repeating: tipV), into: &mesh)
        }
    }
}

/// The material of the grass: its texture, and blades that sway in gusts of wind. Unlit, or lit by the sun so that shadows fall on it.
/// A graph of shader nodes as USD text, like `ReflectionGraph`.
public enum GrassGraph {
    public static let materialPath = "/Root/Grass"
    /// The names of the values that the app sets: the texture and how strong the wind is (metres that a tip moves).
    public static let textureInput = "blades", windInput = "wind"
    /// Only in the lit one: how much of the colour glows, and how much takes the light of the sun.
    public static let glowInput = "glow"
    /// Fresh snow (`SettlingSnow`): how much, and its colour (linear).
    public static let snowInput = "snow", snowColourInput = "snowColour"
    /// The shadows of the clouds (`CloudShade`).
    public static let cloudsInput = "clouds", shadeInput = "shade"

    public static func usda(lit: Bool = false, soft: Bool = false) -> String {
        var b = ReflectionGraph.Builder(root: materialPath)
        let coordinate = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")],
                               ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let uv = coordinate + "outy"
        // (The nodes count the rows of a picture from the other end than the materials without a graph.)
        let pixel = b.add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> \(coordinate)outx", "float in2 -> " + b.plus(b.times(uv, -1), 1)]) + "out"
        let texture = b.add("ND_RealityKitTexture2D_color4", [("color4f", "out")],
                            ["float2 texcoord -> \(pixel)", "asset file -> \(materialPath).inputs:\(textureInput)", "string u_wrap_mode = \"clamp_to_edge\"", "string v_wrap_mode = \"clamp_to_edge\"",
                             "string mip_filter = \"none\""]) + "out"
        // Snow lies on the tips more than at the foot.
        let white = b.times(b.plus(b.times(b.clamp(b.plus(uv, -GrassMesh.footV), 0, 1), 0.45), 0.4), "\(materialPath).inputs:\(snowInput)")
        let bright = b.colour("ND_mix_color3", ["color3f fg -> \(materialPath).inputs:\(snowColourInput)", "color3f bg -> " + b.colour("ND_convert_color4_color3", ["color4f in -> \(texture)"]), "float mix -> \(white)"])
        let place = b.parts(b.vector("ND_position_vector3", ["string space = \"object\""]))
        let shade = b.cloudShade(x: place.x, z: place.z, clouds: "\(materialPath).inputs:\(cloudsInput)", shade: "\(materialPath).inputs:\(shadeInput)")
        let colour = b.colour("ND_multiply_color3FA", ["color3f in1 -> \(bright)", "float in2 -> \(shade)"])
        let surface: String
        if lit {
            let glow = b.colour("ND_multiply_color3FA", ["color3f in1 -> \(colour)", "float in2 -> \(materialPath).inputs:\(glowInput)"])
            var sunny = colour
            if soft {
                let eye = b.parts(b.vector("ND_realitykit_cameraposition_vector3", []))
                let away = b.number("ND_magnitude_vector3", ["float3 in -> " + b.vector("ND_combine3_vector3", [
                    "float in1 -> " + b.minus(place.x, eye.x), "float in2 -> " + b.minus(place.y, eye.y), "float in3 -> " + b.minus(place.z, eye.z)])])
                sunny = b.colour("ND_multiply_color3FA", ["color3f in1 -> \(colour)", "float in2 -> " + b.softShade(place, away: away, root: materialPath, on: .grass)])
            }
            surface = b.add("ND_realitykit_pbr_surfaceshader", [("token", "out")], ["color3f baseColor -> \(sunny)", "color3f emissiveColor -> \(glow)", "float roughness = 1",
                                                                                "float metallic = 0", "float specular = 0"]) + "out"
        } else {
            surface = b.add("ND_realitykit_unlit_surfaceshader", [("token", "out")], ["color3f color -> \(colour)", "bool applyPostProcessToneMap = 1"]) + "out"
        }

        // Gusts run over the meadow; every blade trembles a little in between. The foot stays where it is.
        let time = b.number("ND_time_float", [])
        func wave(_ x: Float, _ z: Float, _ speed: Float) -> String {
            b.number("ND_sin_float", ["float in -> " + b.plus(b.plus(b.times(place.x, x), b.times(place.z, z)), b.times(time, speed))])
        }
        let gust = b.plus(b.times(wave(0.32, 0.21, -1.3), 0.6), b.times(wave(-0.11, 0.47, -0.8), 0.4)), tremble = b.times(wave(2.9, 3.7, 5.2), 0.22)
        let share = b.clamp(b.plus(uv, -GrassMesh.footV), 0, 1), bend = b.times(b.times(share, share), "\(materialPath).inputs:\(windInput)")
        let east = b.times(bend, b.plus(b.plus(gust, tremble), 0.35)), south = b.times(bend, b.plus(b.times(gust, 0.4), tremble))
        let offset = b.vector("ND_combine3_vector3", ["float in1 -> \(east)", "float in2 = 0", "float in3 -> \(south)"])
        let vertex = b.add("ND_realitykit_geometrymodifier_2_0_vertexshader", [("token", "out")], ["float3 modelPositionOffset -> \(offset)"]) + "out"
        return """
        #usda 1.0
        (
            defaultPrim = "Root"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Root"
        {
            def Material "Grass"
            {
                asset inputs:\(textureInput)
                float inputs:\(windInput) = 0
                float inputs:\(glowInput) = 1
                float inputs:\(snowInput) = 0
                color3f inputs:\(snowColourInput) = (1, 1, 1)
                asset inputs:\(cloudsInput)
                float inputs:\(shadeInput) = 0
        \(ShadowRules.declarations(soft))        token outputs:mtlx:surface.connect = <\(surface)>
                token outputs:realitykit:vertex.connect = <\(vertex)>

        \(b.nodes.joined(separator: "\n\n"))
            }
        }

        """
    }
}
