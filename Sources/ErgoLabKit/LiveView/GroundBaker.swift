// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

// Textures of the live view, computed on the CPU from heights and rules: the ground of a terrain tile, the sky, the
// road and the colour table of the plants. Output is plain RGBA bytes; the app turns them into textures.

func rgb(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> { SIMD3(r, g, b) / 255 }

func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }

func bytes(_ c: SIMD3<Float>) -> [UInt8] {
    [UInt8(min(max(c.x, 0), 1) * 255), UInt8(min(max(c.y, 0), 1) * 255), UInt8(min(max(c.z, 0), 1) * 255), 255]
}

public struct GroundSample: Sendable, Equatable {
    public var albedo: SIMD3<Float>
    /// 0 ... 1
    public var snow: Float
    public var rock: Float
    /// What is to be seen there from close by.
    public var detail = GroundDetail.Kinds()
}

/// What the ground looks like at one point, from altitude, slope, noise and season (stylised, saturated colours).
public enum GroundClassifier {
    /// The grass of a season, for the ground and for the grass on a track.
    static func meadowColours(_ season: LiveSeason) -> (light: SIMD3<Float>, dark: SIMD3<Float>) {
        switch season {
        case .spring: (rgb(128, 182, 76), rgb(96, 150, 60))
        case .summer: (rgb(102, 160, 62), rgb(84, 138, 52))
        case .autumn: (rgb(152, 140, 64), rgb(132, 112, 52))
        case .winter: (rgb(150, 138, 110), rgb(128, 116, 94))
        }
    }

    /// How much of the ground between houses is lawn at a place (0: paved or gravel, 1: lawn), in patches of some 20 m. The picture of the ground
    /// and the blades of `GrassMesh` both ask here, so that grass grows where the ground is green.
    static func lawn(east: Double, north: Double) -> Float {
        smoothstep(0.4, 0.52, Float(ValueNoise.fbm(east / 24, north / 24, octaves: 2, seed: 91)))
    }

    public static func sample(altitude: Float, slopeDegrees: Float, noiseLarge: Float, noiseMedium: Float, noiseFine: Float,
                              season: LiveSeason, latitude: Double, land: LandClass = .unknown, lawn: Float = 0) -> GroundSample {
        let treeline = Float(SeasonRules.treeline(latitude: latitude)) + (noiseLarge - 0.5) * 300
        let snowLine = Float(SeasonRules.snowLine(season: season, latitude: latitude)) + (noiseLarge - 0.5) * 250

        let (meadow, meadowAlt) = meadowColours(season)
        let forestFloor: SIMD3<Float> = switch season {
        case .spring: rgb(60, 98, 48)
        case .summer: rgb(44, 82, 42)
        case .autumn: rgb(72, 84, 42)
        case .winter: rgb(52, 64, 48)
        }
        let scree = rgb(150, 142, 132), rock = rgb(128, 120, 112), rockDark = rgb(96, 90, 86)

        var colour = mix(meadowAlt, meadow, smoothstep(0.35, 0.65, noiseMedium))
        // Forest floor below the tree line, patchy near it.
        let belowTreeline = 1 - smoothstep(treeline - 120, treeline + 40, altitude)
        var forest = belowTreeline * (0.35 + 0.65 * smoothstep(0.35, 0.6, noiseLarge))
        // Mapped land cover (OpenStreetMap) replaces the guess where it is known.
        switch land {
        case .forest: forest = max(forest, 0.9 * (1 - smoothstep(treeline + 100, treeline + 300, altitude)))
        case .meadow, .farmland, .scrub, .urban: forest = 0
        default: break
        }
        colour = mix(colour, forestFloor, forest)
        // Golden larches below the tree line in autumn.
        if season == .autumn {
            let band = smoothstep(treeline - 350, treeline - 150, altitude) * (1 - smoothstep(treeline - 20, treeline + 80, altitude))
            colour = mix(colour, rgb(196, 120, 44), band * smoothstep(0.4, 0.6, noiseMedium))
        }
        // Scree and rock high up and on slopes.
        colour = mix(colour, scree, smoothstep(treeline + 350, treeline + 900, altitude + (noiseMedium - 0.5) * 150))
        let screeSlope = smoothstep(26, 34, slopeDegrees) * smoothstep(treeline - 100, treeline + 300, altitude)
        colour = mix(colour, scree, screeSlope * 0.8)
        let rockAmount = smoothstep(33, 45, slopeDegrees + (noiseFine - 0.5) * 10)
        // Rock shows layers: ledges and faces alternate every few metres of height, with a slow drift between grey and warm tones.
        let ledge = smoothstep(-0.25, 0.25, sin(altitude * 0.55 + noiseMedium * 4))
        let drift = 0.5 + 0.5 * sin(altitude * 0.13 + noiseLarge * 6)
        let layered = mix(mix(rockDark, rock, ledge), rgb(150, 118, 94), drift * 0.3 * (0.4 + 0.6 * ledge))
        colour = mix(colour, layered, rockAmount)
        switch land {
        case .farmland:
            let tone = smoothstep(0.3, 0.7, noiseMedium)
            colour = mix(colour, mix(meadow, rgb(176, 156, 84), tone), 0.7)
        case .scrub: colour = mix(colour, rgb(86, 100, 52), 0.65)
        case .urban: colour = mix(mix(colour, rgb(150, 148, 140), 0.6), mix(meadowAlt, meadow, 0.7), lawn * 0.9)
        case .scree: colour = mix(colour, scree, 0.9)
        case .rock: colour = mix(colour, layered, 0.9)
        case .glacier: colour = mix(colour, rgb(222, 234, 246), 0.9)
        case .water:
            let lake = mix(rgb(40, 92, 138), rgb(74, 130, 174), noiseFine)
            colour = season == .winter ? mix(lake, rgb(206, 222, 234), 0.6) : lake
        default: break
        }
        colour = mix(colour, rock, smoothstep(2500, 3000, altitude) * 0.6)

        // Snow lies on flat ground above the snow line and slides off steep rock.
        var snow = smoothstep(snowLine - 150, snowLine + 150, altitude + (noiseMedium - 0.5) * 200)
        snow *= 1 - 0.8 * smoothstep(40, 58, slopeDegrees)
        if land != .water { colour = mix(colour, rgb(240, 244, 250), smoothstep(0.3, 0.6, snow)) }
        // Snow patches stay on the ledges of rock faces well below the snow line.
        let ledgeSnow = rockAmount * ledge * smoothstep(snowLine - 500, snowLine - 150, altitude) * smoothstep(0.35, 0.65, noiseFine)
        colour = mix(colour, rgb(236, 240, 248), land == .water ? 0 : ledgeSnow * 0.85)

        colour *= 0.92 + 0.16 * noiseFine
        var detail = GroundDetail.Kinds()
        if land != .water, land != .glacier {
            // (Nothing shows through snow.)
            let bare = 1 - 0.9 * max(smoothstep(0.3, 0.6, snow), ledgeSnow)
            let rocky = land == .rock ? max(rockAmount, 0.9) : (land == .scree ? rockAmount * 0.4 : rockAmount)
            let stony = max(smoothstep(treeline + 350, treeline + 900, altitude + (noiseMedium - 0.5) * 150), screeSlope * 0.8, land == .scree ? 0.9 : 0)
            detail.rock = rocky * bare
            detail.loose = stony * (1 - rocky) * bare
            detail.grass = (1 - stony) * (1 - rocky) * bare * (land == .urban ? 0.6 + 0.4 * lawn : 1)
        }
        return GroundSample(albedo: colour, snow: snow, rock: rockAmount, detail: detail)
    }
}

