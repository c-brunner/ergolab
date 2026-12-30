// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Motorcycles and tractors with a trailer among the oncoming cars (`RoadTraffic`). Simple shapes of no make; they look along -z, their wheels at y = 0.
public enum RoadVehicles {
    public static let looks = 3
    /// The top speed of a tractor (m/s), less uphill.
    static func tractorSpeed(grade: Double) -> Double { grade > 0 ? max(8.3 / (1 + 7 * grade), 3.5) : 8.3 }
    /// From the middle of the tractor back to the middle of the trailer (m).
    public static let trailer = 5.1

    private typealias I = ObjectPalette.Index

    private static func wheel(_ mesh: inout MeshData, centre c: SIMD3<Float>, radius r: Float, half: Float, hub: Int) {
        let sides = 16, tyre = ObjectPalette.uv(I.tyre), metal = ObjectPalette.uv(hub)
        func rim(_ k: Int, _ r: Float, _ x: Float) -> SIMD3<Float> { let a = Float(k) / Float(sides) * 2 * .pi; return c + SIMD3(x, cos(a) * r, sin(a) * r) }
        for k in 0..<sides {
            mesh.addFlatQuad(rim(k, r, half), rim(k + 1, r, half), rim(k + 1, r, -half), rim(k, r, -half), uv: tyre, awayFrom: c)
            for x in [half, -half] {
                mesh.addFlatQuad(rim(k, r, x), rim(k + 1, r, x), rim(k + 1, r * 0.6, x), rim(k, r * 0.6, x), uv: tyre, awayFrom: c)
                mesh.addFlatTriangle(c + SIMD3(x * 0.8, 0, 0), rim(k, r * 0.6, x), rim(k + 1, r * 0.6, x), uv: metal, awayFrom: c)
            }
        }
    }
    private static func box(_ mesh: inout MeshData, _ low: SIMD3<Float>, _ high: SIMD3<Float>, _ colour: Int) {
        let c = (low + high) / 2
        mesh.addOrientedBox(base: SIMD3(c.x, low.y, c.z), right: SIMD3(1, 0, 0), forward: SIMD3(0, 0, -1), halfRight: (high.x - low.x) / 2, halfForward: (high.z - low.z) / 2, height: high.y - low.y, paletteIndex: colour)
    }

    // MARK: Turning wheels

    /// A wheel that is put on as an entity of its own: where its middle is, and its form.
    public struct Wheel: Sendable, Hashable {
        public var place: SIMD3<Float>, radius: Float, half: Float, hub: Int, isLugged: Bool
        /// Wheels with the same form share a mesh.
        public var form: Wheel { var form = self; form.place = .zero; return form }
    }
    public static let motorcycleWheels = [Wheel(place: SIMD3(0, 0.31, -0.74), radius: 0.31, half: 0.06, hub: I.metal, isLugged: false), Wheel(place: SIMD3(0, 0.31, 0.7), radius: 0.31, half: 0.085, hub: I.metal, isLugged: false)]
    public static func tractorWheels(look: Int) -> [Wheel] {
        let hub = [I.flowerYellow, I.frameWhite, I.metal][look % looks]
        return [Float(-0.85), 0.85].flatMap { x in [Wheel(place: SIMD3(x, 0.78, 0.85), radius: 0.78, half: 0.22, hub: hub, isLugged: true), Wheel(place: SIMD3(x * 0.92, 0.5, -1.2), radius: 0.5, half: 0.16, hub: hub, isLugged: true)] }
    }
    public static let trailerWheels = [Float(-0.92), 0.92].flatMap { x in [Float(-0.05), 0.85].map { Wheel(place: SIMD3(x, 0.42, $0), radius: 0.42, half: 0.13, hub: I.metal, isLugged: false) } }

