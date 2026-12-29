// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Traffic signs from the map (speed limits, stop, give way, priority road, town sign) on a thin post beside the road, turned towards the oncoming rider. Every sign
/// has a grey back plate, a face made of flat polygons in the object palette and, for the numbers and "STOP", pixel letters of a 3 x 5 font.
public enum TrafficSignMesh {
    public struct Result: Sendable {
        public var mesh = MeshData()
        /// Signs left out because the terrain height there is not loaded yet.
        public var skipped = 0
        public var count = 0
        /// The names on the town signs.
        public var labels: [SignLabel] = []
    }

    /// Height of the post; the face sits on top of it.
    public static let postHeight: Float = 2.2
    /// Height of the middle of the face above the foot of the post.
    public static let faceHeight: Float = 2.0
    /// Nearest a sign may stand to the middle of the ride's road (it is moved out when the map puts it nearer): half the road plus a verge.
    public static let minimumDistance: Double = 3.8

    /// The 3 x 5 pixel font: five rows from the top, three bits each (the left pixel is bit 2).
    static let font: [Character: [UInt8]] = [
        "0": [7, 5, 5, 5, 7], "1": [2, 6, 2, 2, 7], "2": [7, 1, 7, 4, 7], "3": [7, 1, 7, 1, 7], "4": [5, 5, 7, 1, 1],
        "5": [7, 4, 7, 1, 7], "6": [7, 4, 7, 5, 7], "7": [7, 1, 2, 2, 2], "8": [7, 5, 7, 5, 7], "9": [7, 5, 7, 1, 7],
        "S": [7, 4, 7, 1, 7], "T": [7, 2, 2, 2, 2], "O": [7, 5, 5, 5, 7], "P": [7, 5, 7, 4, 4]
    ]

    /// The corners of a regular polygon (u right, v up), the first at `rotation` radians from the top.
    static func regular(_ sides: Int, radius: Float, rotation: Float = 0) -> [(Float, Float)] {
        (0..<sides).map { i in
            let angle = rotation + Float(i) / Float(sides) * 2 * .pi
            return (radius * sin(angle), radius * cos(angle))
        }
    }