extension GroundClassifier {
    /// The bank of a lake: half the ground beside it, half wet gravel (not under snow).
    static func bank(_ ground: GroundSample) -> GroundSample {
        var result = ground
        let share = 0.5 * (1 - smoothstep(0.3, 0.6, ground.snow))
        result.albedo = mix(ground.albedo, rgb(112, 106, 90), share)
        result.detail.loose = max(ground.detail.loose, share)
        result.detail.grass *= 1 - share
        return result
    }
}

public struct GroundBakeSettings: Sendable {
    public var environment: LiveEnvironment
    /// Ground metres per height pixel of this tile.
    public var metersPerPixel: Double
    /// World position of the tile's pixel (0, 0) in web-mercator metres, and the size of one pixel in them: noise runs on
    /// these so that colours continue across tile borders and zoom levels.
    public var noiseOriginX: Double
    public var noiseOriginY: Double
    public var noiseStep: Double
    /// 0 = clear, 1 = fully the haze colour (far rings are hazier: atmospheric perspective).
    public var haze: Float
    /// The haze at a place (metres east, north) where it is not the same all over the tile; replaces `haze`. Asked for on a grid of 16 pixels.
    public var hazeAt: (@Sendable (SIMD2<Double>) -> Float)?
    /// From how far away a place is usually seen (metres), where `hazeAt` is used: in fog it then has at least the fog that things at this distance have.
    public var seenFrom: (@Sendable (SIMD2<Double>) -> Double)?
    /// Height pixels per output pixel (2 gives a texture with half the width).
    public var stride: Int
    /// Pixels between two looks of the walk towards the sun (cast shadows).
    public var shadowStep = 2
    /// Mapped land cover, with the local position (metres east, north) of height pixel (0, 0) and the change per pixel to the
    /// east (x) and to the south (y). Without a map the ground is guessed from altitude and slope.
    public var landCover: LandCoverMap?
    public var pixelOrigin = SIMD2<Double>(0, 0)
    public var pixelEast = SIMD2<Double>(1, 0)
    public var pixelSouth = SIMD2<Double>(0, -1)
    /// Water ends at its outline: pixels that would blur it over the shore show the bank (`GroundBaker.isBank`). For the tiles whose lakes and
    /// rivers have a surface of their own.
    public var sharpShores = false
    /// High ground turns pink with the sun on the horizon (`AlpineGlow`).
    public var alpineGlow = true

    public init(environment: LiveEnvironment, metersPerPixel: Double, noiseOriginX: Double, noiseOriginY: Double, noiseStep: Double,
                haze: Float, stride: Int = 1, landCover: LandCoverMap? = nil, pixelOrigin: SIMD2<Double> = SIMD2(0, 0),
                pixelEast: SIMD2<Double> = SIMD2(1, 0), pixelSouth: SIMD2<Double> = SIMD2(0, -1)) {
        self.environment = environment
        self.metersPerPixel = metersPerPixel
        self.noiseOriginX = noiseOriginX
        self.noiseOriginY = noiseOriginY
        self.noiseStep = noiseStep
        self.haze = haze
        self.stride = max(stride, 1)
        self.landCover = landCover
        self.pixelOrigin = pixelOrigin
        self.pixelEast = pixelEast
        self.pixelSouth = pixelSouth
    }
}

public enum GroundBaker {
    /// The ground colours of a tile with `factor` x `factor` texture pixels per height pixel, for coarse tiles that are seen from close by: the
    /// heights are refined with a smooth curve, steep ground gets some roughness (the coarse heights have lost it), and the rules for the colours
    /// (rock layers, noise, land cover) then run on the finer grid.
    public static func bakeRefined(heights: [Float], size: Int, factor: Int, settings: GroundBakeSettings) -> [UInt8] {
        var none: [UInt8]?
        return bakeRefined(heights: heights, size: size, factor: factor, settings: settings, mask: &none)
    }

    /// `mask`: when it is not `nil`, it becomes the mask for `GroundDetail`, as large as the picture.
    public static func bakeRefined(heights: [Float], size: Int, factor: Int, settings: GroundBakeSettings, mask: inout [UInt8]?) -> [UInt8] {
        guard factor > 1 else { return bake(heights: heights, size: size, settings: settings, mask: &mask) }
        let part = 1 / Double(factor), shift = 0.5 * part - 0.5                 // fine pixel 0 lies this far from height pixel 0
        var s = settings
        s.noiseOriginX += shift * s.noiseStep
        s.noiseOriginY += shift * s.noiseStep
        s.noiseStep *= part
        s.metersPerPixel *= part
        s.pixelEast *= part
        s.pixelSouth *= part
        s.stride = 1
        s.shadowStep = settings.shadowStep * factor
        var fine = refinedHeights(heights, size: size, factor: factor)
        let wide = size * factor, reach = factor
        let smooth = fine, run = Float(2 * reach) * Float(s.metersPerPixel)
        for y in 0..<wide {
            for x in 0..<wide {
                let x0 = max(x - reach, 0), x1 = min(x + reach, wide - 1), y0 = max(y - reach, 0), y1 = min(y + reach, wide - 1)
                let slope = hypot(smooth[y * wide + x1] - smooth[y * wide + x0], smooth[y1 * wide + x] - smooth[y0 * wide + x]) / run
                let steep = min(max((slope - 0.35) / 0.6, 0), 1)
                guard steep > 0 else { continue }
                let wx = s.noiseOriginX + Double(x) * s.noiseStep, wy = s.noiseOriginY + Double(y) * s.noiseStep
                let rough = Float(ValueNoise.fbm(wx / 70, wy / 70, octaves: 3, seed: 53)) - 0.5
                fine[y * wide + x] += rough * steep * roughness
            }
        }
        return bake(heights: fine, size: wide, settings: s, mask: &mask)
    }

    /// Whether a pixel in the water lies so close to the shore that its colour would blur over the land. A water that is too narrow to have a pixel
    /// without land beside it (a pond, a brook) keeps its colour.
    static func isBank(_ place: SIMD2<Double>, east: SIMD2<Double>, south: SIMD2<Double>, _ cover: LandCoverMap) -> Bool {
        func isWater(_ x: Int, _ y: Int) -> Bool {
            let p = place + east * Double(x) + south * Double(y)
            return cover.landClass(east: p.x, north: p.y) == .water
        }
        func isOpen(_ x: Int, _ y: Int) -> Bool { (-1...1).allSatisfy { dy in (-1...1).allSatisfy { dx in isWater(x + dx, y + dy) } } }
        guard !isOpen(0, 0) else { return false }
        return (-2...2).contains { y in (-2...2).contains { x in isOpen(x, y) } }
    }

    /// Metres between the lowest and the highest bumps that refined steep ground gets.
    private static let roughness: Float = 26

