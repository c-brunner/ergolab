// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The light of the bike by night and in tunnels: a beam on the road ahead, as a see-through surface like `LampLight`, and a red light at the back.
public enum BikeLight {
    /// How far the beam reaches, where it starts in front of the middle of the bike, and half of its width at most (m).
    public static let reach = 34.0, start = 1.2
    static let halfWidth = 5.0
    /// The surface is made for this many metres more than the beam, so it has to be made anew only from time to time; the picture slides along it.
    public static let spare = 30.0
    public static let columns = 64, rows = 128
    public static let colour = SIMD3<Float>(1, 0.97, 0.88), tail = SIMD3<Float>(1, 0.09, 0.05)
    /// Where the red light is on the bike (`RiderMesh`: x to the right, y up, z to the back).
    public static let tailPlace = SIMD3<Float>(0, 0.84, 0.27)

    /// White with the beam as its opacity: the last row is nearest to the bike (`uv.y` = 0 is the bottom of a picture).
    public static func pixels() -> [UInt8] { pixels(reach: reach, halfWidth: halfWidth, strength: 0.24, narrow: 0.5) }
    /// `narrow`: half the width of the beam where it begins (m).
    static func pixels(reach: Double, halfWidth: Double, strength: Float, narrow: Float) -> [UInt8] {
        var pixels: [UInt8] = []
        for row in 0..<rows {
            let d = (1 - (Float(row) + 0.5) / Float(rows)) * Float(reach)
            for column in 0..<columns {
                let x = ((Float(column) + 0.5) / Float(columns) * 2 - 1) * Float(halfWidth), wide = narrow + 0.085 * d, side = x / wide
                // Brightest a few metres ahead, with a soft end; a little stray light beside the beam.
                let along = min(d / 4, 1) * pow(max(1 - d / Float(reach), 0), 1.3)
                let across = 0.9 * exp(-side * side) + 0.1 * exp(-side * side / 5)
                let edge = min(max((Float(halfWidth) - abs(x)) / 1.2, 0), 1)
                pixels += [255, 255, 255, UInt8(min(strength * along * across * edge, 1) * 255)]
            }
        }
        return pixels
    }

    /// The surface from `from` (m along the route) on; `uv.x` across the beam, `uv.y` metres from there divided by `reach`.
    public static func mesh(from: Double, route: LocalRoute, surfaces: RouteSurfaces, levels: RoadLevels, heightAt: (_ east: Double, _ north: Double) -> Double?) -> MeshData {
        var mesh = MeshData()
        let sections = LampLight.sections(from: from, to: min(from + reach + spare, route.totalMeters), route: route, surfaces: surfaces, levels: levels, inTunnels: true,
                                          beside: { surfaces.width(at: $0) / 2 + 4 }, heightAt: heightAt)
        LampLight.join(sections, into: &mesh) { s, lateral, _ in
            SIMD2(Float(0.5 + (lateral - surfaces.ridingOffset(at: s)) / (2 * halfWidth)), Float((s - from) / reach))
        } shows: { uvs in uvs.contains { $0.x > 0 } && uvs.contains { $0.x < 1 } }
        return mesh
    }

    /// The glow of the red light: an upright surface across the bike, for the right half of `LampLight.pixels`.
    public static func tailMesh() -> MeshData {
        var mesh = MeshData()
        let size: Float = 0.26, c = tailPlace
        mesh.addTexturedQuad(c + SIMD3(-size, -size, 0), c + SIMD3(size, -size, 0), c + SIMD3(size, size, 0), c + SIMD3(-size, size, 0),
                             uvA: SIMD2(0.5, 0), uvB: SIMD2(1, 0), uvC: SIMD2(1, 1), uvD: SIMD2(0.5, 1), awayFrom: c - SIMD3(0, 0, 1))
        return mesh
    }
}