    /// One sign. `base` is the foot of the post, `facing` the ground direction (x, z) the face looks towards.
    public static func build(into mesh: inout MeshData, base: SIMD3<Float>, facing: SIMD2<Float>, kind: SignKind) {
        let length = simd_length(facing)
        let f = length > 1e-4 ? facing / length : SIMD2<Float>(0, 1)
        let forward = SIMD3<Float>(f.x, 0, f.y)
        let right = SIMD3<Float>(f.y, 0, -f.x)
        mesh.addOrientedBox(base: base, right: right, forward: forward, halfRight: 0.03, halfForward: 0.03, height: postHeight,
                            paletteIndex: ObjectPalette.Index.metal)
        // (In front of the post, which is 6 cm thick: it stuck out of the faces.)
        let centre = base + SIMD3(0, faceHeight, 0) + forward * 0.045
        func at(_ u: Float, _ v: Float, _ depth: Float) -> SIMD3<Float> { centre + right * u + SIMD3(0, v, 0) + forward * depth }
        /// A convex polygon as a fan around the middle of the face; `front` false builds it looking backwards (the back plate).
        func polygon(_ corners: [(Float, Float)], _ index: Int, depth: Float, front: Bool = true) {
            guard corners.count >= 3 else { return }
            let uv = ObjectPalette.uv(index)
            let inside = centre - forward * (front ? 1 : -1)
            for i in 0..<corners.count {
                let a = corners[i], b = corners[(i + 1) % corners.count]
                mesh.addFlatTriangle(at(0, 0, depth), at(a.0, a.1, depth), at(b.0, b.1, depth), uv: uv, awayFrom: inside)
            }
        }
        func box(_ u0: Float, _ u1: Float, _ v0: Float, _ v1: Float, _ index: Int, depth: Float) {
            polygon([(u0, v0), (u1, v0), (u1, v1), (u0, v1)], index, depth: depth)
        }
        /// Text in pixels `pixel` metres wide, its middle at (0, v).
        func text(_ string: String, v: Float, pixel: Float, index: Int, depth: Float) {
            let glyphs = Array(string)
            let width = Float(glyphs.count) * 3 * pixel + Float(max(glyphs.count - 1, 0)) * pixel
            for (position, glyph) in glyphs.enumerated() {
                guard let rows = font[glyph] else { continue }
                let left = -width / 2 + Float(position) * 4 * pixel
                for row in 0..<5 {
                    for column in 0..<3 where rows[row] & (4 >> UInt8(column)) != 0 {
                        let u0 = left + Float(column) * pixel, v1 = v + 2.5 * pixel - Float(row) * pixel
                        box(u0, u0 + pixel, v1 - pixel, v1, index, depth: depth)
                    }
                }
            }
        }
        let dark = ObjectPalette.Index.tyre, white = ObjectPalette.Index.postWhite, red = ObjectPalette.Index.postRed
        switch kind {
        case .speedLimit(let limit):
            polygon(regular(24, radius: 0.4), ObjectPalette.Index.metal, depth: -0.012, front: false)
            polygon(regular(24, radius: 0.4), red, depth: 0.004)
            polygon(regular(24, radius: 0.31), white, depth: 0.008)
            let digits = String(limit)
            let pixel = min(0.07, 0.5 / Float(4 * digits.count - 1))
            text(digits, v: 0, pixel: pixel, index: dark, depth: 0.012)
        case .stop:
            let corners = regular(8, radius: 0.46, rotation: .pi / 8)
            polygon(corners, ObjectPalette.Index.metal, depth: -0.012, front: false)
            polygon(corners, white, depth: 0.004)
            polygon(regular(8, radius: 0.41, rotation: .pi / 8), red, depth: 0.008)
            text("STOP", v: 0, pixel: 0.04, index: white, depth: 0.012)
        case .giveWay:
            // A triangle with its tip down.
            let corners = (0..<3).map { i -> (Float, Float) in
                let angle = Float.pi + Float(i) / 3 * 2 * .pi
                return (0.58 * sin(angle), 0.58 * cos(angle))
            }
            let inner = corners.map { ($0.0 * 0.58, $0.1 * 0.58) }
            polygon(corners, ObjectPalette.Index.metal, depth: -0.012, front: false)
            polygon(corners, red, depth: 0.004)
            polygon(inner, white, depth: 0.008)
        case .priorityRoad:
            let border = regular(4, radius: 0.5)
            polygon(border, ObjectPalette.Index.metal, depth: -0.012, front: false)
            polygon(border, white, depth: 0.004)
            polygon(regular(4, radius: 0.43), dark, depth: 0.008)
            polygon(regular(4, radius: 0.4), ObjectPalette.Index.flowerYellow, depth: 0.012)
        case .cityLimit:
            polygon([(-0.55, -0.3), (0.55, -0.3), (0.55, 0.3), (-0.55, 0.3)], ObjectPalette.Index.metal, depth: -0.012, front: false)
            box(-0.55, 0.55, -0.3, 0.3, dark, depth: 0.004)
            box(-0.5, 0.5, -0.25, 0.25, ObjectPalette.Index.flowerYellow, depth: 0.008)
            // The name, as two dark bars.
            box(-0.38, 0.38, 0.02, 0.1, dark, depth: 0.012)
            box(-0.28, 0.28, -0.12, -0.05, dark, depth: 0.012)
        }
    }

    /// Where a thing from the map stands beside the route and which way it looks: `nil` when the route is further than `reach` metres. A thing
    /// nearer to the road than `minimumDistance` is moved out to it. `facing` is the ground direction (x, z) back along the route, a little
    /// towards the road; `toRoad` is the unit ground direction (x, z) towards the road.
    public static func placement(of position: SIMD2<Double>, route: LocalRoute, reach: Double = 30,
                                 minimumDistance: Double = TrafficSignMesh.minimumDistance)
        -> (position: SIMD2<Double>, facing: SIMD2<Float>, toRoad: SIMD2<Float>)? {
        guard let hit = route.nearest(east: position.x, north: position.y, limit: reach) else { return nil }
        let t = route.tangent(at: hit.along)
        let onRoute = route.point(at: hit.along)
        let left = SIMD2<Double>(-t.y, t.x)
        var offset = position - onRoute
        let distance = hypot(offset.x, offset.y)
        let sideOfRoad: Double = simd_dot(offset, left) >= 0 ? 1 : -1
        var placed = position
        if distance < minimumDistance {
            offset = distance > 0.05 ? offset / distance : left
            placed = onRoute + offset * minimumDistance
        }
        let road = left * (-sideOfRoad)
        let toward = road * 0.4 + SIMD2<Double>(-t.x, -t.y) * 0.9
        let unit = toward / max(hypot(toward.x, toward.y), 1e-6)
        return (placed, SIMD2(Float(unit.x), Float(-unit.y)), SIMD2(Float(road.x), Float(-road.y)))
    }