    /// Heights with `factor` values per pixel and direction, on a smooth curve through the pixels (Catmull-Rom).
    static func refinedHeights(_ heights: [Float], size: Int, factor: Int) -> [Float] {
        let wide = size * factor
        var weights: [(first: Int, w: SIMD4<Float>)] = []
        for u in 0..<wide {
            let place = (Float(u) + 0.5) / Float(factor) - 0.5, cell = place.rounded(.down), t = place - cell
            let t2 = t * t, t3 = t2 * t
            weights.append((Int(cell) - 1, SIMD4(-0.5 * t3 + t2 - 0.5 * t, 1.5 * t3 - 2.5 * t2 + 1, -1.5 * t3 + 2 * t2 + 0.5 * t, 0.5 * t3 - 0.5 * t2)))
        }
        func clamped(_ i: Int) -> Int { min(max(i, 0), size - 1) }
        var rows = [Float](repeating: 0, count: size * wide)
        for y in 0..<size {
            for u in 0..<wide {
                let (first, w) = weights[u]
                rows[y * wide + u] = w[0] * heights[y * size + clamped(first)] + w[1] * heights[y * size + clamped(first + 1)]
                    + w[2] * heights[y * size + clamped(first + 2)] + w[3] * heights[y * size + clamped(first + 3)]
            }
        }
        var out = [Float](repeating: 0, count: wide * wide)
        for v in 0..<wide {
            let (first, w) = weights[v]
            let a = clamped(first) * wide, b = clamped(first + 1) * wide, c = clamped(first + 2) * wide, d = clamped(first + 3) * wide
            for u in 0..<wide { out[v * wide + u] = w[0] * rows[a + u] + w[1] * rows[b + u] + w[2] * rows[c + u] + w[3] * rows[d + u] }
        }
        return out
    }

    /// The ground colours of a tile, lit by the sun (relief shading and cast shadows are baked in), as RGBA bytes,
    /// `size / stride` pixels wide. Row 0 is the northern edge.
    public static func bake(heights: [Float], size: Int, settings s: GroundBakeSettings) -> [UInt8] {
        var none: [UInt8]?
        return bake(heights: heights, size: size, settings: s, mask: &none)
    }

    public static func bake(heights: [Float], size: Int, settings s: GroundBakeSettings, mask: inout [UInt8]?) -> [UInt8] {
        precondition(heights.count == size * size)
        let out = max(size / s.stride, 1)
        var pixels = [UInt8](repeating: 255, count: out * out * 4)
        if mask != nil { mask = pixels }
        let env = s.environment
        let mpp = Float(s.metersPerPixel)
        let az = Float(env.sunAzimuth * .pi / 180), el = Float(env.sunElevation * .pi / 180)
        let sunDirection = SIMD3<Float>(sin(az) * cos(el), cos(az) * cos(el), sin(el))     // east, north, up
        let tanElevation = tan(max(el, 0.02))
        let sunUp = env.sunElevation > 1 && env.sky.sunVisibility > 0.3
        let sunColour = SunLight.color(elevation: env.sunElevation) * SunLight.strength(elevation: env.sunElevation) * env.sky.sunVisibility
        let ambient = SunLight.ambient(elevation: env.sunElevation) * (1 + 0.25 * (1 - env.sky.sunVisibility))
        let ambientTint = SIMD3<Float>(0.84, 0.92, 1.0)
        let shadeFloor = SunLight.shadeFloor(elevation: env.sunElevation)
        // (Its light comes in flat, also when the sun is just below the horizon.)
        let glows = s.alpineGlow && AlpineGlow.amount(altitude: 9000, sunElevation: env.sunElevation, sky: env.sky) > 0
        let flatSun = simd_normalize(SIMD3<Float>(sin(az), cos(az), max(tan(el), 0.03)))
        let hazeColour = SkyBaker.horizonColor(sunElevation: env.sunElevation, sky: env.sky)
        let evenHaze = env.sky.haze(base: s.haze)
        let hazeCells = 16, hazeStep = max(size / hazeCells, 1)
        let hazeGrid: [Float] = s.hazeAt.map { hazeAt in
            (0...hazeCells).flatMap { row in (0...hazeCells).map { column in
                let place = s.pixelOrigin + s.pixelEast * Double(column * hazeStep) + s.pixelSouth * Double(row * hazeStep)
                return max(env.sky.haze(base: hazeAt(place)), s.seenFrom.map { env.sky.objectHaze(distance: $0(place)) } ?? 0)
            } }
        } ?? []
        func hazeAmount(_ i: Int, _ j: Int) -> Float {
            guard !hazeGrid.isEmpty else { return evenHaze }
            let x = min(i / hazeStep, hazeCells - 1), y = min(j / hazeStep, hazeCells - 1)
            let tx = Float(i - x * hazeStep) / Float(hazeStep), ty = Float(j - y * hazeStep) / Float(hazeStep)
            let a = y * (hazeCells + 1) + x, b = a + hazeCells + 1
            return (hazeGrid[a] * (1 - tx) + hazeGrid[a + 1] * tx) * (1 - ty) + (hazeGrid[b] * (1 - tx) + hazeGrid[b + 1] * tx) * ty
        }
        let dEast = sin(az), dSouth = -cos(az)         // the way to the sun in pixel steps (x east, y south)

        func h(_ i: Int, _ j: Int) -> Float { heights[min(max(j, 0), size - 1) * size + min(max(i, 0), size - 1)] }

        // Not finer than the pixels: a 9 m noise looked at every 9.55 m (zoom 14) beats with them and gives rock a woven pattern.
        let fineScale = max(9, s.noiseStep * Double(s.stride))
        for oy in 0..<out {
            let j = oy * s.stride
            for ox in 0..<out {
                let i = ox * s.stride
                let here = h(i, j)
                let step = s.stride
                // At the border of the tile the neighbour is missing on one side: the slope over the pixels that are there (dividing by the
                // full span halved it, and every tile had an edge in another brightness).
                let i0 = max(i - step, 0), i1 = min(i + step, size - 1), j0 = max(j - step, 0), j1 = min(j + step, size - 1)
                let gradientEast = (h(i1, j) - h(i0, j)) / (Float(max(i1 - i0, 1)) * mpp)
                let gradientSouth = (h(i, j1) - h(i, j0)) / (Float(max(j1 - j0, 1)) * mpp)
                let slope = atan(hypot(gradientEast, gradientSouth)) * 180 / .pi
                let normal = simd_normalize(SIMD3<Float>(-gradientEast, gradientSouth, 1))       // east, north, up

                let wx = s.noiseOriginX + Double(i) * s.noiseStep, wy = s.noiseOriginY + Double(j) * s.noiseStep
                let large = Float(ValueNoise.fbm(wx / 900, wy / 900, octaves: 2, seed: 11))
                let medium = Float(ValueNoise.fbm(wx / 120, wy / 120, octaves: 2, seed: 23))
                let fine = Float(ValueNoise.noise(wx / fineScale, wy / fineScale, seed: 37))
                var land = LandClass.unknown, lawn: Float = 0, isBank = false
                if let cover = s.landCover {
                    // The middle of the pixel, where its colour is drawn (pixel 0 begins at `pixelOrigin`).
                    let place = s.pixelOrigin + s.pixelEast * (Double(i) + Double(s.stride) / 2) + s.pixelSouth * (Double(j) + Double(s.stride) / 2)
                    land = cover.landClass(east: place.x, north: place.y)
                    if land == .urban { lawn = GroundClassifier.lawn(east: place.x, north: place.y) }
                    if land == .water, s.sharpShores, Self.isBank(place, east: s.pixelEast * Double(s.stride), south: s.pixelSouth * Double(s.stride), cover) {
                        (land, isBank) = (.meadow, true)
                    }
                }
                var ground = GroundClassifier.sample(altitude: here, slopeDegrees: slope, noiseLarge: large, noiseMedium: medium,
                                                     noiseFine: fine, season: env.season, latitude: env.latitude, land: land, lawn: lawn)
                if isBank { ground = GroundClassifier.bank(ground) }

                var direct = max(simd_dot(normal, sunDirection), 0)
                let glow = glows ? AlpineGlow.amount(altitude: here, sunElevation: env.sunElevation, sky: env.sky) * smoothstep(0.02, 0.55, simd_dot(normal, flatSun)) : 0
                var open: Float = 1
                if (sunUp && direct > 0) || glow > 0 {
                    // Cast shadow: walk towards the sun over the height grid.
                    var distance: Float = 0
                    var k = 1
                    while k <= 40 {
                        let pixels = Float(k) * Float(s.shadowStep * s.stride)
                        let x = Float(i) + dEast * pixels, y = Float(j) + dSouth * pixels
                        if x < 0 || y < 0 || x > Float(size - 1) || y > Float(size - 1) { break }
                        distance = pixels * mpp
                        if h(Int(x), Int(y)) > here + distance * tanElevation + 1 { direct *= 0.25; open = 0.15; break }
                        k += 1
                    }
                }
                var light = ambientTint * ambient + sunColour * (direct * 0.85)
                if glow > 0 { light = mix(light, ambientTint * ambient * 0.8 + AlpineGlow.colour, glow * open * 0.75) }
                light = simd_min(light, SIMD3<Float>(repeating: 1.25))
                var colour = SunLight.lifted(ground.albedo * light, floor: shadeFloor)
                colour = mix(colour, hazeColour, hazeAmount(i, j))
                let base = (oy * out + ox) * 4
                let rgba = bytes(colour)
                pixels[base] = rgba[0]; pixels[base + 1] = rgba[1]; pixels[base + 2] = rgba[2]
                if mask != nil {
                    let detail = GroundDetail.maskPixel(ground.detail, normal: normal, clear: 1 - hazeAmount(i, j))
                    mask?[base] = detail.0; mask?[base + 1] = detail.1; mask?[base + 2] = detail.2
                    // How much light of the sun there is, against level ground: what a shadow can take away (`ShadowRules`).
                    mask?[base + 3] = UInt8(min(direct / max(sunDirection.z, 0.05), 1) * 255)
                }
            }
        }
        return pixels
    }
}

