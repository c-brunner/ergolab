// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The lights of the airliners by night: red on the left wing, green on the right, white at the tail, and a white double flash. They fly as by day
/// (`HighFlight`); only their lights are seen.
public enum AircraftLights {
    public enum Lamp: Int, CaseIterable, Sendable { case left, right, tail, flash }

    public static func show(sunElevation: Double, sky: SkyConditions) -> Bool { sunElevation < -3 && sky.cloudCover < 0.85 && !sky.hasObjectHaze }
    /// They come out with the first stars.
    public static func strength(sunElevation: Double) -> Float { smoothstep(3, 9, Float(-sunElevation)) }
    public static func colour(_ lamp: Lamp) -> SIMD3<Float> {
        switch lamp { case .left: SIMD3(1, 0.22, 0.16); case .right: SIMD3(0.25, 1, 0.45); case .tail, .flash: SIMD3(1, 1, 0.96) }
    }
    /// Half the size of the shine as an angle: like a bright star, the flash like a planet.
    static func size(_ lamp: Lamp) -> Float { lamp == .flash ? 0.013 : 0.0065 }

    /// An upright surface that looks along +z, 1 m away, for `RoadTraffic.shine`.
    public static func mesh(_ lamp: Lamp) -> MeshData {
        var mesh = MeshData()
        let r = size(lamp)
        mesh.addTexturedQuad(SIMD3(-r, -r, 0), SIMD3(r, -r, 0), SIMD3(r, r, 0), SIMD3(-r, r, 0), uvA: SIMD2(0, 0), uvB: SIMD2(1, 0), uvC: SIMD2(1, 1), uvD: SIMD2(0, 1), awayFrom: SIMD3(0, 0, -1))
        return mesh
    }
    /// Where a lamp is, from the eye: it faces the eye and looks equally large at every distance. (The wings are drawn four times as wide, or the colours
    /// of the two sides would run into one.)
    public static func place(_ lamp: Lamp, flight: HighFlight.Flight) -> (position: SIMD3<Float>, orientation: simd_quatf, scale: Float) {
        let c: SIMD3<Float> = switch lamp { case .left: SIMD3(-31, 0, 14); case .right: SIMD3(31, 0, 14); case .tail: SIMD3(0, 0, 40); case .flash: .zero }
        let p = flight.position + simd_quatf(angle: flight.turn, axis: [0, 1, 0]).act(c * 4), away = simd_length(p), d = -p / max(away, 1)
        let level = (d.x * d.x + d.z * d.z).squareRoot()
        return (p, simd_quatf(angle: atan2(d.x, d.z), axis: [0, 1, 0]) * simd_quatf(angle: -atan2(d.y, level), axis: [1, 0, 0]), away)
    }

    /// Two short flashes, then a pause. Every aircraft has its own beat.
    public static func flashes(number: Int, time: Double) -> Bool {
        let t = (time + Double((number % 7 + 7) % 7) * 0.19).truncatingRemainder(dividingBy: 1.3)
        return t < 0.09 || (t > 0.2 && t < 0.29)
    }
}

/// The flame of the burner of a balloon and the warm light that it throws into the envelope.
public enum BurnerFlame {
    /// 0 ... 1: bursts of some seconds, often while the balloon rises and seldom while it sinks (`HotAirBalloons.position`).
    public static func burns(_ balloon: HotAirBalloons.Balloon, time: Double) -> Float {
        let rises = cos(Float(min(time, HotAirBalloons.seconds)) * 0.02 + balloon.own * 6) > 0
        let every = rises ? 9.0 : 26.0, length = rises ? 3.2 : 1.6, t = Float((time + Double(balloon.own) * 40).truncatingRemainder(dividingBy: every))
        return smoothstep(0, 0.25, t) * smoothstep(Float(length), Float(length) - 0.5, t) * (0.88 + 0.12 * sin(Float(time.truncatingRemainder(dividingBy: 100)) * 23))
    }
    /// How much of the light in the envelope is seen against the daylight.
    public static func glow(sunElevation: Double) -> Float { 0.35 + 0.65 * smoothstep(14, 2, Float(sunElevation)) }

