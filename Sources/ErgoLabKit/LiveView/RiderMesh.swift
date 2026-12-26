// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// A cyclist on a road bike: round frame tubes, tyres, a rider with rounded limbs, a face, a helmet and clothes (see `HumanParts`), in the
/// object palette with smooth normals (the scene shades it by the direction of each face). It looks along -z (north at heading 0), x is
/// to the right, y up; the origin is on the ground between the wheels.
public enum RiderMesh {
    public static let wheelRadius: Float = 0.335
    /// Where the wheel axles are, relative to the origin (x = 0, y up, z towards the rear).
    public static let rearAxle = SIMD3<Float>(0, wheelRadius, 0.5)
    public static let frontAxle = SIMD3<Float>(0, wheelRadius, -0.5)

    /// One wheel around its own axle (the origin), in the y-z plane: a round tyre, the rim, 16 spokes and the hub. Spin it around x.
    public static func wheel() -> MeshData {
        var mesh = MeshData()
        typealias Index = ObjectPalette.Index
        let axis = SIMD3<Float>(1, 0, 0)
        mesh.addRing(center: SIMD3<Float>(0, 0, 0), axis: axis, radius: wheelRadius - 0.026, tube: SIMD2<Float>(0.026, 0.017), segments: 36, sides: 8,
                     paletteIndex: Index.tyre)
        mesh.addRing(center: SIMD3<Float>(0, 0, 0), axis: axis, radius: wheelRadius - 0.050, tube: SIMD2<Float>(0.012, 0.010), segments: 36, sides: 6,
                     paletteIndex: Index.metal)
        for i in 0..<16 {
            let angle = Float(i) / 16 * 2 * .pi
            let offset: Float = i % 2 == 0 ? 0.008 : -0.008
            let hub = SIMD3<Float>(offset, cos(angle) * 0.02, sin(angle) * 0.02)
            let rim = SIMD3<Float>(0, cos(angle) * (wheelRadius - 0.058), sin(angle) * (wheelRadius - 0.058))
            mesh.addCapsule(from: hub, to: rim, radius: 0.0035, sides: 4, paletteIndex: Index.metal, rounded: false)
        }
        mesh.addCapsule(from: SIMD3<Float>(-0.045, 0, 0), to: SIMD3<Float>(0.045, 0, 0), radius: 0.018, sides: 10, paletteIndex: Index.metal)
        return mesh
    }