public enum SkyBaker {
    private struct Key { let elevation: Double; let zenith: SIMD3<Float>; let horizon: SIMD3<Float> }

    // Sky colours by the elevation of the sun.
    private static let keys: [Key] = [
        Key(elevation: -14, zenith: rgb(4, 6, 18), horizon: rgb(14, 20, 45)),
        Key(elevation: -4, zenith: rgb(30, 40, 85), horizon: rgb(120, 84, 120)),
        Key(elevation: 3, zenith: rgb(70, 100, 175), horizon: rgb(255, 170, 110)),
        Key(elevation: 15, zenith: rgb(80, 124, 200), horizon: rgb(255, 205, 150)),
        Key(elevation: 40, zenith: rgb(62, 118, 206), horizon: rgb(178, 208, 236))
    ]

    static func colours(sunElevation e: Double, sky: SkyConditions) -> (zenith: SIMD3<Float>, horizon: SIMD3<Float>) {
        var result: (zenith: SIMD3<Float>, horizon: SIMD3<Float>)
        if e <= keys[0].elevation {
            result = (keys[0].zenith, keys[0].horizon)
        } else if let last = keys.last, e >= last.elevation {
            result = (last.zenith, last.horizon)
        } else {
            result = (keys[0].zenith, keys[0].horizon)
            for (a, b) in zip(keys, keys.dropFirst()) where e <= b.elevation {
                let t = Float((e - a.elevation) / (b.elevation - a.elevation))
                result = (mix(a.zenith, b.zenith, t), mix(a.horizon, b.horizon, t))
                break
            }
        }
        // Cloud and fog turn the sky grey (a little cool) and make the zenith as light as the horizon.
        let grey = sky.greyness
        if grey > 0 {
            let horizonLight = (result.horizon.x + result.horizon.y + result.horizon.z) / 3
            let zenithLight = (result.zenith.x + result.zenith.y + result.zenith.z) / 3
            let horizonGrey = SIMD3<Float>(horizonLight * 0.97, horizonLight, horizonLight * 1.04)
            let zenithLevel = zenithLight * 0.4 + horizonLight * 0.6
            let zenithGrey = SIMD3<Float>(zenithLevel * 0.96, zenithLevel, zenithLevel * 1.05)
            result.horizon = mix(result.horizon, horizonGrey, grey)
            result.zenith = mix(mix(result.zenith, zenithGrey, grey), result.horizon, Float(sky.fog) * 0.8)
        }
        return result
    }

    /// The colour of the sky at the horizon (also the haze colour of far terrain).
    public static func horizonColor(sunElevation: Double, sky: SkyConditions = SkyConditions(cloudCover: 0, fog: 0)) -> SIMD3<Float> {
        colours(sunElevation: sunElevation, sky: sky).horizon
    }

    /// How much cloud there is in a direction (0 = blue sky, 1 = solid; see `CloudDetail`). The layer is a flat plane overhead, so clouds shrink towards
    /// the horizon like in a photo.
    public static func cloudDensity(direction: SIMD3<Float>, cover: Double) -> Float {
        guard cover > 0.001, direction.y > 0.01 else { return 0 }
        let limit = CloudDetail.limit(cover: cover)
        return smoothstep(limit, limit + CloudDetail.edge, CloudDetail.value(CloudDetail.layer(direction)))
    }

    /// An equirectangular sky: x = azimuth 0 ... 360 degrees from north, row 0 = straight up, the last row = 10 degrees
    /// below the horizon (the same mapping as `SkyDomeMesh`). Gradient, glow and disc of the sun, then the clouds on top
    /// (so a cloud in front of the sun hides it).
    public static func bake(width: Int, height: Int, environment env: LiveEnvironment, layer: SkyLayer = .all) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let sky = env.sky
        let (zenith, horizon) = colours(sunElevation: env.sunElevation, sky: sky)
        let sunAz = Float(env.sunAzimuth * .pi / 180), sunEl = Float(env.sunElevation * .pi / 180)
        let sun = SIMD3<Float>(sin(sunAz) * cos(sunEl), sin(sunEl), -cos(sunAz) * cos(sunEl))
        let glowColour = SunLight.color(elevation: env.sunElevation)
        let sunStrength = SunLight.strength(elevation: env.sunElevation + 6)
        let greyAmount: Float = env.season == .winter ? 0.12 : 0
        let fogDimming = 1 - 0.7 * Float(sky.fog)
        // (The glow of a high sun is small: the wide one of the evening made the whole southern sky white at midday.)
        let wide = 1 - 0.8 * smoothstep(10, 32, Float(env.sunElevation))

