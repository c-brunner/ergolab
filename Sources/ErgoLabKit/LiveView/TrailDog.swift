// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The dog that some of the hikers have with them (`TrailWalkers`): it trots in front of them, steps aside with them and wags its tail while they wait.
public enum TrailDog {
    public static let looks = 3
    /// The meshes of one look: the frames of a trot, then two of standing with the tail to one side and to the other.
    public static let trot = 10, frames = 12
    /// Metres of one trot (both pairs of legs), and how far in front of the first hiker it goes.
    static let stride = 0.95, ahead = 1.7

    /// One of three groups has one. (From its number: the groups themselves stay the same.)
    public static func has(_ group: TrailWalkers.Group) -> Bool { group.number % 3 == 1 }
    public static func look(_ group: TrailWalkers.Group) -> Int { group.number / 3 % looks }

    /// Metres along the ride, metres to the right of the hikers' line (for them), which mesh of its look, and the turn towards the side (radians).
    public static func pose(_ group: TrailWalkers.Group, halfWidth: Double) -> (along: Double, across: Double, frame: Int, turn: Double) {
        let gait = TrailWalkers.gait(group, halfWidth: halfWidth), weave = group.walked * 0.45, side = min(0.32, max(halfWidth - 0.3, 0)) * (1 - group.aside)
        let across = side * sin(weave)
        guard gait.strides != nil else { return (group.along - ahead, across, trot + Int(group.age * 5) % 2, 0) }
        let gone = (group.walked + TrailWalkers.offset(group, halfWidth: halfWidth)) / stride
        return (group.along - ahead, across, Int((gone - gone.rounded(.down)) * Double(trot)) % trot, gait.turn + (group.aside == 0 ? atan(side * 0.45 * cos(weave)) : 0))
    }

    /// A dog of about 55 cm at the shoulder that looks along -z, its paws at y = 0.
    public static func mesh(frame: Int, look: Int) -> MeshData {
        typealias I = ObjectPalette.Index
        let coats = [(I.balconyWood, I.wallBeige), (I.tyre, I.shutterBrown), (I.wallBeige, I.balconyWood)], (coat, second) = coats[look % coats.count]
        var mesh = MeshData()
        let isTrot = frame < trot, a = Float(frame) / Float(trot) * 2 * .pi, bob: Float = isTrot ? 0.018 * abs(sin(a)) : 0
        func blob(_ c: SIMD3<Float>, _ r: SIMD3<Float>, _ along: SIMD3<Float>, _ colour: Int) {
            let axis = simd_normalize(along), right = SIMD3<Float>(1, 0, 0)
            mesh.addEllipsoid(center: c + SIMD3(0, bob, 0), radii: r, axisX: right, axisY: axis, axisZ: simd_normalize(simd_cross(right, axis)), sides: 9, rings: 7, paletteIndex: colour)
        }
        let ahead = SIMD3<Float>(0, 0, -1)
        // Chest, belly, hips.
        blob(SIMD3(0, 0.44, -0.17), SIMD3(0.115, 0.2, 0.145), ahead, coat)
        blob(SIMD3(0, 0.46, 0.06), SIMD3(0.095, 0.24, 0.11), ahead, coat)
        blob(SIMD3(0, 0.46, 0.24), SIMD3(0.1, 0.13, 0.12), ahead, coat)
        blob(SIMD3(0, 0.38, -0.25), SIMD3(0.075, 0.1, 0.09), ahead, second)
        // Neck, head, muzzle, ears, nose.
        blob(SIMD3(0, 0.58, -0.33), SIMD3(0.07, 0.14, 0.08), SIMD3(0, 0.75, -0.6), coat)
        blob(SIMD3(0, 0.69, -0.44), SIMD3(0.075, 0.1, 0.075), SIMD3(0, -0.15, -1), coat)
        blob(SIMD3(0, 0.66, -0.56), SIMD3(0.038, 0.085, 0.036), SIMD3(0, -0.12, -1), second)
        blob(SIMD3(0, 0.67, -0.64), SIMD3(0.017, 0.014, 0.014), ahead, I.tyre)
        for x: Float in [-1, 1] { blob(SIMD3(x * 0.072, 0.68, -0.4), SIMD3(0.018, 0.07, 0.035), SIMD3(x * 0.25, -1, 0.1), second) }
        // The collar.
        blob(SIMD3(0, 0.575, -0.327), SIMD3(0.077, 0.02, 0.087), SIMD3(0, 0.75, -0.6), I.flowerRed)
        // Legs: opposite corners swing together.
        for (n, corner) in [SIMD2<Float>(-0.07, -0.24), SIMD2(0.07, 0.27), SIMD2(0.07, -0.24), SIMD2(-0.07, 0.27)].enumerated() {
            let phase = a + (n < 2 ? 0 : .pi), swing: Float = isTrot ? 0.5 * sin(phase) : 0, lift: Float = isTrot ? 0.07 * max(0, cos(phase)) : 0, isFront = corner.y < 0
            let hip = SIMD3(corner.x, 0.4 + bob, corner.y), paw = SIMD3(corner.x, 0.03 + lift, corner.y - sin(swing) * 0.36), knee = (hip + paw) / 2 + SIMD3(0, 0, (isFront ? 0.03 : -0.045) + lift * 0.3)
            mesh.addCapsule(from: hip, to: knee, radius: isFront ? 0.043 : 0.058, sides: 7, paletteIndex: coat)
            mesh.addCapsule(from: knee, to: paw, radius: 0.028, sides: 7, paletteIndex: second)
            mesh.addEllipsoid(center: paw + SIMD3(0, -0.005, -0.02), radii: SIMD3(0.034, 0.025, 0.05), sides: 7, rings: 5, paletteIndex: second)
        }
        // The tail: up, and to the side when it wags.
        let wag: Float = isTrot ? 0.05 * sin(2 * a) : frame == trot ? 0.16 : -0.16, root = SIMD3<Float>(0, 0.52 + bob, 0.34), bend = root + SIMD3(wag * 0.4, 0.12, 0.12)
        mesh.addCapsule(from: root, to: bend, radius: 0.028, sides: 7, paletteIndex: coat)
        mesh.addCapsule(from: bend, to: bend + SIMD3(wag * 0.7, 0.14, 0.02), radius: 0.022, sides: 7, paletteIndex: second)
        return mesh
    }
}
