// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The other cyclists that come towards the rider (`RoadTraffic`): the figure of the rider in other colours.
public enum RoadCyclist {
    public static let looks = 3, frames = 10
    /// Metres of a turn of the pedals, and the speed from which they only roll (m/s).
    static let gear = 5.2, rolls = 10.0
    static let flat = 7.6, fastest = 13.5

    /// The speed on a road that climbs by `grade` (metres a metre, in the direction of travel).
    public static func speed(grade: Double) -> Double { grade > 0 ? max(flat / (1 + 15 * grade), 2.2) : min(flat - 55 * grade, fastest) }

    /// Which frame of the legs is seen after so many turns of the pedals.
    public static func frame(turns: Double) -> Int { RiderMotion.frameIndex(phase: turns, frames: frames) }

    /// The cyclist without wheels (`RiderMesh.wheel`).
    public static func mesh(frame: Int, look: Int) -> MeshData {
        typealias I = ObjectPalette.Index
        let clothes = [[I.jersey: I.flowerYellow, I.shorts: I.tyre, I.helmet: I.frameWhite, I.frame: I.shutterRed], [I.jersey: I.flowerBlue, I.shorts: I.post, I.helmet: I.tyre, I.frame: I.frameWhite],
                       [I.jersey: I.frameWhite, I.shorts: I.shutterGreen, I.helmet: I.flowerRed, I.frame: I.tyre]][look % looks]
        var mesh = RiderMesh.build(crankAngle: RiderMotion.crankAngle(phase: (Double(frame) + 0.5) / Double(frames)), withWheels: false)
        let changes = clothes.map { (from: ObjectPalette.uv($0.key), to: ObjectPalette.uv($0.value)) }
        for index in mesh.uvs.indices { if let change = changes.first(where: { abs($0.from.x - mesh.uvs[index].x) < 1e-5 }) { mesh.uvs[index].x = change.to.x } }
        return mesh
    }
}