        let clouds = sky.cloudCover > 0.001 ? CloudLook(environment: env) : nil
        let high = layer == .clouds ? 0 : HighClouds.share(sky), highColour = clouds.map { mix($0.lit, zenith, 0.12) } ?? .zero
        let moonShare = layer == .clouds ? 0 : NightSky.moon(sunElevation: env.sunElevation) * (1 - sky.greyness), moon = NightSky.moonDirection(sunAzimuth: env.sunAzimuth)
        let starShare = layer == .clouds ? 0 : NightSky.stars(sunElevation: env.sunElevation) * (1 - sky.greyness)
        for row in 0..<height {
            let elevation = 90 - 100 * Double(row) / Double(max(height - 1, 1))
            let e = Float(elevation * .pi / 180)
            let up = Float(max(elevation, 0) / 90)
            var base = mix(horizon, zenith, pow(up, 0.55))
            if elevation < 0 { base = horizon * 0.6 }
            for column in 0..<width {
                let a = Float(column) / Float(max(width - 1, 1)) * 2 * .pi
                let direction = SIMD3<Float>(sin(a) * cos(e), sin(e), -cos(a) * cos(e))
                let angle = acos(min(max(simd_dot(direction, sun), -1), 1))
                var colour = base
                if high > 0 { colour = mix(colour, highColour, HighClouds.alpha(direction) * high) }
                if moonShare > 0 { colour += NightSky.moonShine(angle: acos(min(max(simd_dot(direction, moon), -1), 1))) * moonShare }
                if starShare > 0, direction.y > 0 { colour += MilkyWay.glow(direction, share: starShare) }
                if env.sunElevation > -6 {
                    let glow = (0.55 * exp(-pow(angle / 0.45, 2)) + 0.25 * exp(-pow(angle / 1.1, 2))) * wide * fogDimming
                    colour += glowColour * glow * SunLight.strength(elevation: env.sunElevation + 6)
                    if env.sunElevation > 0 {
                        // The disc (about 1.3 degrees) with a soft edge and a small bloom; fog softens it.
                        let disc = smoothstep(0.024, 0.016, angle) * (1 - 0.6 * Float(sky.fog))
                        let bloom = 0.45 * exp(-pow(angle / 0.06, 2)) * fogDimming
                        let discColour = mix(SIMD3<Float>(repeating: 1), glowColour * 1.15, 0.3)
                        let around = colour + glowColour * bloom * sunStrength
                        colour = mix(around, simd_max(around, discColour), disc)          // never darker than the glow around it
                    }
                }
                // The colours of the layers are clamped before they are mixed, so that the base and the cloud layer (each stored in bytes) add
                // up to the whole sky.
                colour = simd_clamp(colour, SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1))
                if greyAmount > 0 {
                    let grey = (colour.x + colour.y + colour.z) / 3
                    colour = mix(colour, SIMD3<Float>(repeating: grey), greyAmount)
                }
                var alpha: Float = layer == .clouds ? 0 : 1
                if layer != .base, let cloud = clouds?.cloud(direction) {
                    if layer == .clouds { colour = cloud.colour; alpha = cloud.alpha } else { colour = mix(colour, cloud.colour, cloud.alpha) }
                }
                let index = (row * width + column) * 4
                let rgba = bytes(colour)
                pixels[index] = rgba[0]; pixels[index + 1] = rgba[1]; pixels[index + 2] = rgba[2]
                if layer == .clouds { pixels[index + 3] = UInt8(min(max(alpha, 0), 1) * 255) }
            }
        }
        return pixels
    }
}

/// Which part of the sky a bake draws: everything, the sky and sun without clouds, or only the clouds (alpha = how much cloud).
public enum SkyLayer: Sendable { case all, base, clouds }

/// What the ride's own way is made of. The other streets of the map know only the first two.
public enum RoadSurface: String, CaseIterable, Sendable, Identifiable {
    case asphalt, gravel
    /// Paths and tracks: an asphalt or paved path without lines, a firm path of fine gravel, a forest or field track with a grass strip between
    /// the wheel ruts, an earth path, a path on needles, leaves and roots, a stony mountain path, and planks; a track over a meadow with
    /// two faint ruts, sand and mud.
    case pavedPath, gravelPath, track, trail, forestTrail, rocky, boardwalk, meadow, sand, mud
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .asphalt: return "Asphalt road"
        case .gravel: return "Gravel road"
        case .pavedPath: return "Paved path"
        case .gravelPath: return "Gravel path"
        case .track: return "Farm or forest track"
        case .trail: return "Earth trail"
        case .forestTrail: return "Forest trail"
        case .rocky: return "Rocky trail"
        case .boardwalk: return "Boardwalk"
        case .meadow: return "Grass track"
        case .sand: return "Sand"
        case .mud: return "Mud"
        }
    }
    public var isPath: Bool { self != .asphalt && self != .gravel }
    /// Its edge is ragged: the texture is transparent there, and the ribbon's sides run down to the ground (`RoadMesh`).
    public var isNatural: Bool { isPath && self != .pavedPath && self != .boardwalk }
    /// Usual width in metres (a mapped width of a path goes first).
    public var width: Float {
        switch self {
        case .asphalt: return 6
        case .gravel: return 4.5
        case .track, .meadow: return 3
        case .pavedPath: return 2.5
        case .gravelPath: return 2
        case .trail, .forestTrail, .rocky, .sand, .mud: return 1.4
        case .boardwalk: return 1.6
        }
    }
    /// Length of the texture along the road in metres.
    public static let textureLength: Float = 12
}

