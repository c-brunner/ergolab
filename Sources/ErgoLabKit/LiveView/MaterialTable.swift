// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// How every kind of surface throws the light back, in the terms of physically based materials: one table for the ground, the road and the things. The values
/// lie in the ranges that are usual for such materials (dry asphalt 0.75 to 0.9, wet asphalt 0.2 to 0.4, glass near 0.1, galvanised steel 0.4 to 0.5 ...).
public struct SurfaceMaterial: Sendable, Equatable {
    /// 0: a mirror, 1: dull. 0: no metal, 1: bare metal. How much is thrown back straight on (0.5: the 4 % of glass, paint and stone).
    public var roughness: Float, metalness: Float, specular: Float
    public init(_ roughness: Float, metalness: Float = 0, specular: Float = 0.5) { self.roughness = roughness; self.metalness = metalness; self.specular = specular }

    /// Things that nobody sees shine (plants, earth, animals): what all things have without the table.
    public static let dull = SurfaceMaterial(0.8, specular: 0.08)
    static let glass = SurfaceMaterial(0.12), paint = SurfaceMaterial(0.35), plastic = SurfaceMaterial(0.45), paintedWood = SurfaceMaterial(0.55, specular: 0.35), wood = SurfaceMaterial(0.75, specular: 0.25)
    /// Weathered: zinc and dust cover most of it, so it is not all metal.
    static let steel = SurfaceMaterial(0.45, metalness: 0.5), stone = SurfaceMaterial(0.75, specular: 0.25), snow = SurfaceMaterial(0.65, specular: 0.2)
}

public enum MaterialTable {
    /// A roughness when dry and in rain.
    struct Weathered: Sendable { var dry: Float, wet: Float }

    // The ground.
    static let earth = Weathered(dry: 0.93, wet: 0.55), grass = Weathered(dry: 0.88, wet: 0.75), loose = Weathered(dry: 0.9, wet: 0.6), rock = Weathered(dry: 0.72, wet: 0.4)
    /// Settled snow, and its crust where it has melted and frozen again.
    static let snow: Float = 0.65, crust: Float = 0.38
    /// How much smoother asphalt is where the wheels run, and how much single chippings differ.
    static let polish: Float = 0.17, chippings: Float = 0.12

    static func way(_ surface: RoadSurface) -> Weathered {
        switch surface {
        case .asphalt: Weathered(dry: 0.85, wet: 0.36)
        case .pavedPath: Weathered(dry: 0.82, wet: 0.38)
        case .gravel, .gravelPath: Weathered(dry: 0.92, wet: 0.68)
        case .track: Weathered(dry: 0.93, wet: 0.65)
        case .trail: Weathered(dry: 0.92, wet: 0.5)
        case .forestTrail: Weathered(dry: 0.95, wet: 0.72)
        case .rocky: Weathered(dry: 0.75, wet: 0.42)
        case .boardwalk: Weathered(dry: 0.72, wet: 0.36)
        case .meadow: Weathered(dry: 0.9, wet: 0.75)
        case .sand: Weathered(dry: 0.93, wet: 0.6)
        case .mud: Weathered(dry: 0.78, wet: 0.24)
        }
    }

    /// What the material of a way gets: its roughness, how much smoother its wheel tracks are, and how much its chippings differ. `snowy`: trodden snow lies on it.
    public static func road(_ surface: RoadSurface, wet: Bool, snowy: Bool) -> SIMD3<Float> {
        if snowy { return SIMD3(snow, 0, 0) }
        let paved = surface == .asphalt || surface == .pavedPath, value = way(surface)
        // (Water fills the gaps between the chippings and covers the polished tracks.)
        return SIMD3(wet ? value.wet : value.dry, surface == .asphalt ? (wet ? 0.05 : polish) : 0, paved ? (wet ? 0.04 : chippings) : 0)
    }

    /// The part of `StreetTexture` with streets that are not asphalt (gravel, footpaths and trodden snow lie side by side in it): from, to (0 ... 1 across it).
    static var dullStreets: (from: Float, to: Float) {
        (Float(StreetLook.gravel.firstPixel) / Float(StreetTexture.width), Float(StreetLook.junctionSnow.firstPixel) / Float(StreetTexture.width))
    }

    public static func wall(_ pattern: WallPattern, snowy: Bool = false) -> SurfaceMaterial {
        if snowy && pattern.isRoof { return .snow }
        switch pattern {
        case .plaster: return SurfaceMaterial(0.9, specular: 0.15)
        case .brick: return SurfaceMaterial(0.85, specular: 0.2)
        case .stone, .concrete: return .stone
        case .wood: return .wood
        case .glass: return .glass
        case .tiles: return SurfaceMaterial(0.65, specular: 0.35)
        case .slate: return SurfaceMaterial(0.5, specular: 0.45)
        case .sheet: return SurfaceMaterial(0.4)
        }
    }

    /// The material behind a colour of the palette. Many colours are used for several things: then the one that is seen most counts.
    public static func thing(_ index: Int, season: LiveSeason = .summer) -> SurfaceMaterial {
        typealias I = ObjectPalette.Index
        switch index {
        case I.window, I.windowLit, I.lampGlass, I.water, I.puddle: return .glass
        case I.metal, I.rail: return .steel
        case I.postRed, I.postWhite, I.reflector, I.frame, I.helmet, I.flowerRed, I.flowerBlue: return .paint
        case I.post: return .plastic
        case I.tyre: return SurfaceMaterial(0.8, specular: 0.25)
        case I.shutterGreen, I.shutterRed, I.shutterBrown, I.frameWhite: return .paintedWood
        case I.balconyWood: return .wood
        case I.asphalt: return SurfaceMaterial(way(.asphalt).dry, specular: 0.3)
        case I.rock, I.rockDark, I.trimLight, I.plinth, I.platform: return .stone
        case I.snow: return .snow
        case I.wallWhite, I.wallYellow, I.wallBeige, I.wallPink, I.wallBrick, I.wallStone, I.wallWood, I.wallConcrete, I.wallGlass: return wall(.pattern(forPalette: index))
        case I.roofRed, I.roofOrange, I.roofBrown, I.roofGrey, I.roofDark, I.roofGreen: return wall(.pattern(forPalette: index), snowy: season == .winter)
        default: return .dull
        }
    }

    /// The table as pixels (`ObjectPalette.count` x 2, RGBA, all channels alike), with the rows of `ObjectPalette.shadowTable`: row 0 are things that only glow
    /// (nothing shines on them), row 1 things in the light.
    public static func pixels(_ value: KeyPath<SurfaceMaterial, Float>, season: LiveSeason) -> [UInt8] {
        let glowing = SurfaceMaterial(1, specular: 0)
        let rows = [Float](repeating: glowing[keyPath: value], count: ObjectPalette.count) + (0..<ObjectPalette.count).map { thing($0, season: season)[keyPath: value] }
        return rows.flatMap { v -> [UInt8] in let byte = UInt8((min(max(v, 0), 1) * 255).rounded()); return [byte, byte, byte, 255] }
    }
}
