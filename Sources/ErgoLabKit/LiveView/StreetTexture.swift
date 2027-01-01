// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// How a street of the map (not the ride's own road) is drawn. All looks are strips side by side in one texture, so that the streets of a piece of the
/// map are one mesh with one material.
public enum StreetLook: Int, CaseIterable, Sendable {
    // (In the order of the texture: neighbours are alike, because far away the strips run into each other a little.)
    case main, mainWithoutCentreLine, side, gravel, footpath
    case footpathSnow, gravelSnow, sideSnow, junctionSnow, mainWithoutCentreLineSnow, mainSnow

    /// The look of a street without snow. Main roads have edge lines, and a centre line unless the map says that there is none.
    public static func look(of street: OSMStreet, isRing: Bool = false) -> StreetLook {
        switch street.kind {
        case .path: return street.surface == .gravel ? .gravel : .footpath
        case .track: return street.surface == .asphalt ? .side : .gravel
        case .minor, .service: return street.surface == .gravel ? .gravel : .side
        case .motorway, .primary, .secondary:
            if street.surface == .gravel { return .gravel }
            return street.hasCentreLine && !isRing ? .main : .mainWithoutCentreLine
        }
    }

    /// The same street under snow: main roads are ploughed, on the others the snow is trodden.
    public var snowy: StreetLook {
        switch self {
        case .main: return .mainSnow
        case .mainWithoutCentreLine: return .mainWithoutCentreLineSnow
        case .side: return .sideSnow
        case .gravel: return .gravelSnow
        case .footpath: return .footpathSnow
        default: return self
        }
    }

    /// Pixels of the strip across the street (the lines of the main roads need more).
    var pixels: Int {
        switch self {
        case .main, .mainWithoutCentreLine, .mainWithoutCentreLineSnow, .mainSnow: return 128
        default: return 64
        }
    }

    var firstPixel: Int { Self.allCases.prefix(rawValue).reduce(0) { $0 + $1.pixels } }
}

public enum StreetTexture {
    public static let width = 1024, height = 256
    /// Metres of street that the texture shows along it, then it repeats.
    static let length = 12.0
    /// Pixels at both sides of a strip that repeat its edge.
    static let margin = 4

    /// Where a place on a street lies in the texture: `across` 0 ... 1 from its left to its right edge, `along` in metres.
    public static func uv(_ look: StreetLook, across: Double, along: Double) -> SIMD2<Float> {
        let inside = Double(look.pixels - 2 * margin) * min(max(across, 0), 1)
        return SIMD2(Float((Double(look.firstPixel + margin) + inside) / Double(width)), Float(along / length))
    }

    /// The pixels, baked once (the first use should not be on the main thread).
    public static let pixels: [UInt8] = bake()

    static func bake() -> [UInt8] {
        var out = [UInt8](repeating: 255, count: width * height * 4)
        // Past the last strip lies plain asphalt: the texture repeats there with the first strip.
        let strips = StreetLook.allCases.map { ($0, $0.firstPixel, $0.pixels) }
        let end = strips.last.map { $0.1 + $0.2 } ?? 0
        for row in 0..<height {
            let v = Double(row) / Double(height)
            func put(_ x: Int, _ colour: SIMD3<Float>) {
                let rgba = bytes(colour), index = (row * width + x) * 4
                out[index] = rgba[0]; out[index + 1] = rgba[1]; out[index + 2] = rgba[2]
            }
            for (look, first, count) in strips {
                for x in 0..<count {
                    let u = min(max((Double(x - margin) + 0.5) / Double(count - 2 * margin), 0), 1)
                    put(first + x, colour(look, u, v))
                }
            }
            for x in end..<width { put(x, colour(.side, 0.5, v)) }
        }
        return out
    }

    /// Noise that repeats after one length of the texture (`cells` along it).
    private static func noise(_ x: Double, _ v: Double, cells: Int, seed: UInt64) -> Float {
        let y = v * Double(cells), share = Double(smoothstep(0.85, 1, v))
        let here = ValueNoise.noise(x, y, seed: seed)
        return share > 0 ? Float(here * (1 - share) + ValueNoise.noise(x, y - Double(cells), seed: seed) * share) : Float(here)
    }

