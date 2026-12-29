// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The small things that make a path a path, as geometry (the ribbon's texture is too coarse for them): stones and slabs in a rocky trail, roots
/// across a forest trail, fallen logs and ferns beside it, edge beams and posts of a boardwalk, and now and then a red-white-red mark on a stone,
/// as on the hiking paths of the Alps. All of it repeats exactly for the same place (`DeterministicRandom`).
public enum TrailMesh {
    /// A place on the ribbon: the middle, the way to the right (unit, level) and forward, half the width.
    public struct Spot: Sendable {
        public var center: SIMD3<Float>
        public var right: SIMD3<Float>
        public var forward: SIMD3<Float>
        public var half: Float
        /// Rise of the ribbon to the right (m per m).
        public var tilt: Float

        public init(from a: RoadStation, to b: RoadStation, share: Float) {
            center = a.center + (b.center - a.center) * share
            let d = b.center - a.center
            let length = max(simd_length(d), 1e-4)
            forward = d / length
            let level = SIMD2(d.x, d.z) / max(simd_length(SIMD2(d.x, d.z)), 1e-4)
            right = SIMD3(-level.y, 0, level.x)
            half = a.halfWidth + (b.halfWidth - a.halfWidth) * share
            tilt = (a.rightY - a.leftY) / max(2 * a.halfWidth, 0.1)
        }

        /// A point `across` metres to the right of the middle, `up` metres above the ribbon.
        public func point(_ across: Float, _ up: Float = 0) -> SIMD3<Float> { center + right * across + SIMD3(0, up + across * tilt, 0) }
    }