    /// A wheel around its middle that shows that it turns: five dark holes in the hub, and lugs on the tyre of a tractor.
    public static func mesh(of wheel: Wheel) -> MeshData {
        var mesh = MeshData()
        let r = wheel.radius, half = wheel.half, dark = ObjectPalette.uv(I.tyre), hub = ObjectPalette.uv(wheel.hub)
        Self.wheel(&mesh, centre: .zero, radius: wheel.isLugged ? r * 0.965 : r, half: half, hub: wheel.hub)
        func at(_ angle: Float, _ r: Float, _ x: Float) -> SIMD3<Float> { SIMD3(x, cos(angle) * r, sin(angle) * r) }
        for side: Float in [-1, 1] {
            // (The hub is a flat cone: at its middle 0.8 of the way out, at its rim the whole way.)
            for k in 0..<5 {
                let a = Float(k) / 5 * 2 * .pi, x = side * (half + 0.004)
                mesh.addFlatQuad(at(a - 0.3, r * 0.27, x), at(a + 0.3, r * 0.27, x), at(a + 0.3, r * 0.52, x), at(a - 0.3, r * 0.52, x), uv: dark, awayFrom: .zero)
            }
            for k in 0..<8 { mesh.addFlatTriangle(SIMD3(side * (half + 0.012), 0, 0), at(Float(k) * .pi / 4, r * 0.18, side * half * 0.9), at(Float(k + 1) * .pi / 4, r * 0.18, side * half * 0.9), uv: hub, awayFrom: .zero) }
            if wheel.isLugged {
                for k in 0..<14 {
                    let a = (Float(k) + (side < 0 ? 0.5 : 0)) / 14 * 2 * .pi
                    mesh.addBeam(from: at(a, r * 0.975, side * half * 1.02), to: at(a + 0.16, r * 0.975, side * half * 0.05), width: r * 0.05, height: r * 0.07, paletteIndex: I.post)
                }
            }
        }
        return mesh
    }

    // MARK: Motorcycle

