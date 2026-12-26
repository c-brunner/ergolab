// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The finish of a course: a chequered line across the road and, over it, a big banner on two posts that reads FINISH. The banner faces the
/// oncoming rider; it is red with chequered strips along its edges and white letters in a 5 x 5 pixel font of its own (in the 3 x 5 font of the
/// traffic signs an N looks like an H, which the first device screenshot showed: "FIHISH").
///
/// Everything is built in scene coordinates (x east, y up, z = -north) around the last point of the route. The chunk that contains the end of the
/// route calls `build`; the rider stops under the banner.
public enum FinishGate {
    public static let text = "FINISH"
    /// Size of one pixel of a letter (a letter is 5 pixels wide and 5 high, 1.6 m).
    public static let pixel: Float = 0.32
    /// Height of the banner and of the free space under it (a rider with a raised arm and a bus fit under it).
    public static let bannerHeight: Float = 2.6
    public static let clearance: Float = 5.2
    static let depth: Float = 0.12
    static let stripHeight: Float = 0.3
    /// Length of the chequered line along the road and the size of its squares (about; it is divided evenly).
    public static let lineLength: Float = 2.0
    static let lineLift: Float = 0.05

    /// The letters, five rows from the top, five bits each (the left pixel is bit 4).
    public static let glyphs: [Character: [UInt8]] = [
        "F": [0b11111, 0b10000, 0b11110, 0b10000, 0b10000],
        "I": [0b11111, 0b00100, 0b00100, 0b00100, 0b11111],
        "N": [0b10001, 0b11001, 0b10101, 0b10011, 0b10001],
        "S": [0b01111, 0b10000, 0b01110, 0b00001, 0b11110],
        "H": [0b10001, 0b10001, 0b11111, 0b10001, 0b10001]
    ]

    /// Width of the text in metres: six letters of five pixels and five gaps of one.
    public static var textWidth: Float { Float(text.count * 5 + (text.count - 1)) * pixel }

    /// Width of the banner: the text with a margin, and at least the road with a verge on each side.
    public static func bannerWidth(halfRoad: Float) -> Float { max(textWidth + 1.6, 2 * (halfRoad + 1.3)) }

    /// Distance of each of the two posts from the middle of the road.
    public static func postOffset(halfRoad: Float) -> Float { bannerWidth(halfRoad: halfRoad) / 2 + 0.15 }

    /// - Parameters:
    ///   - centre: the middle of the road at the line (scene coordinates, the surface height).
    ///   - along: the unit ground direction (x, z) the rider travels in.
    ///   - leftY, rightY: heights of the road's left and right edge at the line (the surface between the edges is a straight slope to the middle).
    ///   - slopeAlong: rise of the road per metre along the direction of travel.
    ///   - leftFoot, rightFoot: ground heights at the two posts.
    public static func build(into mesh: inout MeshData, centre: SIMD3<Float>, along: SIMD2<Float>, halfRoad: Float, leftY: Float, rightY: Float,
                             slopeAlong: Float, leftFoot: Float, rightFoot: Float) {
        let length = simd_length(along)
        let a = length > 1e-4 ? along / length : SIMD2<Float>(0, -1)
        let forwardRide = SIMD3<Float>(a.x, 0, a.y)
        // The rider's right (x east, z south): for travelling east (1, 0) it is +z.
        let right = SIMD3<Float>(-a.y, 0, a.x)
        let white = ObjectPalette.Index.postWhite
        let dark = ObjectPalette.Index.window

        // MARK: Chequered line across the road (two rows of squares just before the end of the route)
        func roadHeight(_ u: Float) -> Float {
            let t = min(abs(u) / max(halfRoad, 0.1), 1)
            return centre.y + ((u < 0 ? leftY : rightY) - centre.y) * t
        }
        func onRoad(_ u: Float, _ s: Float) -> SIMD3<Float> {
            SIMD3(centre.x, 0, centre.z) + right * u + forwardRide * s + SIMD3(0, roadHeight(u) + slopeAlong * s + lineLift, 0)
        }
        let columns = max(Int((2 * halfRoad).rounded()), 2)
        let rows = max(Int(lineLength.rounded()), 2)
        let cellU = 2 * halfRoad / Float(columns), cellS = lineLength / Float(rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let u0 = -halfRoad + Float(column) * cellU, u1 = u0 + cellU
                let s0 = -lineLength + Float(row) * cellS, s1 = s0 + cellS
                let colour = (row + column) % 2 == 0 ? white : dark
                mesh.addFlatQuad(onRoad(u0, s0), onRoad(u1, s0), onRoad(u1, s1), onRoad(u0, s1), uv: ObjectPalette.uv(colour),
                                 awayFrom: onRoad((u0 + u1) / 2, (s0 + s1) / 2) - SIMD3(0, 5, 0))
            }
        }