    /// The things of one 3 m piece of the path. `ground` gives the foot point on the terrain for a place beside the path, `nil` where nothing may stand.
    public static func add(surface: RoadSurface, from a: RoadStation, to b: RoadStation, index: Int, seed: UInt64, density: Double, snowy: Bool,
                           into mesh: inout MeshData, ground: (_ across: Float, _ share: Float) -> SIMD3<Float>?) {
        typealias Index = ObjectPalette.Index
        var random = DeterministicRandom(seed: DeterministicRandom.seed(index, 17, seed &+ 41))
        func stone(_ center: SIMD3<Float>, _ size: Float, flat: Float) {
            mesh.addRock(center: center, scale: SIMD3(size, size * flat, size * Float(random.range(0.7, 1.1))), seed: random.next(),
                         paletteA: snowy && random.unit() < 0.4 ? Index.snow : Index.rock, paletteB: Index.rockDark)
        }
        switch surface {
        case .rocky:
            // Stones set in the path (low, so that feet do not vanish in them) and loose ones along its edges.
            for _ in 0..<3 {
                let spot = Spot(from: a, to: b, share: Float(random.unit()))
                let size = Float(random.range(0.1, 0.24))
                stone(spot.point(Float(random.range(-0.75, 0.75)) * spot.half, 0.01), size, flat: 0.28)
            }
            for side: Float in [-1, 1] where random.unit() < 0.8 * density {
                let share = Float(random.unit()), size = Float(random.range(0.12, 0.42))
                let half = Spot(from: a, to: b, share: share).half
                if let foot = ground(side * (half + size * 0.9 + Float(random.unit()) * 0.7), share) { stone(foot + SIMD3(0, size * 0.25, 0), size, flat: 0.7) }
            }
        case .trail, .track, .gravelPath, .meadow, .mud:
            if random.unit() < 0.35 * density {
                let share = Float(random.unit()), size = Float(random.range(0.08, 0.22)), side: Float = random.unit() < 0.5 ? -1 : 1
                let half = Spot(from: a, to: b, share: share).half
                if let foot = ground(side * (half + size + Float(random.unit()) * 0.5), share) { stone(foot + SIMD3(0, size * 0.25, 0), size, flat: 0.7) }
            }
        case .forestTrail:
            // A root: thin, crooked, from one side over the path, hardly higher than the ground.
            if random.unit() < 0.55 {
                let spot = Spot(from: a, to: b, share: Float(random.unit()))
                let side: Float = random.unit() < 0.5 ? -1 : 1
                let reach = Float(random.range(0.6, 1.9)), slant = Float(random.range(-0.5, 0.5))
                var last = spot.point(side * (spot.half + 0.35), -0.12)
                for step in 1...4 {
                    let t = Float(step) / 4
                    let next = spot.point(side * (spot.half + 0.35 - reach * spot.half * t), step == 4 ? -0.05 : 0.01)
                        + spot.forward * (slant * t + Float(random.range(-0.12, 0.12)))
                    mesh.addBeam(from: last, to: next, width: 0.09 - 0.045 * t, height: 0.07, paletteIndex: Index.trunk)
                    last = next
                }
            }
            for side: Float in [-1, 1] where random.unit() < 0.45 * density {
                // A fern: a flat star of fronds.
                let share = Float(random.unit())
                let half = Spot(from: a, to: b, share: share).half
                guard let foot = ground(side * (half + 0.5 + Float(random.unit()) * 1.6), share), !snowy else { continue }
                let size = Float(random.range(0.3, 0.6)), turn = Float(random.unit()) * 6
                for frond in 0..<5 {
                    let angle = turn + Float(frond) * 2 * .pi / 5
                    let out = SIMD3<Float>(cos(angle), 0, sin(angle)), across = SIMD3<Float>(-out.z, 0, out.x)
                    let middle = foot + out * size * 0.5 + SIMD3(0, size * 0.65, 0)
                    let colour = ObjectPalette.uv(frond % 2 == 0 ? Index.bush : Index.leaf)
                    mesh.addFlatTriangle(foot + SIMD3(0, 0.05, 0), middle - across * size * 0.16, middle + across * size * 0.16, uv: colour, awayFrom: foot - SIMD3(0, 3, 0))
                    mesh.addFlatTriangle(middle - across * size * 0.16, middle + across * size * 0.16, foot + out * size + SIMD3(0, size * 0.4, 0), uv: colour,
                                         awayFrom: foot - SIMD3(0, 3, 0))
                }
            }
            if index % 17 == 5, random.unit() < density {
                // A fallen log beside the path.
                let side: Float = random.unit() < 0.5 ? -1 : 1, reach = Float(random.range(1.2, 2.4))
                if let near = ground(side * (a.halfWidth + reach), 0), let far = ground(side * (a.halfWidth + reach + 1.5), 1) {
                    let d = far - near
                    mesh.addBeam(from: near + SIMD3(0, 0.14, 0), to: near + d * 1.3 + SIMD3(0, 0.14, 0), width: 0.32, height: 0.3, paletteIndex: Index.trunk)
                    mesh.addBeam(from: near + SIMD3(0, 0.14, 0) - simd_normalize(d) * 0.02, to: near + SIMD3(0, 0.14, 0), width: 0.24, height: 0.22, paletteIndex: Index.wallWood)
                }
            }
        case .boardwalk:
            for side: Float in [-1, 1] {
                let s = Spot(from: a, to: b, share: 0), e = Spot(from: a, to: b, share: 1)
                mesh.addBeam(from: s.point(side * s.half, 0), to: e.point(side * e.half, 0), width: 0.1, height: 0.12, paletteIndex: Index.balconyWood)
                mesh.addBeam(from: s.point(side * s.half * 0.8, -0.7), to: s.point(side * s.half * 0.8, -0.03), width: 0.12, height: 0.12, paletteIndex: Index.balconyWood)
            }
        case .asphalt, .gravel, .pavedPath, .sand: break
        }
        // A mark about every 150 m on the paths of the mountains and woods.
        if surface == .rocky || surface == .trail || surface == .forestTrail, index % 50 == 11 {
            let spot = Spot(from: a, to: b, share: 0)
            if let foot = ground(spot.half + 0.75, 0) {
                let top = foot + SIMD3(0, 0.5, 0)
                mesh.addRock(center: foot + SIMD3(0, 0.12, 0), scale: SIMD3(0.42, 0.5, 0.36), seed: random.next(), paletteA: Index.rock, paletteB: Index.rockDark)
                // Three stripes on a small plate that looks at the runner.
                for stripe in 0..<3 {
                    mesh.addOrientedBox(base: top + SIMD3(0, Float(stripe) * 0.07 - 0.02, 0) - spot.forward * 0.12, right: spot.right,
                                        forward: SIMD3(-spot.right.z, 0, spot.right.x), halfRight: 0.13, halfForward: 0.05, height: 0.07,
                                        paletteIndex: stripe == 1 ? Index.postWhite : Index.postRed)
                }
            }
        }
    }
}