    public static let motorcycleLamp = SIMD3<Float>(0, 0.88, -0.74)
    /// The motorcycle with its rider, who leans forward a little.
    public static func motorcycle(look: Int, wheels: Bool = true) -> MeshData {
        var mesh = MeshData()
        let paint = [I.shutterRed, I.flowerBlue, I.post][look % looks], suit = [I.tyre, I.post, I.shutterBrown][look % looks], helmet = [I.frameWhite, I.flowerRed, I.flowerYellow][look % looks]
        if wheels { for one in motorcycleWheels { wheel(&mesh, centre: one.place, radius: one.radius, half: one.half, hub: one.hub) } }
        let ahead = SIMD3<Float>(0, 0, -1)
        func blob(_ c: SIMD3<Float>, _ r: SIMD3<Float>, _ along: SIMD3<Float>, _ colour: Int) {
            let axis = simd_normalize(along)
            mesh.addEllipsoid(center: c, radii: r, axisX: SIMD3(1, 0, 0), axisY: axis, axisZ: simd_normalize(simd_cross(SIMD3(1, 0, 0), axis)), sides: 12, rings: 8, paletteIndex: colour)
        }
        // Fork, swing arm, engine, exhaust.
        for x: Float in [-0.1, 0.1] {
            mesh.addCapsule(from: SIMD3(x, 0.31, -0.74), to: SIMD3(x, 0.92, -0.5), radius: 0.028, paletteIndex: I.metal)
            mesh.addCapsule(from: SIMD3(x * 1.1, 0.31, 0.7), to: SIMD3(x, 0.42, 0.12), radius: 0.035, paletteIndex: I.metal)
        }
        box(&mesh, SIMD3(-0.17, 0.24, -0.28), SIMD3(0.17, 0.62, 0.2), I.post)
        mesh.addCapsule(from: SIMD3(0.17, 0.33, 0.1), to: SIMD3(0.2, 0.45, 0.78), radius: 0.055, paletteIndex: I.metal)
        // Tank, seat, tail, mudguard, screen, handlebars, mirrors.
        blob(SIMD3(0, 0.8, -0.18), SIMD3(0.17, 0.32, 0.15), SIMD3(0, 0.15, -1), paint)
        blob(SIMD3(0, 0.78, 0.36), SIMD3(0.15, 0.4, 0.07), SIMD3(0, 0.12, 1), I.tyre)
        blob(SIMD3(0, 0.84, 0.72), SIMD3(0.1, 0.2, 0.06), SIMD3(0, 0.25, 1), paint)
        blob(SIMD3(0, 0.62, -0.8), SIMD3(0.08, 0.22, 0.05), SIMD3(0, 0.1, -1), paint)
        blob(SIMD3(0, 0.9, -0.58), SIMD3(0.17, 0.16, 0.17), ahead, paint)
        mesh.addFlatQuad(SIMD3(-0.15, 1.0, -0.66), SIMD3(0.15, 1.0, -0.66), SIMD3(0.11, 1.24, -0.5), SIMD3(-0.11, 1.24, -0.5), uv: ObjectPalette.uv(I.window), awayFrom: SIMD3(0, 1.0, 0))
        blob(motorcycleLamp + SIMD3(0, 0, 0.02), SIMD3(0.09, 0.03, 0.08), ahead, I.lampGlass)
        blob(SIMD3(0, 0.86, 0.91), SIMD3(0.07, 0.03, 0.035), SIMD3(0, 0, 1), I.postRed)
        for x: Float in [-1, 1] {
            mesh.addCapsule(from: SIMD3(0, 1.0, -0.46), to: SIMD3(x * 0.36, 1.03, -0.36), radius: 0.02, paletteIndex: I.metal)
            mesh.addCapsule(from: SIMD3(x * 0.3, 1.04, -0.38), to: SIMD3(x * 0.37, 1.2, -0.42), radius: 0.012, paletteIndex: I.tyre)
            blob(SIMD3(x * 0.38, 1.22, -0.42), SIMD3(0.07, 0.02, 0.045), ahead, I.tyre)
            // Leg and arm.
            let hip = SIMD3<Float>(x * 0.12, 0.9, 0.3), knee = SIMD3<Float>(x * 0.25, 0.78, -0.16), ankle = SIMD3<Float>(x * 0.23, 0.36, 0.12)
            mesh.addCapsule(from: hip, to: knee, radius: 0.085, sides: 10, paletteIndex: suit)
            mesh.addCapsule(from: knee, to: ankle, radius: 0.062, sides: 10, paletteIndex: suit)
            mesh.addCapsule(from: ankle + SIMD3(0, -0.05, 0.04), to: ankle + SIMD3(0, -0.06, -0.16), radius: 0.05, paletteIndex: I.tyre)
            let shoulder = SIMD3<Float>(x * 0.2, 1.38, 0.02), elbow = SIMD3<Float>(x * 0.36, 1.17, -0.14), hand = SIMD3<Float>(x * 0.33, 1.05, -0.37)
            mesh.addCapsule(from: shoulder, to: elbow, radius: 0.06, sides: 10, paletteIndex: suit)
            mesh.addCapsule(from: elbow, to: hand, radius: 0.047, sides: 10, paletteIndex: suit)
            blob(hand, SIMD3(0.045, 0.06, 0.045), ahead, I.tyre)
        }
        blob(SIMD3(0, 1.15, 0.17), SIMD3(0.19, 0.34, 0.14), SIMD3(0, 1, -0.45), suit)
        blob(SIMD3(0, 1.32, 0.06), SIMD3(0.23, 0.14, 0.13), SIMD3(0, 1, -0.4), suit)
        blob(SIMD3(0, 1.6, -0.06), SIMD3(0.125, 0.15, 0.145), ahead, helmet)
        blob(SIMD3(0, 1.6, -0.135), SIMD3(0.105, 0.075, 0.055), ahead, I.window)
        return mesh
    }