public enum RoadTextureBaker {
    /// A road texture: x across the road (left to right), rows along it (one texture length). Asphalt has edge lines and a
    /// dashed centre line; gravel has wheel ruts and edges that fade into the verge. Natural paths have ragged, transparent edges (alpha).
    /// `snowy`: trodden snow lies on a path or a gravel road; `season`: the colour of the grass, orange leaves on the forest floor in autumn; `wet`: rain has
    /// darkened the hollows of an earth path (the puddles are a mesh, `PuddleMesh`).
    public static func bake(surface: RoadSurface, width: Int = 128, height: Int = 256, snowy: Bool = false, season: LiveSeason = .summer,
                            wet: Bool = false) -> [UInt8] {
        let autumn = season == .autumn, meadow = GroundClassifier.meadowColours(season)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        // Noise that repeats after one texture length (`cells` along it), so that no seam shows every 12 m.
        func periodic(_ x: Double, _ v: Float, cells: Int, seed: UInt64) -> Float {
            let y = Double(v) * Double(cells)
            let share = smoothstep(0.85, 1, Double(v))
            return Float(ValueNoise.noise(x, y, seed: seed) * (1 - share) + ValueNoise.noise(x, y - Double(cells), seed: seed) * share)
        }
        /// The flat stone at a place: a grid of 4 x 32 jittered cells; the distance to its edge (in cells) and a value of its own (0 ... 1).
        func slab(_ u: Float, _ v: Float) -> (edge: Float, tone: Float) {
            let p = SIMD2<Float>(u * 4, v * 32)
            let cell = SIMD2(p.x.rounded(.down), p.y.rounded(.down))
            var nearest = Float.infinity, second = Float.infinity, tone: Float = 0
            for dx in -1...1 {
                for dy in -1...1 {
                    let x = Int(cell.x) + dx, y = Int(cell.y) + dy
                    var random = DeterministicRandom(seed: DeterministicRandom.seed(x, (y + 32) % 32, 49))
                    let corner = SIMD2(Float(x) + 0.15 + 0.7 * Float(random.unit()), Float(y) + 0.15 + 0.7 * Float(random.unit()))
                    let distance = simd_length(p - corner)
                    if distance < nearest { second = nearest; nearest = distance; tone = Float(random.unit()) } else { second = min(second, distance) }
                }
            }
            return (second - nearest, tone)
        }
        // (The noise of a road was made for 128 x 256 pixels; a finer picture shows the same.)
        let across = 128 / Double(width), along = 256 / Double(height)
        for row in 0..<height {
            let v = Float(row) / Float(height)
            // How far the ragged edge reaches in on each side (0 ... 1 across).
            var edges: (left: Float, right: Float) = (0, 0)
            if surface.isNatural {
                edges.left = 0.03 + 0.12 * periodic(3.5, v, cells: 14, seed: 31) + 0.05 * periodic(8.5, v, cells: 50, seed: 32)
                edges.right = 0.03 + 0.12 * periodic(13.5, v, cells: 14, seed: 33) + 0.05 * periodic(18.5, v, cells: 50, seed: 34)
            }
            for column in 0..<width {
                let u = Float(column) / Float(width - 1)
                // On paths the grain has the same size (6 cm) in both directions, whatever their width.
                let grain = surface.isPath
                    ? Float(ValueNoise.fbm(Double(u * surface.width) / 0.06, Double(v * RoadSurface.textureLength) / 0.06, octaves: 2, seed: 5))
                    : Float(ValueNoise.noise(Double(column) * across * 0.9, Double(row) * along * 0.9, seed: 5))
                let fine = Float(ValueNoise.noise(Double(column) * across * 0.15, Double(row) * along * 0.15, seed: 9))
                /// Blotches of about `size` texture widths.
                func patch(_ across: Double, _ along: Int, _ seed: UInt64) -> Float { periodic(Double(u) * across, v, cells: along, seed: seed) }
                /// Where a wheel or a foot has pressed the ground: 0 ... 1 around `centre`.
                func worn(_ centre: Float, _ half: Float) -> Float { smoothstep(half, half * 0.35, abs(u - centre)) }
                var colour: SIMD3<Float>
                switch surface {
                case .asphalt:
                    colour = rgb(64, 66, 70) * (0.88 + 0.24 * grain) * (0.94 + 0.12 * fine)
                    // Slightly lighter worn lanes, darker patches.
                    colour *= 1 - 0.07 * smoothstep(0.1, 0.0, abs(u - 0.5) - 0.38)
                    // (The rim of a line is one pixel soft.)
                    let soft = 0.5 / Float(width)
                    let edge = smoothstep(0.0125 + soft, 0.0125 - soft, abs(min(u, 1 - u) - 0.0625))
                    let dash = v < 0.34 ? smoothstep(0.012 + soft, 0.012 - soft, abs(u - 0.5)) : 0
                    colour = mix(colour, rgb(232, 232, 226) * (0.92 + 0.08 * grain), max(edge, dash))
                case .gravel:
                    colour = rgb(178, 158, 128) * (0.84 + 0.3 * grain) * (0.93 + 0.14 * fine)
                    let rut = max(smoothstep(0.07, 0.0, abs(u - 0.3)), smoothstep(0.07, 0.0, abs(u - 0.7)))
                    colour *= 1 - 0.18 * rut
                    let verge = smoothstep(0.12, 0.0, min(u, 1 - u))
                    colour = mix(colour, season == .summer ? rgb(104, 128, 70) : meadow.dark * 0.9, verge * 0.85)
                case .pavedPath:
                    colour = rgb(92, 93, 95) * (0.9 + 0.2 * grain) * (0.9 + 0.2 * patch(3, 7, 41))
                    colour = mix(colour, rgb(120, 112, 92), smoothstep(0.08, 0.0, min(u, 1 - u)) * 0.6)      // grit at the edge
                case .gravelPath:
                    colour = mix(rgb(166, 146, 116), rgb(196, 178, 148), grain) * (0.88 + 0.2 * patch(4, 12, 42))
                    colour *= 1 + 0.08 * worn(0.5, 0.32)
                case .track:
                    // Two bare ruts, grass between them and at the sides.
                    let bare = mix(rgb(134, 112, 84), rgb(172, 150, 118), grain) * (0.86 + 0.24 * patch(4, 12, 43))
                    let grass = mix(meadow.dark, meadow.light, grain) * 0.9
                    let rut = max(worn(0.27, 0.2 + 0.05 * patch(1, 20, 44)), worn(0.73, 0.2 + 0.05 * patch(1.7, 20, 45)))
                    colour = mix(grass, bare, smoothstep(0.25, 0.7, rut + 0.35 * (grain - 0.5)))
                case .meadow:
                    // Grass all over, pressed down and paler where wheels go, with some bare earth in the ruts.
                    colour = mix(meadow.dark, meadow.light, 0.25 + 0.5 * grain + 0.25 * patch(4, 14, 54)) * (0.72 + 0.2 * patch(9, 50, 55))
                    // (Darker towards the edges, where the meadow beside it often lies in less light.)
                    colour *= 0.72 + 0.28 * smoothstep(0.02, 0.28, min(u, 1 - u))
                    let rut = max(worn(0.27, 0.15 + 0.04 * patch(1, 20, 44)), worn(0.73, 0.15 + 0.04 * patch(1.7, 20, 45)))
                    colour = mix(colour, mix(colour, rgb(160, 150, 98), 0.4), rut)
                    let bare = mix(rgb(118, 92, 64), rgb(152, 124, 90), grain)
                    colour = mix(colour, bare, rut * smoothstep(0.5, 0.72, patch(9, 7, 56) + 0.25 * (grain - 0.5)) * 0.85)
                case .sand:
                    // Pale, with footmarks: soft hollows, darker on one side.
                    colour = mix(rgb(206, 184, 140), rgb(232, 214, 172), grain) * (0.92 + 0.14 * patch(3, 10, 57))
                    let step = patch(5, 40, 58) - periodic(Double(u) * 5, (v + 0.006).truncatingRemainder(dividingBy: 1), cells: 40, seed: 58)
                    colour *= 1 + min(max(step * 1.6, -0.16), 0.12)
                case .mud:
                    // Dark and smooth, churned into ridges along the way, wet in the hollows.
                    let ridge = patch(7, 20, 59)
                    colour = mix(rgb(64, 48, 34), rgb(112, 88, 62), smoothstep(0.15, 0.85, ridge)) * (0.88 + 0.24 * grain)
                    colour = mix(colour, rgb(104, 96, 88), smoothstep(0.34, 0.1, ridge) * 0.5)
                case .trail:
                    colour = mix(rgb(112, 84, 58), rgb(152, 120, 86), grain) * (0.84 + 0.3 * patch(3, 16, 46))
                    colour *= 1 - 0.1 * worn(0.5, 0.25)                                                   // the hollow in the middle
                case .forestTrail:
                    // Needles and leaves on dark earth.
                    colour = mix(rgb(78, 58, 42), rgb(116, 84, 56), grain) * (0.82 + 0.34 * patch(4, 18, 47))
                    let litter = Float(ValueNoise.noise(Double(u * surface.width) / 0.09, Double(v * RoadSurface.textureLength) / 0.09, seed: 48))
                    colour = mix(colour, autumn ? rgb(206, 126, 44) : rgb(146, 100, 58), smoothstep(0.62, 0.78, litter) * (autumn ? 0.9 : 0.6))
                case .rocky:
                    // Flat stones with dark joints in trodden earth.
                    colour = mix(rgb(120, 106, 90), rgb(148, 134, 116), grain)
                    let stone = slab(u, v)
                    if stone.tone > 0.3 {                                                                   // (the others are bare earth)
                        colour = mix(colour * 0.62, rgb(158, 154, 148) * (0.72 + 0.4 * stone.tone) * (0.92 + 0.16 * grain), smoothstep(0.06, 0.16, stone.edge))
                    }
                case .boardwalk:
                    // Planks across, 20 cm each, with dark gaps.
                    let plank = v * 60
                    let tone = Float(ValueNoise.noise(Double(plank.rounded(.down)) * 7.3, 0.5, seed: 51))
                    colour = mix(rgb(134, 106, 76), rgb(170, 142, 108), tone) * (0.92 + 0.12 * Float(ValueNoise.noise(Double(u) * 6, Double(plank.rounded(.down)) * 3.1, seed: 52)))
                    if plank - plank.rounded(.down) < 0.16 { colour *= 0.45 }
                }
                if wet, !snowy {
                    // The hollows hold the water longest.
                    let hollow: Float = switch surface {
                    case .trail, .forestTrail, .mud: 0.35 + 0.65 * worn(0.5, 0.42)
                    case .track, .meadow: max(worn(0.27, 0.18), worn(0.73, 0.18))
                    case .sand: 1
                    default: 0
                    }
                    colour *= 1 - 0.3 * hollow * (0.55 + 0.45 * smoothstep(0.1, 0.9, patch(3, 9, 60)))
                }
                if snowy, surface != .asphalt {
                    // Trodden snow; the ground shows through where feet and wheels go.
                    let tracks: Float = switch surface {
                    case .track, .meadow: max(worn(0.27, 0.16), worn(0.73, 0.16))
                    case .gravel: max(worn(0.3, 0.13), worn(0.7, 0.13))
                    default: worn(0.5, 0.3)
                    }
                    let snow = rgb(226, 232, 240) * (0.93 + 0.07 * grain)
                    colour = mix(snow, colour, min(tracks * (0.15 + 0.5 * smoothstep(0.45, 0.7, patch(5, 44, 53))), 0.6))
                }
                let index = (row * width + column) * 4
                let rgba = bytes(colour)
                pixels[index] = rgba[0]; pixels[index + 1] = rgba[1]; pixels[index + 2] = rgba[2]
                if surface.isNatural {
                    let inside = min(u - edges.left, 1 - edges.right - u)
                    pixels[index + 3] = UInt8(255 * smoothstep(-0.02, 0.02, inside))
                }
            }
        }
        return pixels
    }
}