    private static func colour(_ look: StreetLook, _ across: Double, _ v: Double) -> SIMD3<Float> {
        let u = Float(across)
        let grain = noise(across * 90, v, cells: 230, seed: 5), blotch = noise(across * 5, v, cells: 9, seed: 9)
        let snow = rgb(226, 232, 240) * (0.92 + 0.08 * grain)
        // (The same asphalt as the ride's own road.)
        let asphalt = rgb(64, 66, 70) * (0.88 + 0.24 * grain) * (0.94 + 0.12 * blotch)
        /// 1 in the wheel tracks at `places`, 0 beside them.
        func tracks(_ places: [Float], _ half: Float) -> Float { places.map { smoothstep(half, half * 0.4, abs(u - $0)) }.max() ?? 0 }
        switch look {
        case .main, .mainWithoutCentreLine, .mainSnow, .mainWithoutCentreLineSnow:
            var colour = asphalt
            let edge = (u > 0.05 && u < 0.075) || (u > 0.925 && u < 0.95)
            let dash = (look == .main || look == .mainSnow) && abs(u - 0.5) < 0.012 && v < 0.34
            if edge || dash { colour = rgb(232, 232, 226) * (0.92 + 0.08 * grain) }
            guard look == .mainSnow || look == .mainWithoutCentreLineSnow else { return colour }
            // Ploughed: snow along the edges, thin remains between the wheel tracks.
            let side = smoothstep(0.11 + 0.05 * noise(3.5, v, cells: 14, seed: 61), 0.04, min(u, 1 - u))
            let remains = (1 - tracks([0.18, 0.38, 0.62, 0.82], 0.1)) * smoothstep(0.35, 0.75, noise(across * 9, v, cells: 12, seed: 62)) * 0.6
            return mix(colour, snow, max(side, remains))
        case .side: return asphalt
        case .junctionSnow: return mix(asphalt, snow, 0.15 + 0.6 * smoothstep(0.4, 0.7, noise(across * 14, v, cells: 8, seed: 63)))
        case .sideSnow:
            let worn = tracks([0.27, 0.73], 0.15) * (0.35 + 0.45 * noise(across * 8, v, cells: 20, seed: 64))
            return mix(snow, asphalt, worn)
        case .gravel, .gravelSnow:
            let stones = rgb(156, 142, 118) * (0.84 + 0.3 * grain) * (0.93 + 0.14 * blotch) * (1 - 0.14 * tracks([0.27, 0.73], 0.12))
            guard look == .gravelSnow else { return stones }
            return mix(snow, stones, tracks([0.27, 0.73], 0.15) * (0.15 + 0.4 * noise(across * 8, v, cells: 20, seed: 65)))
        case .footpath, .footpathSnow:
            let ground = rgb(186, 180, 168) * (0.9 + 0.16 * grain) * (0.95 + 0.1 * blotch)
            guard look == .footpathSnow else { return ground }
            return mix(snow, ground, tracks([0.5], 0.3) * 0.45 * noise(across * 4, v, cells: 30, seed: 66))
        }
    }
}

extension MeshData {
    /// A flat face of a street that looks up, with a place in `StreetTexture` for each corner.
    mutating func addStreetTriangle(_ corners: [(place: SIMD3<Float>, uv: SIMD2<Float>)]) {
        guard corners.count == 3 else { return }
        var n = simd_cross(corners[1].place - corners[0].place, corners[2].place - corners[0].place), order = [0, 1, 2]
        if n.y < 0 { n = -n; order = [0, 2, 1] }
        let length = simd_length(n)
        guard length > 1e-9 else { return }
        let base = UInt32(positions.count)
        for i in order {
            positions.append(corners[i].place)
            normals.append(n / length)
            uvs.append(corners[i].uv)
        }
        indices += [base, base + 1, base + 2]
    }

    /// A piece of a street: its left and right edge at two places `from` and `to` metres along it (`across`: only this part of its width).
    mutating func addStreetQuad(_ leftA: SIMD3<Float>, _ rightA: SIMD3<Float>, _ rightB: SIMD3<Float>, _ leftB: SIMD3<Float>, look: StreetLook, from: Double, to: Double,
                                across: (left: Double, right: Double) = (0, 1)) {
        let a = (leftA, StreetTexture.uv(look, across: across.left, along: from)), b = (rightA, StreetTexture.uv(look, across: across.right, along: from))
        let c = (rightB, StreetTexture.uv(look, across: across.right, along: to)), d = (leftB, StreetTexture.uv(look, across: across.left, along: to))
        addStreetTriangle([a, b, c])
        addStreetTriangle([a, c, d])
    }
}