    /// How far a motorcycle leans into a bend (radians), from its speed (m/s) and the turn of the road (radians a metre).
    public static func lean(speed: Double, turn: Double) -> Float { Float(min(max(atan(speed * speed * turn / 9.81), -0.6), 0.6)) }

    /// Into the bend, for someone who rides towards the start of the route: the turn of the road over some metres.
    public static func lean(route: LocalRoute, along: Double, speed: Double) -> simd_quatf {
        let a = route.tangent(at: along + 8), b = route.tangent(at: along - 8), turn = asin(min(max(b.x * a.y - b.y * a.x, -1), 1)) / 16
        // (The road turns to the left with the ride: that is to the right for them.)
        return simd_quatf(angle: -lean(speed: speed, turn: turn), axis: [0, 0, 1])
    }

    // MARK: Tractor and trailer

    public static let tractorLamps = [SIMD3<Float>(-0.28, 1.12, -1.92), SIMD3<Float>(0.28, 1.12, -1.92)]
    public static func tractor(look: Int, wheels: Bool = true) -> MeshData {
        var mesh = MeshData()
        let paint = [I.shutterGreen, I.shutterRed, I.flowerBlue][look % looks]
        if wheels { for one in tractorWheels(look: look) { wheel(&mesh, centre: one.place, radius: one.radius, half: one.half, hub: one.hub) } }
        for x: Float in [-0.85, 0.85] {
            // Mudguard over the large wheel.
            for k in 0..<5 {
                func at(_ n: Int) -> SIMD3<Float> { let a = Float(n) / 5 * 2.3 - 1.25; return SIMD3(x, 0.78 + cos(a) * 0.88, 0.85 + sin(a) * 0.88) }
                mesh.addBeam(from: at(k), to: at(k + 1), width: 0.46, height: 0.04, paletteIndex: paint)
            }
        }
        // Axles and engine, bonnet, grille, lamps.
        box(&mesh, SIMD3(-0.62, 0.42, -1.28), SIMD3(0.62, 0.58, -1.12), I.post)
        box(&mesh, SIMD3(-0.7, 0.68, 0.72), SIMD3(0.7, 0.9, 0.98), I.post)
        box(&mesh, SIMD3(-0.3, 0.5, -1.75), SIMD3(0.3, 0.9, 1.15), I.post)
        box(&mesh, SIMD3(-0.4, 0.86, -1.88), SIMD3(0.4, 1.42, -0.35), paint)
        box(&mesh, SIMD3(-0.34, 0.92, -1.91), SIMD3(0.34, 1.34, -1.86), I.tyre)
        for lamp in tractorLamps { box(&mesh, lamp + SIMD3(-0.1, -0.07, 0), lamp + SIMD3(0.1, 0.07, 0.06), I.lampGlass) }
        mesh.addCapsule(from: SIMD3(0.44, 1.35, -0.75), to: SIMD3(0.44, 2.3, -0.75), radius: 0.045, paletteIndex: I.metal)
        // Cabin: a floor, four pillars, glass, a roof, and the driver behind the glass.
        box(&mesh, SIMD3(-0.62, 0.86, -0.35), SIMD3(0.62, 1.2, 1.15), paint)
        let low: [SIMD2<Float>] = [SIMD2(-0.6, -0.33), SIMD2(0.6, -0.33), SIMD2(0.6, 1.12), SIMD2(-0.6, 1.12)], high: [SIMD2<Float>] = [SIMD2(-0.55, -0.2), SIMD2(0.55, -0.2), SIMD2(0.55, 1.05), SIMD2(-0.55, 1.05)]
        let inside = SIMD3<Float>(0, 1.8, 0.4)
        for k in 0..<4 {
            let n = (k + 1) % 4, a = SIMD3(low[k].x, 1.2, low[k].y), b = SIMD3(low[n].x, 1.2, low[n].y), c = SIMD3(high[n].x, 2.42, high[n].y), d = SIMD3(high[k].x, 2.42, high[k].y)
            mesh.addFlatQuad(a, b, c, d, uv: ObjectPalette.uv(I.window), awayFrom: inside)
            mesh.addBeam(from: a, to: d, width: 0.08, height: 0.08, paletteIndex: paint)
        }
        box(&mesh, SIMD3(-0.68, 2.42, -0.38), SIMD3(0.68, 2.54, 1.18), I.frameWhite)
        for x: Float in [-0.62, 0.62] { box(&mesh, SIMD3(x - 0.07, 1.25, 1.24), SIMD3(x + 0.07, 1.4, 1.29), I.postRed) }
        // The hitch.
        mesh.addBeam(from: SIMD3(0, 0.6, 1.1), to: SIMD3(0, 0.6, 1.95), width: 0.1, height: 0.1, paletteIndex: I.post)
        return mesh
    }

