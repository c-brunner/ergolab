// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A runner with rounded limbs, shorts, a singlet with a race bib, shoes, hands, a face and a cap with sunglasses (see `HumanParts`), in the
/// object palette with smooth normals. It looks along -z, x is to the right, y up; the origin is on the ground between the feet. One call
/// gives one pose of the stride; `phase` is in strides (one stride is two steps; the phase may grow without limit).
public enum RunnerMesh {
    public static func build(phase: Double) -> MeshData {
        var mesh = MeshData()
        typealias Index = ObjectPalette.Index
        let turn = Float(phase - phase.rounded(.down)) * 2 * .pi

        /// x = right, y = up, f = forward.
        func point(_ x: Float, _ y: Float, _ f: Float) -> SIMD3<Float> { SIMD3(x, y, -f) }

        // Leg angles: the thigh swings 0.55 rad either way, the knee bends most while the leg swings forward.
        func legPose(_ angle: Float) -> (knee: SIMD2<Float>, ankle: SIMD2<Float>) {      // (forward, up) from the hip
            let thigh = 0.55 * sin(angle)
            let bend = 0.25 + 0.95 * pow(max(0, cos(angle)), 1.5)
            let shin = thigh - bend
            let knee = SIMD2<Float>(0.43 * sin(thigh), -0.43 * cos(thigh))
            let ankle = knee + SIMD2<Float>(0.42 * sin(shin), -0.42 * cos(shin))
            return (knee, ankle)
        }
        let right = legPose(turn), left = legPose(turn + .pi)
        // The body bobs: the hip is where the lower foot just touches the ground.
        let hipHeight: Float = 0.08 - min(right.ankle.y, left.ankle.y)

        for (side, pose) in [(Float(1), right), (Float(-1), left)] {
            let hip = point(side * 0.085, hipHeight, 0)
            let knee = point(side * 0.085, hipHeight + pose.knee.y, pose.knee.x)
            let ankle = point(side * 0.085, hipHeight + pose.ankle.y, pose.ankle.x)
            HumanParts.leg(&mesh, hip: hip, knee: knee, ankle: ankle, shorts: Index.shorts, shortsReach: 0.45)
            // The toes follow the shin a little: down when the foot pushes off behind, up when it reaches forward.
            let shinDirection = ankle - knee
            let toeLift = min(max(-shinDirection.z * 0.5, -0.15), 0.40)
            HumanParts.shoe(&mesh, ankle: ankle, forward: SIMD3<Float>(0, toeLift, -1), soleDrop: 0.08, upper: Index.postRed, sole: Index.postWhite,
                            strap: Index.postWhite)
        }

        // Torso: waist, chest, shoulders; singlet; a race bib on the back; head with cap and sunglasses.
        let shoulderHeight = hipHeight + 0.58
        let torso = HumanParts.torso(&mesh, hip: point(0, hipHeight, 0), neck: point(0, shoulderHeight, 0.08), jersey: Index.jersey, shorts: Index.shorts)
        let headCentre = point(0, shoulderHeight + 0.20, 0.11)
        HumanParts.neck(&mesh, from: torso.point(1.0), to: headCentre + SIMD3<Float>(0, -0.07, -0.01))
        HumanParts.head(&mesh, centre: headCentre, forward: SIMD3<Float>(0, -0.05, -1), up: SIMD3<Float>(0, 1, 0), gear: .cap, gearColour: Index.postRed)

        // The race bib on the back of the singlet, just off its surface.
        let bibMiddle = torso.point(0.50) - torso.belly * 0.122
        let bibAcross = torso.right * 0.085, bibUp = torso.spine * 0.085
        mesh.addFlatQuad(bibMiddle - bibAcross - bibUp, bibMiddle + bibAcross - bibUp, bibMiddle + bibAcross + bibUp, bibMiddle - bibAcross + bibUp,
                         uv: ObjectPalette.uv(Index.postWhite), awayFrom: bibMiddle + torso.belly)

        // Arms swing against the legs, the elbows stay bent.
        for (side, opposite) in [(Float(1), turn + .pi), (Float(-1), turn)] {
            let swing = 0.5 * sin(opposite)
            let shoulder = torso.shoulder(side)
            let elbow = shoulder + point(0, -0.28 * cos(swing), 0.28 * sin(swing))
            let forearm = swing + 1.45
            let wrist = elbow + point(0, -0.26 * cos(forearm), 0.26 * sin(forearm))
            HumanParts.arm(&mesh, shoulder: shoulder, elbow: elbow, wrist: wrist, sleeve: Index.jersey, sleeveReach: 0.45)
            if side < 0 {
                mesh.addCapsule(from: wrist + (elbow - wrist) * 0.12, to: wrist + (elbow - wrist) * 0.24, radius: 0.034, sides: 8, paletteIndex: Index.tyre,
                                rounded: false)                                                                         // watch
            }
            HumanParts.hand(&mesh, wrist: wrist, along: wrist - elbow, across: SIMD3<Float>(0, 1, 0), curl: SIMD3<Float>(-side, 0, 0), colour: Index.skin)
        }
        return mesh
    }
}