        // MARK: Posts and banner
        let width = bannerWidth(halfRoad: halfRoad)
        let top = centre.y + clearance + bannerHeight + 0.5
        let offset = postOffset(halfRoad: halfRoad)
        for (side, foot) in [(Float(-1), leftFoot), (Float(1), rightFoot)] {
            let base = SIMD3(centre.x, min(foot, centre.y) - 0.3, centre.z) + right * (side * offset)
            mesh.addOrientedBox(base: base, right: right, forward: forwardRide, halfRight: 0.2, halfForward: 0.2, height: top - base.y,
                                paletteIndex: ObjectPalette.Index.metal)
        }
        // The banner looks back towards the oncoming rider.
        let facing = -forwardRide
        let bannerBase = SIMD3(centre.x, centre.y + clearance, centre.z)
        mesh.addOrientedBox(base: bannerBase, right: right, forward: facing, halfRight: width / 2, halfForward: depth, height: bannerHeight,
                            paletteIndex: ObjectPalette.Index.postRed)
        // Everything on the face lies in one plane a little in front of it: u to the right of the viewer (the rider), v up from the bottom edge.
        let origin = bannerBase + facing * (depth + 0.004)
        let inside = bannerBase + SIMD3(0, bannerHeight / 2, 0)
        func face(_ u: Float, _ v: Float) -> SIMD3<Float> { origin + right * u + SIMD3(0, v, 0) }
        func box(_ u0: Float, _ u1: Float, _ v0: Float, _ v1: Float, _ index: Int) {
            mesh.addFlatQuad(face(u0, v0), face(u1, v0), face(u1, v1), face(u0, v1), uv: ObjectPalette.uv(index), awayFrom: inside)
        }
        // Chequered strips along the bottom and the top edge, the top one shifted by one square.
        let cells = max(Int((width / stripHeight).rounded()), 2)
        let cell = width / Float(cells)
        for strip in 0..<2 {
            let v0 = strip == 0 ? 0 : bannerHeight - stripHeight
            for c in 0..<cells {
                box(-width / 2 + Float(c) * cell, -width / 2 + Float(c + 1) * cell, v0, v0 + stripHeight, (c + strip) % 2 == 0 ? white : dark)
            }
        }
        // The letters, centred; the pixels of a row that touch are one quad.
        let textBottom = (bannerHeight - 5 * pixel) / 2
        var left = -textWidth / 2
        for glyph in text {
            if let rows = glyphs[glyph] {
                for (row, bits) in rows.enumerated() {
                    let v0 = textBottom + Float(4 - row) * pixel
                    var column = 0
                    while column < 5 {
                        guard bits & (1 << UInt8(4 - column)) != 0 else { column += 1; continue }
                        var end = column
                        while end + 1 < 5, bits & (1 << UInt8(4 - (end + 1))) != 0 { end += 1 }
                        box(left + Float(column) * pixel, left + Float(end + 1) * pixel, v0, v0 + pixel, white)
                        column = end + 1
                    }
                }
            }
            left += 6 * pixel
        }
    }
}
