// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The leaves of vines, orchards and hedges: one picture with bands for leaves, leaves in the shade, wood and bare canes, drawn with the plain material of the
/// walls. The material of the trees (`PlantGraph`) works all this out for every pixel, which cost a tenth of the frames beside a vineyard (1 Jan 2027); this costs nothing.
public enum GreeneryTexture {
    /// Its number among the wall colours (no colour of `ObjectPalette` has it).
    public static let wallIndex = 99
    public static let width = 512, height = 1024
    /// Metres that the width of the picture covers, and how many pixels of a band's rim are not used (the smaller copies mix the bands there).
    static let length: Float = PlantDetail.length, rim = 8
    static var metresPerPixel: Float { length / Float(width) }

    enum Band: CaseIterable {
        case leaves, deep, wood, bare
        var rows: Range<Int> { switch self {
        case .leaves: 0..<432
        case .deep: 432..<864
        case .wood: 864..<944
        case .bare: 944..<1024
        } }
        var colour: Int { switch self {
        case .leaves: ObjectPalette.Index.leaf
        case .deep: ObjectPalette.Index.bush
        case .wood: ObjectPalette.Index.trunk
        case .bare: ObjectPalette.Index.bare
        } }
        var isLeafy: Bool { self == .leaves || self == .deep }
        /// The metres that fit into it.
        var room: Float { Float(rows.count - 2 * GreeneryTexture.rim) * GreeneryTexture.metresPerPixel }

        static func of(colour uv: SIMD2<Float>) -> Band {
            switch Int(uv.x * Float(ObjectPalette.count)) {
            case ObjectPalette.Index.bush: .deep
            case ObjectPalette.Index.trunk: .wood
            case ObjectPalette.Index.bare: .bare
            default: .leaves
            }
        }
    }

    /// The mesh with places in the picture instead of colours of the palette. Every triangle must have corners of its own (`addFlatTriangle`).
    public static func mapped(_ mesh: MeshData) -> MeshData {
        var result = mesh
        for first in stride(from: 0, to: mesh.positions.count - 2, by: 3) {
            let band = Band.of(colour: mesh.uvs[first]), n = simd_abs(mesh.normals[first]), isFlat = n.y > max(n.x, n.z), facesSouth = n.z > n.x
            // From the side that the face looks at, as on the trees: across, and down. (Wood has its grain along the picture, and stands upright.)
            let flat = (0..<3).map { k -> SIMD2<Float> in
                let p = mesh.positions[first + k], across = isFlat || facesSouth ? p.x : p.z, down = isFlat ? p.z : -p.y
                return band == .wood ? SIMD2(down, across) : SIMD2(across, down)
            }
            let low = flat.map(\.y).min() ?? 0, high = flat.map(\.y).max() ?? 0
            // (Whole metres, so that neighbours meet, where there is room for them.)
            var start = band.isLeafy ? low.rounded(.down) : low, scale: Float = 1
            if high - start > band.room { start = low; scale = min(1, band.room / max(high - low, 1e-6)) }
            let origin = (flat[0].x / length).rounded(.down)
            for k in 0..<3 {
                let row = Float(band.rows.lowerBound + rim) + (flat[k].y - start) * scale / metresPerPixel
                result.uvs[first + k] = SIMD2(flat[k].x / length - origin, 1 - row / Float(height))
            }
        }
        return result
    }

    /// RGBA, the first row on top. `snow`: how much has settled (`SettlingSnow.amount`).
    public static func bake(season: LiveSeason, snow: Float = 0) -> [UInt8] {
        let pattern = PlantDetail.pattern(), colours = ObjectPalette.colors(season: season), size = PlantDetail.size, white = SettlingSnow.colour(light: 1)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for band in Band.allCases {
            let base = colours[band.colour], covered = SettlingSnow.share(palette: band.colour) * snow
            for row in band.rows {
                for column in 0..<width {
                    // (The bark runs down the pattern, and along the picture.)
                    let y = row - band.rows.lowerBound, place = band.isLeafy ? (y * size + column) * 4 : (column * size + y) * 4 + 2
                    let change = 1 + 2 * (Float(pattern[place]) / 255 - 128.0 / 255) * (band.isLeafy ? PlantGraph.leaf : PlantGraph.bark)
                    // (The material of the trees does this with the light itself, not with the numbers of the picture.)
                    let rgba = bytes(mix(simd_min(base * pow(max(change, 0.15), 1 / 2.2), SIMD3(repeating: 1)), white, covered)), k = (row * width + column) * 4
                    pixels[k] = rgba[0]; pixels[k + 1] = rgba[1]; pixels[k + 2] = rgba[2]
                }
            }
        }
        return pixels
    }
}