    /// `crankAngle` (radians, 0 = right pedal forward at the level of the bottom bracket) sets the leg pose.
    /// With `withWheels: false` the wheels are left out, so that the app can spin them as separate parts.
    public static func build(crankAngle: Float = -0.35, withWheels: Bool = true) -> MeshData {
        var mesh = MeshData()
        typealias Index = ObjectPalette.Index

        /// x = right, y = up, f = forward (towards the front wheel).
        func point(_ x: Float, _ y: Float, _ f: Float) -> SIMD3<Float> { SIMD3(x, y, -f) }
        func bar(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ width: Float, _ height: Float, _ colour: Int) {
            mesh.addBeam(from: a, to: b, width: width, height: height, paletteIndex: colour)
        }
        func tube(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ radius: Float, _ colour: Int, sides: Int = 8) {
            mesh.addCapsule(from: a, to: b, radius: radius, sides: sides, paletteIndex: colour)
        }
        /// A rounded lump (a saddle, a brake hood): radii across, along the bike and up.
        func lump(_ centre: SIMD3<Float>, _ across: Float, _ along: Float, _ height: Float, _ colour: Int) {
            mesh.addEllipsoid(center: centre, radii: SIMD3<Float>(across, along, height), axisX: SIMD3<Float>(1, 0, 0), axisY: SIMD3<Float>(0, 0, -1),
                              axisZ: SIMD3<Float>(0, 1, 0), sides: 10, rings: 6, paletteIndex: colour)
        }

        // Key points of the bike (the frame is in the middle plane, x = 0).
        let axleHeight = wheelRadius
        let rearAxle = point(0, axleHeight, -0.5), frontAxle = point(0, axleHeight, 0.5)
        let bottomBracket = point(0, 0.29, 0)
        let seatTop = point(0, 0.90, -0.13)
        let headTop = point(0, 0.90, 0.40), headBottom = point(0, 0.70, 0.46)

        // Wheels (the app leaves them out and spins them as separate parts).
        if withWheels {
            mesh.append(wheel().translated(by: rearAxle))
            mesh.append(wheel().translated(by: frontAxle))
        }

        // Frame, fork (two blades), stem, drop handlebar with hoods, saddle, bottle.
        tube(bottomBracket, seatTop, 0.020, Index.frame)
        tube(bottomBracket, headBottom, 0.028, Index.frame)
        tube(seatTop, headTop, 0.020, Index.frame)
        tube(headTop, headBottom, 0.026, Index.frame)
        for side: Float in [-1, 1] {
            tube(rearAxle + SIMD3<Float>(side * 0.025, 0, 0), bottomBracket + SIMD3<Float>(side * 0.015, 0, 0), 0.012, Index.frame, sides: 6)
            tube(rearAxle + SIMD3<Float>(side * 0.025, 0, 0), seatTop + SIMD3<Float>(side * 0.01, 0, 0), 0.010, Index.frame, sides: 6)
            tube(headBottom + SIMD3<Float>(side * 0.04, 0, 0), frontAxle + SIMD3<Float>(side * 0.04, 0, 0), 0.014, Index.metal, sides: 6)
        }
        bar(headBottom - SIMD3<Float>(0.04, 0, 0), headBottom + SIMD3<Float>(0.04, 0, 0), 0.04, 0.03, Index.metal)       // fork crown
        let stem = point(0, 0.95, 0.46)
        tube(headTop, stem, 0.018, Index.metal)
        tube(point(-0.20, 0.93, 0.47), point(0.20, 0.93, 0.47), 0.013, Index.tyre)                                        // bar tops
        for side: Float in [-1, 1] {
            let x = side * 0.20
            tube(point(x, 0.93, 0.47), point(x, 0.94, 0.56), 0.013, Index.tyre, sides: 6)
            tube(point(x, 0.94, 0.56), point(x, 0.88, 0.62), 0.013, Index.tyre, sides: 6)
            tube(point(x, 0.88, 0.62), point(x, 0.81, 0.57), 0.013, Index.tyre, sides: 6)
            tube(point(x, 0.81, 0.57), point(x, 0.80, 0.49), 0.013, Index.tyre, sides: 6)
            lump(point(x, 0.942, 0.545), 0.026, 0.055, 0.030, Index.tyre)                                                 // brake hood
            tube(point(x, 0.93, 0.58), point(x, 0.84, 0.60), 0.005, Index.metal, sides: 5)                                // brake lever
        }
        lump(point(0, 0.968, 0.53), 0.030, 0.035, 0.012, Index.tyre)                                                      // bike computer
        lump(point(0, 0.972, -0.12), 0.066, 0.150, 0.028, Index.tyre)                                                     // saddle
        tube(seatTop, point(0, 0.95, -0.13), 0.012, Index.metal)
        tube(point(0, 0.49, 0.036), point(0, 0.69, -0.006), 0.034, Index.postRed)                                         // bottle
        tube(point(0, 0.485, 0.037), point(0, 0.55, 0.026), 0.037, Index.metal, sides: 8)                                 // bottle cage

        // Drivetrain: chainring, cassette, chain, derailleur.
        mesh.addRing(center: bottomBracket + SIMD3<Float>(0.075, 0, 0), axis: SIMD3<Float>(1, 0, 0), radius: 0.085, tube: SIMD2<Float>(0.012, 0.004),
                     segments: 20, sides: 4, paletteIndex: Index.metal)
        mesh.addRing(center: rearAxle + SIMD3<Float>(0.05, 0, 0), axis: SIMD3<Float>(1, 0, 0), radius: 0.04, tube: SIMD2<Float>(0.012, 0.008),
                     segments: 14, sides: 4, paletteIndex: Index.metal)
        tube(bottomBracket + SIMD3<Float>(0.075, 0.09, 0), rearAxle + SIMD3<Float>(0.05, 0.05, 0), 0.004, Index.tyre, sides: 4)
        tube(bottomBracket + SIMD3<Float>(0.075, -0.09, 0), rearAxle + SIMD3<Float>(0.05, -0.05, 0), 0.004, Index.tyre, sides: 4)
        tube(rearAxle + SIMD3<Float>(0.05, -0.01, 0), rearAxle + SIMD3<Float>(0.05, -0.12, -0.03), 0.010, Index.metal, sides: 6)

        // Pedals: the right one at the crank angle, the left one opposite, with platforms.
        let crank: Float = 0.17
        func pedal(_ side: Float, _ angle: Float) -> SIMD3<Float> {
            point(side * 0.11, 0.29 + sin(angle) * crank, cos(angle) * crank)
        }
        let rightPedal = pedal(1, crankAngle), leftPedal = pedal(-1, crankAngle + .pi)
        tube(bottomBracket + SIMD3<Float>(0.06, 0, 0), rightPedal, 0.012, Index.metal, sides: 6)
        tube(bottomBracket - SIMD3<Float>(0.06, 0, 0), leftPedal, 0.012, Index.metal, sides: 6)
        for pedalPoint in [rightPedal, leftPedal] {
            bar(pedalPoint + SIMD3<Float>(0, 0, 0.055), pedalPoint - SIMD3<Float>(0, 0, 0.055), 0.07, 0.025, Index.tyre)
        }

        // Rider: legs with a two-bone knee, torso leaning forward, arms to the bars, head with helmet.
        let hipHeight: Float = 1.0, hipForward: Float = -0.13
        func leg(side: Float, foot: SIMD3<Float>) {
            let hip = point(side * 0.085, hipHeight, hipForward)
            let ankle = foot + SIMD3<Float>(0, 0.07, 0)
            let d = ankle - hip
            let distance = max(simd_length(d), 0.1)
            let thigh: Float = 0.44, shin: Float = 0.43
            let along = min(max((thigh * thigh - shin * shin + distance * distance) / (2 * distance), 0), thigh)
            let lift = max(thigh * thigh - along * along, 0).squareRoot()
            // The knee points forward: perpendicular to the leg, in the plane of the bike (forward is -z).
            var sideways = simd_normalize(SIMD3<Float>(0, d.z, -d.y))
            if sideways.z > 0 { sideways = -sideways }
            let knee = hip + d / distance * along + sideways * lift
            HumanParts.leg(&mesh, hip: hip, knee: knee, ankle: ankle, shorts: Index.shorts, shortsReach: 0.62)
            HumanParts.shoe(&mesh, ankle: ankle, forward: SIMD3<Float>(0, -0.06, -1), soleDrop: 0.07, upper: Index.tyre, sole: Index.postWhite,
                            strap: Index.metal)
        }
        leg(side: 1, foot: rightPedal)
        leg(side: -1, foot: leftPedal)

        let torso = HumanParts.torso(&mesh, hip: point(0, hipHeight + 0.01, hipForward), neck: point(0, 1.355, 0.27), jersey: Index.jersey, shorts: Index.shorts)
        let headCentre = point(0, 1.53, 0.35)
        HumanParts.neck(&mesh, from: torso.point(1.0), to: headCentre + SIMD3<Float>(0, -0.07, 0.02))
        for side: Float in [-1, 1] {
            let shoulder = torso.shoulder(side)
            let grip = point(side * 0.20, 0.955, 0.53)
            let wrist = grip + point(0, 0.045, -0.075)
            let elbow = (shoulder + wrist) / 2 + SIMD3<Float>(side * 0.04, -0.05, 0)
            HumanParts.arm(&mesh, shoulder: shoulder, elbow: elbow, wrist: wrist, sleeve: Index.jersey, sleeveReach: 0.62)
            HumanParts.hand(&mesh, wrist: wrist, along: grip - wrist, across: SIMD3<Float>(1, 0, 0), curl: SIMD3<Float>(0, -1, 0), colour: Index.tyre)
        }
        // The back of the jersey: three pockets in a row.
        for offset: Float in [-0.085, 0, 0.085] {
            let centre = torso.point(0.26) - torso.belly * 0.108 + torso.right * offset
            mesh.addEllipsoid(center: centre, radii: SIMD3<Float>(0.036, 0.012, 0.034), axisX: torso.right, axisY: -torso.belly, axisZ: torso.spine,
                              sides: 8, rings: 4, paletteIndex: Index.postWhite)
        }
        HumanParts.head(&mesh, centre: headCentre, forward: SIMD3<Float>(0, -0.25, -1), up: SIMD3<Float>(0, 1, 0), gear: .helmet, gearColour: Index.helmet)
        return mesh
    }
}

extension MeshData {
    /// The same mesh moved by `offset`.
    func translated(by offset: SIMD3<Float>) -> MeshData {
        var moved = self
        moved.positions = moved.positions.map { $0 + offset }
        return moved
    }
}
