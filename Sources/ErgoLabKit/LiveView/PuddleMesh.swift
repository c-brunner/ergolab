// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Puddles on the ride's own way when it rains (on mud always), as flat pieces of a mesh of their own: in the texture of the way, which repeats every
/// 12 m, the same puddle would come round again and again. They show the colour of the sky (`colour`), or the sky itself where water mirrors it.
public enum PuddleMesh {
    /// Steeper than this along the way (m per m) the water runs off.
    static let steepest: Float = 0.10
    /// Metres above the ribbon.
    static let lift: Float = 0.012

    /// Puddles in 3 m of the way, on average, where they are common.
    static func share(_ surface: RoadSurface, wet: Bool) -> Double {
        switch surface {
        case .mud: return wet ? 2 : 0.8
        case .track, .trail: return wet ? 1.6 : 0
        case .meadow, .forestTrail: return wet ? 1.1 : 0
        case .gravelPath, .rocky: return wet ? 0.5 : 0
        // (Sand drinks the water, planks let it through; the shine of a wet road is a matter of its material.)
        case .sand, .boardwalk, .pavedPath, .asphalt, .gravel: return 0
        }
    }

    /// The sky as still water shows it from the saddle: the lower sky, darkened, with some of the ground's brown.
    public static func colour(horizon: SIMD3<Float>, light: Float) -> SIMD3<Float> {
        mix(horizon * 0.82, rgb(96, 80, 62) * light, 0.25)
    }

    /// The puddles of one 3 m piece of the way. They keep to its low places: the ruts of a track, anywhere on a path; more of them in some
    /// stretches than in others.
    public static func add(surface: RoadSurface, from a: RoadStation, to b: RoadStation, index: Int, seed: UInt64, wet: Bool, into mesh: inout MeshData) {
        let share = share(surface, wet: wet)
        let d = b.center - a.center, run = simd_length(SIMD2(d.x, d.z))
        guard share > 0, run > 1, abs(d.y) / run < steepest else { return }
        let stretch = Double(smoothstep(0.35, 0.65, ValueNoise.noise(Double(index) / 9, 0.5, seed: seed &+ 5)))
        let flat = Double(1 - abs(d.y) / run / steepest)
        var random = DeterministicRandom(seed: DeterministicRandom.seed(index, 29, seed &+ 43))
        for _ in 0..<2 where random.unit() < share / 2 * (0.45 + 1.1 * stretch) * (0.4 + 0.6 * flat) {
            // (All of it lies within the piece: the next one may bend away.)
            let along = Float(random.range(0.35, min(1.3, Double(run) * 0.45)))
            let center = Float(random.range(Double(along / run), Double(1 - along / run)))
            let half = min(a.halfWidth, b.halfWidth)
            let isRut = surface == .track || surface == .meadow
            let across = min(Float(random.range(0.18, 0.4)), half * (isRut ? 0.24 : 0.42))
            let side: Float = random.unit() < 0.5 ? -1 : 1
            let place = isRut ? side * half * Float(random.range(0.4, 0.52)) : Float(random.range(-0.45, 0.45)) * half
            let spot = TrailMesh.Spot(from: a, to: b, share: center)
            func point(_ angle: Float, _ size: Float) -> SIMD3<Float> {
                spot.point(place + cos(angle) * across * size, lift) + spot.forward * (sin(angle) * along * size)
            }
            let corners = 11, turn = Float(random.unit()) * 2 * .pi
            let sizes = (0..<corners).map { _ in Float(random.range(0.7, 1)) }
            let middle = spot.point(place, lift), below = middle - SIMD3<Float>(0, 5, 0)
            let water = ObjectPalette.uv(ObjectPalette.Index.puddle), rim = ObjectPalette.uv(ObjectPalette.Index.wetEarth)
            for i in 0..<corners {
                let j = (i + 1) % corners
                let u = turn + Float(i) / Float(corners) * 2 * .pi, v = turn + Float(i + 1) / Float(corners) * 2 * .pi
                let inner = (point(u, sizes[i] * 0.86), point(v, sizes[j] * 0.86)), outer = (point(u, sizes[i]), point(v, sizes[j]))
                mesh.addFlatTriangle(middle, inner.0, inner.1, uv: water, awayFrom: below)
                mesh.addFlatTriangle(inner.0, outer.0, outer.1, uv: rim, awayFrom: below)
                mesh.addFlatTriangle(inner.0, outer.1, inner.1, uv: rim, awayFrom: below)
            }
        }
    }
}