    public static let width = 64, rows = 64
    /// RGBA: the flame on the left half, the light in the envelope (strong below, nothing at the top) on the right one.
    public static func pixels(glow: Float) -> [UInt8] {
        var pixels: [UInt8] = []
        for row in 0..<rows {
            let v = 1 - (Float(row) + 0.5) / Float(rows)          // (0 below)
            for column in 0..<width {
                if column < width / 2 {
                    let x = (Float(column) + 0.5) / Float(width / 2) * 2 - 1, wide = 0.22 + 1.4 * v * (1 - v) + 0.12 * (1 - v), side = abs(x) / wide
                    let hot = smoothstep(1, 0.1, side), alpha = hot * smoothstep(0, 0.06, v) * smoothstep(1, 0.6, v)
                    // Blue at the nozzle, yellow in the middle, orange at the edge and the tip.
                    let blue = smoothstep(0.16, 0.03, v), warm = simd_mix(SIMD3<Float>(1, 0.5, 0.12), SIMD3(1, 0.93, 0.62), SIMD3(repeating: hot * (1 - 0.6 * v)))
                    let c = simd_mix(warm, SIMD3(0.45, 0.62, 1), SIMD3(repeating: blue * 0.7))
                    for value in [c.x, c.y, c.z, alpha] { pixels.append(UInt8(min(max(value, 0), 1) * 255)) }
                } else {
                    let alpha = 0.55 * glow * smoothstep(0.95, 0.05, v)
                    for value in [1, 0.68, 0.28, alpha] as [Float] { pixels.append(UInt8(min(max(value, 0), 1) * 255)) }
                }
            }
        }
        return pixels
    }

    /// Two upright surfaces for the flame above the basket, and a skin just outside the envelope for its light.
    public static func mesh() -> MeshData {
        var mesh = MeshData()
        for across in [SIMD3<Float>(0.75, 0, 0), SIMD3(0, 0, 0.75)] {
            let low = SIMD3<Float>(0, 2.4, 0), high = SIMD3<Float>(0, 6.8, 0)
            mesh.addTexturedQuad(low - across, low + across, high + across, high - across, uvA: SIMD2(0.01, 0), uvB: SIMD2(0.49, 0), uvC: SIMD2(0.49, 1), uvD: SIMD2(0.01, 1), awayFrom: low - simd_cross(across, SIMD3(0, 1, 0)))
        }
        let line = HotAirBalloons.outline, sides = 24, top = line.last!.x, bottom = line[0].x
        for (a, b) in zip(line, line.dropFirst()) {
            for k in 0..<sides {
                func at(_ p: SIMD2<Float>, _ k: Int) -> SIMD3<Float> { let t = Float(k) / Float(sides) * 2 * .pi; return SIMD3(cos(t) * (p.y * 1.035 + 0.05), p.x, sin(t) * (p.y * 1.035 + 0.05)) }
                let va = (a.x - bottom) / (top - bottom), vb = (b.x - bottom) / (top - bottom)
                mesh.addTexturedQuad(at(a, k), at(a, k + 1), at(b, k + 1), at(b, k), uvA: SIMD2(0.75, va), uvB: SIMD2(0.75, va), uvC: SIMD2(0.75, vb), uvD: SIMD2(0.75, vb), awayFrom: SIMD3(0, (a.x + b.x) / 2, 0))
            }
        }
        return mesh
    }
}

/// The light of the lamps of an oncoming car on the road: a surface like that of `BikeLight`, in the other lane and towards the start of the ride.
public enum CarLight {
    public static let reach = 42.0, start = 2.4, spare = 60.0
    static let halfWidth = 4.6
    /// 0 ... 1: how much of the 24 m around a car lies in a tunnel. By day only that lets its light be seen, wherever the rider is.
    public static func inTunnel(along: Double, isTunnel: (Double) -> Bool) -> Float { Float((0...16).count { isTunnel(along - 12 + Double($0) * 1.5) }) / 17 }
    /// From how far on the light on the road is seen (m).
    public static func clear(ahead: Double) -> Float { smoothstep(280, 220, Float(ahead)) }

    public static func pixels() -> [UInt8] { BikeLight.pixels(reach: reach, halfWidth: halfWidth, strength: 0.3, narrow: 0.95) }

    /// The surface from `from` (m along the ride) back; `uv.y` counts the metres from there, divided by `reach`.
    public static func mesh(from: Double, route: LocalRoute, surfaces: RouteSurfaces, levels: RoadLevels, heightAt: (_ east: Double, _ north: Double) -> Double?) -> MeshData {
        var mesh = MeshData()
        let sections = LampLight.sections(from: max(from - reach - spare, 0), to: from, route: route, surfaces: surfaces, levels: levels, inTunnels: true,
                                          beside: { surfaces.width(at: $0) / 2 + 4 }, heightAt: heightAt)
        LampLight.join(sections, into: &mesh) { s, lateral, _ in
            SIMD2(Float(0.5 - (lateral + surfaces.width(at: s) / 4) / (2 * halfWidth)), Float((from - s) / reach))
        } shows: { uvs in uvs.contains { $0.x > 0 } && uvs.contains { $0.x < 1 } }
        return mesh
    }
}