    /// The trailer around its own middle: with bales of hay, with cut grass, or empty.
    public static func trailer(look: Int, wheels: Bool = true) -> MeshData {
        var mesh = MeshData()
        if wheels { for one in trailerWheels { wheel(&mesh, centre: one.place, radius: one.radius, half: one.half, hub: one.hub) } }
        mesh.addBeam(from: SIMD3(0, 0.6, -3.2), to: SIMD3(0, 0.78, -1.9), width: 0.1, height: 0.1, paletteIndex: I.post)
        box(&mesh, SIMD3(-0.95, 0.35, -0.12), SIMD3(0.95, 0.48, 0.92), I.post)
        box(&mesh, SIMD3(-1.1, 0.88, -2.05), SIMD3(1.1, 1.0, 2.05), I.post)
        let load = look % looks, boards: Float = load == 0 ? 0.25 : 0.7
        for x: Float in [-1.1, 1.06] { box(&mesh, SIMD3(x, 1.0, -2.05), SIMD3(x + 0.04, 1.0 + boards, 2.05), I.balconyWood) }
        for z: Float in [-2.05, 2.01] { box(&mesh, SIMD3(-1.1, 1.0, z), SIMD3(1.1, 1.0 + boards, z + 0.04), I.balconyWood) }
        for x: Float in [-0.9, 0.9] { box(&mesh, SIMD3(x - 0.08, 0.72, 2.05), SIMD3(x + 0.08, 0.86, 2.09), I.postRed) }
        if load == 0 {
            // Round bales on their sides, two rows and one on top.
            func bale(_ z: Float, _ y: Float) {
                let r: Float = 0.62, sides = 14, middle = SIMD3<Float>(0, y, z)
                func rim(_ k: Int, _ x: Float) -> SIMD3<Float> { let a = Float(k) / Float(sides) * 2 * .pi; return middle + SIMD3(x, cos(a) * r, sin(a) * r) }
                for k in 0..<sides {
                    mesh.addFlatQuad(rim(k, -0.98), rim(k + 1, -0.98), rim(k + 1, 0.98), rim(k, 0.98), uv: ObjectPalette.uv(k % 2 == 0 ? I.wallBeige : I.wallWood), awayFrom: middle)
                    for x: Float in [-0.98, 0.98] { mesh.addFlatTriangle(middle + SIMD3(x, 0, 0), rim(k, x), rim(k + 1, x), uv: ObjectPalette.uv(I.wallBeige), awayFrom: middle) }
                }
            }
            for z: Float in [-1.28, 0, 1.28] { bale(z, 1.62) }
            for z: Float in [-0.64, 0.64] { bale(z, 2.7) }
        } else if load == 1 {
            mesh.addEllipsoid(center: SIMD3(0, 1.5, 0), radii: SIMD3(1.0, 0.62, 1.95), sides: 14, rings: 8, paletteIndex: I.shutterGreen)
        }
        return mesh
    }
}