    /// The signs beside the route. A sign stands nearer to the road than `minimumDistance` is moved out to it; signs further than `reach`
    /// metres from the route are not drawn. The face looks back along the route, a little towards the road.
    public static func build(signs: [OSMSign], route: LocalRoute, heightAt: (_ east: Double, _ north: Double) -> Double?,
                             reach: Double = 30, limit: Int = 400) -> Result {
        var result = Result()
        var seen = Set<[Int]>()
        for sign in signs {
            guard result.count < limit, let place = placement(of: sign.position, route: route, reach: reach) else { continue }
            // One sign of a kind per spot (the map has the same sign on both ends of a way).
            let key = [Int((sign.position.x * 2).rounded()), Int((sign.position.y * 2).rounded()), Self.code(sign.kind)]
            guard seen.insert(key).inserted else { continue }
            guard let h = heightAt(place.position.x, place.position.y) else { result.skipped += 1; continue }
            if sign.kind == .cityLimit, let name = sign.name, !name.isEmpty {
                addTownSign(name, isYellow: sign.isYellow, base: SIMD3(Float(place.position.x), Float(h) - 0.05, Float(-place.position.y)), facing: place.facing, into: &result)
                result.count += 1
                continue
            }
            build(into: &result.mesh, base: SIMD3(Float(place.position.x), Float(h) - 0.05, Float(-place.position.y)), facing: place.facing,
                  kind: sign.kind)
            result.count += 1
        }
        return result
    }

    /// A town sign with its name: a board on two posts.
    private static func addTownSign(_ name: String, isYellow: Bool, base: SIMD3<Float>, facing: SIMD2<Float>, into result: inout Result) {
        let forward = SIMD3<Float>(facing.x, 0, facing.y), right = SIMD3<Float>(facing.y, 0, -facing.x)
        // Long names take two lines.
        let lines = townLines(name), letters = lines.map(\.count).max() ?? 0
        let width = min(max(Float(letters) * 0.13 + 0.4, 1.4), 2.8), height: Float = lines.count == 1 ? 0.6 : 0.85, bottom: Float = 1.5
        for side: Float in [-0.35, 0.35] {
            result.mesh.addOrientedBox(base: base + right * (side * width), right: right, forward: forward, halfRight: 0.03, halfForward: 0.03, height: bottom + height - 0.1,
                                       paletteIndex: ObjectPalette.Index.metal)
        }
        result.mesh.addOrientedBox(base: base + forward * 0.05 + SIMD3(0, bottom, 0), right: right, forward: forward, halfRight: width / 2, halfForward: 0.015, height: height,
                                   paletteIndex: ObjectPalette.Index.metal)
        result.labels.append(SignLabel(style: isYellow ? .townYellow : .town, lines: lines.map { SignLine($0) },
                                       corner: base + forward * 0.07 + SIMD3(0, bottom, 0) - right * (width / 2), right: right, size: SIMD2(width, height)))
    }

    /// The name of a town in one line, or in two of about the same length when it is long and has several words.
    static func townLines(_ name: String) -> [String] {
        let words = name.split(separator: " ").map(String.init)
        guard name.count > 14, words.count > 1 else { return [name] }
        let cuts = (1..<words.count).map { (words[..<$0].joined(separator: " "), words[$0...].joined(separator: " ")) }
        let best = cuts.min { max($0.0.count, $0.1.count) < max($1.0.count, $1.1.count) } ?? (name, "")
        return [best.0, best.1]
    }

    private static func code(_ kind: SignKind) -> Int {
        switch kind {
        case .stop: return -1
        case .giveWay: return -2
        case .priorityRoad: return -3
        case .cityLimit: return -4
        case .speedLimit(let limit): return limit
        }
    }
}
