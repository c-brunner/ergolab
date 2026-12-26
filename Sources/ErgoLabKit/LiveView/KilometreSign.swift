// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

extension MeshData {
    /// An upright box standing on `base`, turned so that its sides run along `right` and `forward` (unit vectors in the ground plane):
    /// `halfRight` and `halfForward` are the half sizes along them. The bottom is not built.
    public mutating func addOrientedBox(base: SIMD3<Float>, right: SIMD3<Float>, forward: SIMD3<Float>, halfRight: Float, halfForward: Float,
                                        height: Float, paletteIndex: Int) {
        let uv = ObjectPalette.uv(paletteIndex)
        func corner(_ sr: Float, _ sf: Float, _ up: Float) -> SIMD3<Float> {
            base + right * (sr * halfRight) + forward * (sf * halfForward) + SIMD3(0, up, 0)
        }
        let inside = base + SIMD3(0, height / 2, 0)
        let ring: [(Float, Float)] = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
        for i in 0..<4 {
            let a = ring[i], b = ring[(i + 1) % 4]
            addFlatQuad(corner(a.0, a.1, 0), corner(b.0, b.1, 0), corner(b.0, b.1, height), corner(a.0, a.1, height), uv: uv, awayFrom: inside)
        }
        addFlatQuad(corner(-1, -1, height), corner(1, -1, height), corner(1, 1, height), corner(-1, 1, height), uv: uv, awayFrom: base - SIMD3(0, 5, 0))
    }
}

/// A big sign beside the road that shows the kilometre of the course: a yellow board 2.4 m x 1.5 m on two posts, a white frame, the number in
/// 0.7 m high seven-segment digits (up to three) and a small "km" under it, all dark. It is turned towards the oncoming rider, so it can be read
/// from far away.
public enum KilometreSign {
    public static let boardHalfWidth: Float = 1.2
    public static let boardBottom: Float = 1.6
    public static let boardHeight: Float = 1.5
    public static let boardHalfDepth: Float = 0.04
    static let postHeight: Float = 3.0
    static let digitHeight: Float = 0.7, digitWidth: Float = 0.4, stroke: Float = 0.1, gap: Float = 0.14
    /// Triangles that every sign has: two posts and the board (10 each), the frame (4 quads) and the "km" (7 quads).
    public static let fixedTriangles = 20 + 10 + 8 + 14

    /// Segments (a top, b upper right, c lower right, d bottom, e lower left, f upper left, g middle) as bits 0 ... 6 for each digit.
    static let segments: [Int] = [0b0111111, 0b0000110, 0b1011011, 0b1001111, 0b1100110, 0b1101101, 0b1111101, 0b0000111, 0b1111111, 0b1101111]

    /// The digits of a kilometre number (the last three of a bigger number, with its zeros: 1042 shows 042).
    public static func digits(of number: Int) -> [Int] {
        let value = abs(number) % 1000
        let text = abs(number) >= 1000 ? String(format: "%03d", value) : String(value)
        return text.compactMap { $0.wholeNumberValue }
    }

