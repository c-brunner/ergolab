// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// What the rider sees of the bike or of the own arms in the first-person view. The meshes are in the coordinates of the camera:
/// x right, y up, the view looks along -z. The app hangs them on the camera, so they stay in the same place on the screen.
public enum CockpitMesh {
    /// The drop handlebar with brake hoods, the stem, a bike computer, gloved hands on the hoods and the forearms in jersey sleeves: the same round
    /// shapes and shading as the figure seen from behind (`HumanParts`).
    public static func cycling() -> MeshData {
        var mesh = MeshData()
        typealias Index = ObjectPalette.Index
        func tube(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ radius: Float, _ colour: Int, sides: Int = 10) {
            mesh.addCapsule(from: a, to: b, radius: radius, sides: sides, paletteIndex: colour)
        }
        /// A rounded lump with its long axis along the view direction (a brake hood, the computer).
        func lump(_ centre: SIMD3<Float>, _ across: Float, _ along: Float, _ height: Float, _ colour: Int) {
            mesh.addEllipsoid(center: centre, radii: SIMD3<Float>(across, along, height), axisX: SIMD3<Float>(1, 0, 0), axisY: SIMD3<Float>(0, 0, -1),
                              axisZ: SIMD3<Float>(0, 1, 0), sides: 12, rings: 8, paletteIndex: colour)
        }
        // The bar tops sit about 20 degrees below the line of sight (the field of view is 30 degrees up and down).
        let barHeight: Float = -0.28, barDistance: Float = -0.78

        tube(SIMD3(-0.20, barHeight, barDistance), SIMD3(0.20, barHeight, barDistance), 0.0175, Index.tyre, sides: 12)          // bar tops
        tube(SIMD3(0, barHeight - 0.005, barDistance + 0.02), SIMD3(0, barHeight - 0.075, barDistance + 0.17), 0.026, Index.metal)   // stem
        lump(SIMD3(0, barHeight + 0.036, barDistance - 0.115), 0.034, 0.05, 0.014, Index.tyre)                                  // computer
        lump(SIMD3(0, barHeight + 0.049, barDistance - 0.115), 0.027, 0.038, 0.004, Index.window)                               // its screen
        for side: Float in [-1, 1] {
            let x = side * 0.20
            // Hoods and drops.
            tube(SIMD3(x, barHeight, barDistance), SIMD3(x, barHeight + 0.01, barDistance - 0.12), 0.0175, Index.tyre)
            tube(SIMD3(x, barHeight + 0.01, barDistance - 0.12), SIMD3(x, barHeight - 0.05, barDistance - 0.19), 0.0175, Index.tyre)
            tube(SIMD3(x, barHeight - 0.05, barDistance - 0.19), SIMD3(x, barHeight - 0.12, barDistance - 0.14), 0.0175, Index.tyre)
            tube(SIMD3(x, barHeight - 0.12, barDistance - 0.14), SIMD3(x, barHeight - 0.13, barDistance - 0.06), 0.0175, Index.tyre)
            lump(SIMD3(x, barHeight + 0.006, barDistance - 0.075), 0.028, 0.068, 0.032, Index.tyre)                              // brake hood
            tube(SIMD3(x, barHeight - 0.01, barDistance - 0.17), SIMD3(x, barHeight - 0.085, barDistance - 0.115), 0.0055, Index.metal, sides: 6)   // brake lever
            // The rider's arm: out of the view below, the forearm comes up to the wrist behind the hood; the glove lies over the hood.
            let shoulder = SIMD3<Float>(x * 1.30, barHeight - 0.34, barDistance + 0.50)
            let elbow = SIMD3<Float>(x * 1.25, barHeight - 0.20, barDistance + 0.34)
            let wrist = SIMD3<Float>(x, barHeight + 0.085, barDistance + 0.03)
            HumanParts.arm(&mesh, shoulder: shoulder, elbow: elbow, wrist: wrist, sleeve: Index.jersey, sleeveReach: 0.55)
            HumanParts.hand(&mesh, wrist: wrist, along: SIMD3<Float>(0, -0.15, -1), across: SIMD3<Float>(1, 0, 0), curl: SIMD3<Float>(0, -1, 0), colour: Index.tyre)
        }
        return mesh
    }

    /// The runner's own arms swinging into view at the lower corners (the same round arms, sleeves and hands as the figure); `phase` in strides.
    public static func running(phase: Double) -> MeshData {
        var mesh = MeshData()
        typealias Index = ObjectPalette.Index
        let turn = Float(phase - phase.rounded(.down)) * 2 * .pi
        for (side, opposite) in [(Float(1), turn + .pi), (Float(-1), turn)] {
            let swing = sin(opposite)                                           // -1 arm back, +1 arm forward
            let shoulder = SIMD3<Float>(side * 0.30, -0.85, 0.05)
            let elbow = SIMD3<Float>(side * 0.27, -0.50, -0.20 - 0.10 * swing)
            let wrist = SIMD3<Float>(side * 0.22, -0.30 + 0.08 * max(0, swing), -0.60 - 0.25 * swing)
            HumanParts.arm(&mesh, shoulder: shoulder, elbow: elbow, wrist: wrist, sleeve: Index.jersey, sleeveReach: 0.5)
            if side < 0 {
                mesh.addCapsule(from: wrist + (elbow - wrist) * 0.12, to: wrist + (elbow - wrist) * 0.24, radius: 0.036, sides: 10, paletteIndex: Index.tyre,
                                rounded: false)                                                                         // watch
            }
            HumanParts.hand(&mesh, wrist: wrist, along: SIMD3<Float>(0, 0.02, -0.09), across: SIMD3<Float>(0, 1, 0), curl: SIMD3<Float>(-side, 0, 0), colour: Index.skin)
        }
        return mesh
    }
}