/// The colours of plants and details: one row of colours; meshes point into it with a texture coordinate, so all
/// of them share one material.
public enum ObjectPalette {
    public static let count = 72
    public enum Index {
        public static let trunk = 0, coniferDark = 1, coniferMid = 2, coniferLight = 3, tuft = 4, tuftLight = 5
        public static let rock = 6, rockDark = 7, flowerYellow = 8, flowerPink = 9, flowerWhite = 10
        public static let rail = 11, post = 12, larch = 13, snow = 14, bare = 15
        public static let leaf = 16, leafLight = 17, birch = 18, skin = 19, jersey = 20, shorts = 21, helmet = 22
        public static let tyre = 23, frame = 24, metal = 25, bush = 26, postRed = 27, postWhite = 28, water = 29
        public static let wallWhite = 30, wallWood = 31, wallStone = 32, roofRed = 33, roofGrey = 34, roofBrown = 35, window = 36
        /// Streets, paths and railways from the map.
        public static let asphalt = 37, footpath = 38, gravelRoad = 39, ballast = 40, platform = 41
        /// More wall and roof colours, for what the map says about a building.
        public static let wallYellow = 42, wallBrick = 43, wallConcrete = 44, wallBeige = 45, wallPink = 46, wallGlass = 47
        public static let roofDark = 48, roofGreen = 49, roofOrange = 50
        /// Building details: window frames, light trim (sills, floor bands, cornices), stone plinth, shutters, wooden balcony.
        public static let frameWhite = 51, trimLight = 52, plinth = 53, shutterGreen = 54, shutterBrown = 55, shutterRed = 56, balconyWood = 57
        /// Curtains behind some windows (a lighter colour than the dark glass).
        public static let curtain = 58
        /// More flower colours for the meadows.
        public static let flowerBlue = 59, flowerRed = 60
        /// Water on the way (the scene puts the colour of the sky there, `shadedRGBA(puddle:)`) and the wet earth around it.
        public static let puddle = 61, wetEarth = 62
        /// Windows with light behind them after sunset (by day like `window`), and the glass of street lamps (by day like `postWhite`).
        public static let windowLit = 63, lampGlass = 64
        /// The reflector of a marker post: like `postRed` by day, bright in the light of the bike by night.
        public static let reflector = 65
        /// The inside of a tunnel: no snow, neither in winter nor while it snows.
        public static let tunnelRoof = 66, tunnelWall = 67
        /// Trees in blossom in spring (`Blossom`): white ones and pink ones, two tones each.
        public static let blossomWhite = 68, blossomCream = 69, blossomPink = 70, blossomRose = 71
    }

    public static func uv(_ index: Int) -> SIMD2<Float> { SIMD2((Float(index) + 0.5) / Float(count), 0.5) }