    /// `facing` is the ground direction (x, z) the board looks towards (unit length); `base` is the foot of the posts' middle.
    public static func build(into mesh: inout MeshData, base: SIMD3<Float>, facing: SIMD2<Float>, number: Int) {
        let length = simd_length(facing)
        let f = length > 1e-4 ? facing / length : SIMD2<Float>(0, 1)
        let forward = SIMD3<Float>(f.x, 0, f.y)
        // The rider looks along -forward at the board: the viewer's right is cross(-forward, up).
        let right = SIMD3<Float>(f.y, 0, -f.x)
        for side: Float in [-0.8, 0.8] {
            mesh.addOrientedBox(base: base + right * side, right: right, forward: forward, halfRight: 0.07, halfForward: 0.07, height: postHeight,
                                paletteIndex: ObjectPalette.Index.metal)
        }
        mesh.addOrientedBox(base: base + SIMD3(0, boardBottom, 0), right: right, forward: forward, halfRight: boardHalfWidth, halfForward: boardHalfDepth,
                            height: boardHeight, paletteIndex: ObjectPalette.Index.flowerYellow)
        // Everything on the face lies in one plane, a little in front of the board. (u along the board to the right of the viewer from its
        // middle, v up from the bottom of the board.)
        let origin = base + forward * (boardHalfDepth + 0.004) + SIMD3(0, boardBottom, 0)
        let inside = base + SIMD3(0, boardBottom + boardHeight / 2, 0)
        func at(_ u: Float, _ v: Float) -> SIMD3<Float> { origin + right * u + SIMD3(0, v, 0) }
        func polygon(_ a: (Float, Float), _ b: (Float, Float), _ c: (Float, Float), _ d: (Float, Float), _ index: Int) {
            mesh.addFlatQuad(at(a.0, a.1), at(b.0, b.1), at(c.0, c.1), at(d.0, d.1), uv: ObjectPalette.uv(index), awayFrom: inside)
        }
        func box(_ u0: Float, _ u1: Float, _ v0: Float, _ v1: Float, _ index: Int) {
            polygon((u0, v0), (u1, v0), (u1, v1), (u0, v1), index)
        }
        // White frame, 5 cm wide, 6 cm in from the edge.
        let outerU = boardHalfWidth - 0.06, outerV = boardHeight - 0.06, border: Float = 0.05
        let white = ObjectPalette.Index.postWhite
        box(-outerU, outerU, 0.06, 0.06 + border, white)
        box(-outerU, outerU, outerV - border, outerV, white)
        box(-outerU, -outerU + border, 0.06 + border, outerV - border, white)
        box(outerU - border, outerU, 0.06 + border, outerV - border, white)
        let dark = ObjectPalette.Index.window
        // "km", 0.3 m high, 0.54 m wide, in the lower part and in the middle.
        let kmLeft: Float = -0.27, kmBottom: Float = 0.2
        func km(_ u: Float, _ v: Float) -> (Float, Float) { (kmLeft + u, kmBottom + v) }
        box(kmLeft, kmLeft + 0.07, kmBottom, kmBottom + 0.3, dark)                                                    // k: stem
        polygon(km(0.07, 0.13), km(0.14, 0.13), km(0.26, 0.3), km(0.19, 0.3), dark)                                   // k: upper arm
        polygon(km(0.09, 0.17), km(0.16, 0.17), km(0.27, 0.0), km(0.2, 0.0), dark)                                    // k: lower leg
        for x: Float in [0.3, 0.4, 0.5] { box(kmLeft + x, kmLeft + x + 0.06, kmBottom, kmBottom + 0.22, dark) }        // m: three stems
        box(kmLeft + 0.3, kmLeft + 0.56, kmBottom + 0.16, kmBottom + 0.22, dark)                                      // m: top bar
        // The number, centred, in the upper part.
        let digits = Self.digits(of: number)
        let totalWidth = Float(digits.count) * digitWidth + Float(digits.count - 1) * gap
        let numberBottom: Float = 0.6
        for (position, digit) in digits.enumerated() {
            let left = -totalWidth / 2 + Float(position) * (digitWidth + gap)
            let mask = segments[digit]
            let w = digitWidth, h = digitHeight, t = stroke
            func part(_ x0: Float, _ x1: Float, _ y0: Float, _ y1: Float) { box(left + x0, left + x1, numberBottom + y0, numberBottom + y1, dark) }
            if mask & 1 != 0 { part(0, w, h - t, h) }                       // a
            if mask & 2 != 0 { part(w - t, w, h / 2, h) }                   // b
            if mask & 4 != 0 { part(w - t, w, 0, h / 2) }                   // c
            if mask & 8 != 0 { part(0, w, 0, t) }                           // d
            if mask & 16 != 0 { part(0, t, 0, h / 2) }                      // e
            if mask & 32 != 0 { part(0, t, h / 2, h) }                      // f
            if mask & 64 != 0 { part(0, w, h / 2 - t / 2, h / 2 + t / 2) } // g
        }
    }
}