    public static func colors(season: LiveSeason) -> [SIMD3<Float>] {
        var c: [SIMD3<Float>] = [
            rgb(96, 68, 46), rgb(30, 94, 46), rgb(48, 128, 58), rgb(84, 162, 80), rgb(84, 142, 58), rgb(120, 170, 70),
            rgb(138, 132, 124), rgb(98, 94, 92), rgb(246, 214, 60), rgb(232, 120, 170), rgb(245, 245, 240),
            rgb(170, 172, 176), rgb(80, 80, 84), rgb(86, 140, 62), rgb(245, 248, 252), rgb(110, 100, 92),
            rgb(84, 152, 54), rgb(134, 192, 72), rgb(226, 222, 210), rgb(226, 172, 132), rgb(232, 84, 40), rgb(38, 40, 48),
            rgb(240, 240, 244), rgb(28, 28, 30), rgb(30, 92, 196), rgb(165, 168, 174), rgb(58, 104, 50), rgb(205, 40, 40),
            rgb(236, 236, 232), rgb(52, 112, 164),
            rgb(236, 230, 214), rgb(150, 108, 72), rgb(180, 174, 164), rgb(176, 72, 54), rgb(92, 96, 104), rgb(116, 78, 58), rgb(48, 66, 90),
            rgb(66, 68, 74), rgb(186, 180, 168), rgb(156, 142, 118), rgb(112, 106, 100), rgb(176, 176, 172),
            rgb(236, 214, 150), rgb(172, 92, 72), rgb(176, 176, 174), rgb(222, 200, 170), rgb(222, 170, 160), rgb(150, 176, 196),
            rgb(58, 60, 66), rgb(84, 124, 104), rgb(200, 110, 60),
            rgb(238, 234, 224), rgb(214, 208, 194), rgb(128, 122, 114), rgb(62, 108, 70), rgb(112, 74, 50), rgb(150, 56, 46), rgb(140, 100, 66),
            rgb(206, 190, 158),
            rgb(96, 128, 214), rgb(214, 62, 56),
            rgb(150, 160, 170), rgb(62, 50, 38),
            rgb(48, 66, 90), rgb(236, 236, 232), rgb(205, 40, 40),
            rgb(66, 68, 74), rgb(98, 94, 92),
            rgb(252, 244, 240), rgb(240, 222, 218), rgb(246, 192, 210), rgb(230, 158, 186)
        ]
        switch season {
        case .spring: c[Index.tuft] = rgb(110, 170, 70); c[Index.tuftLight] = rgb(150, 195, 90); c[Index.larch] = rgb(150, 200, 80)
            c[Index.leaf] = rgb(130, 190, 80); c[Index.leafLight] = rgb(175, 215, 110); c[Index.bush] = rgb(90, 150, 65)
        case .summer: break
        case .autumn: c[Index.tuft] = rgb(150, 130, 60); c[Index.tuftLight] = rgb(180, 150, 70); c[Index.larch] = rgb(214, 140, 40)
            c[Index.leaf] = rgb(196, 118, 38); c[Index.leafLight] = rgb(228, 170, 52); c[Index.bush] = rgb(140, 105, 50)
        case .winter: for roof in [Index.roofRed, Index.roofGrey, Index.roofBrown, Index.roofDark, Index.roofGreen, Index.roofOrange] { c[roof] = rgb(232, 236, 242) }
            c[Index.water] = rgb(200, 218, 232); c[Index.tuft] = rgb(150, 138, 108); c[Index.tuftLight] = rgb(175, 165, 135); c[Index.larch] = rgb(140, 120, 100)
            c[Index.leaf] = rgb(110, 100, 92); c[Index.leafLight] = rgb(120, 110, 100); c[Index.bush] = rgb(120, 108, 96)
        }
        return c
    }

    static let windowLight = rgb(255, 204, 122), lampLight = rgb(255, 240, 205), reflectorLight = rgb(255, 150, 92)

    /// `count` x 1 pixels, RGBA.
    public static func rgba(season: LiveSeason) -> [UInt8] { colors(season: season).flatMap { bytes($0) } }

    /// Brightness of the rows of the shaded colour table. The cyclist and the runner are not lit by the scene (lit, their colours turned
    /// pale in the sun); the shading comes from the table instead: a surface looks at a row by the direction it faces. Plants, rocks and houses
    /// use row 0, the full colour.
    public static let shadeBrightness: [Float] = [1.0, 0.86, 0.72, 0.58]
    public static var shadeRows: Int { shadeBrightness.count }
    private static let shadeLight = simd_normalize(SIMD3<Float>(-0.35, 0.85, 0.40))

    /// The texture coordinate (v) for a smooth surface with this normal (the table is sampled between its
    /// rows, so the brightness runs smoothly over a rounded body instead of in four steps). Row centres lie at (row + 0.5) / `shadeRows`.
    public static func shadeCoordinate(normal: SIMD3<Float>) -> Float {
        let length = simd_length(normal)
        guard length > 1e-6 else { return 0.5 / Float(shadeRows) }
        let h = simd_dot(normal / length, shadeLight) * 0.5 + 0.5
        let row = min(max(1 - h, 0), 1) * Float(shadeRows - 1)
        return (row + 0.5) / Float(shadeRows)
    }

    /// The first row of a colour table split for the sun with shadows, two rows each: row 0 for things that no light changes (`glow` holds
    /// the colour), row 1 for things in the sun, whose light comes from the sun by `share` (`sunlit` holds the colour, `glow` the rest).
    public static func shadowTable(_ rgba: [UInt8], share: Float) -> (glow: [UInt8], sunlit: [UInt8]) {
        let row = Array(rgba.prefix(count * 4))
        var rest = row, black = row
        for index in row.indices where index % 4 != 3 {
            rest[index] = UInt8((SunLight.tint(SunLight.linear(Float(row[index]) / 255) * (1 - share)) * 255).rounded())
            black[index] = 0
        }
        return (row + rest, black + row)               // (the sun light itself has only `share` of the full strength)
    }

    /// The colour table with one row per brightness (`count` x `shadeRows` pixels, RGBA); `factor` darkens everything when the sun is low.
    /// `puddle`: the colour of puddles as it is to be seen (the light of the time of day is in it already).
    /// `night`: how far the lamps and windows shine (`NightSky.lamps`); their light does not follow `factor`.
    public static func shadedRGBA(season: LiveSeason, factor: Float = 1, puddle: SIMD3<Float>? = nil, night: Float = 0) -> [UInt8] {
        let colours = colors(season: season)
        var result: [UInt8] = []
        result.reserveCapacity(colours.count * shadeRows * 4)
        for brightness in shadeBrightness {
            for (index, colour) in colours.enumerated() {
                var shown = colour * brightness * factor
                if index == Index.puddle, let puddle { shown = puddle }
                if index == Index.windowLit { shown = mix(shown, windowLight, night) }
                if index == Index.lampGlass { shown = mix(shown, lampLight, night) }
                if index == Index.reflector { shown = mix(shown, reflectorLight, night) }
                result += bytes(shown)
            }
        }
        return result
    }

    /// The colour table for the cyclist and the runner: the scenery table with bright, saturated clothes and bike so that the figure stands out
    /// in every season and weather (the scenery colours are toned down by the season; the figure is not).
    public static func figureColors(season: LiveSeason) -> [SIMD3<Float>] {
        var c = colors(season: season)
        c[Index.jersey] = rgb(255, 60, 20)          // vivid red-orange
        c[Index.shorts] = rgb(20, 70, 210)          // vivid blue
        c[Index.helmet] = rgb(255, 214, 0)          // bright yellow
        c[Index.frame] = rgb(0, 150, 255)           // bright blue bike
        c[Index.skin] = rgb(240, 184, 140)
        c[Index.postWhite] = rgb(255, 255, 255)     // the runner's bib
        c[Index.postRed] = rgb(255, 40, 40)         // the runner's cap
        return c
    }

    public static func figureRGBA(season: LiveSeason) -> [UInt8] { figureColors(season: season).flatMap { bytes($0) } }

    /// The figure's colours with one row per brightness, like `shadedRGBA` (the figure is not dimmed by the time of day, but it is shaded by
    /// the direction of each face, so that its rounded limbs show their form). Only by night it is a little darker (`factor`).
    public static func figureShadedRGBA(season: LiveSeason, factor: Float = 1) -> [UInt8] {
        let colours = figureColors(season: season)
        var result: [UInt8] = []
        result.reserveCapacity(colours.count * shadeRows * 4)
        for brightness in shadeBrightness {
            for colour in colours { result += bytes(colour * brightness * factor) }
        }
        return result
    }
}
