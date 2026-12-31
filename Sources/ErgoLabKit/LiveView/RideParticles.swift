// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// What flies when the particles of the graphics chip are on (`RenderFeature.particles`): drops, clods of mud and stones from wheels and shoes, the water of
/// puddles and fords, drops behind vehicles and at falling water. Only rules and numbers; `ParticleGroup` hands them to RealityKit. Only small hard things:
/// RealityKit writes the depth of the whole square of a particle, however clear it is, and everything that reads the depth (`ContactShadows`) would show the squares of soft
/// clouds. Those stay with `GroundPuffs`, which write none. Nothing here can touch the ground: a drop "lands" because it lives just as long as its flight takes (`flight`).
public enum RideParticles {
    /// Every kind has an emitter of its own, so that what flies already never changes into something else. The first ones matter most (`kept`).
    public enum Kind: String, CaseIterable, Sendable {
        case splash, frontSplash, drops, clods, stones, carDrops, fallDrops, farDrops
    }
    public enum Picture: String, CaseIterable, Sendable { case drop, lump }

    /// The small ones that a drop bursts into when it lands.
    public struct Burst: Sendable, Equatable {
        /// How many on average (at 30 frames a second; half as many at 60), seconds, and half their size (m).
        public var count: Float, life: Float, size: Float
        static let most: Float = 3
    }

    /// The numbers of an emitter. It is turned with the direction of travel, but stays level: x right, y up, -z forward.
    public struct Look: Sendable, Equatable {
        /// New ones a second, seconds they live and by how much that differs.
        public var rate: Float, life: Float, lifeSpread: Float = 0
        /// m/s in the world, by how much the speed differs, and the angle of the cone (rad).
        public var velocity: SIMD3<Float>, speedSpread: Float = 0, cone: Float = 0
        /// Half the width (m), and by how much it differs.
        public var size: Float, sizeSpread: Float = 0
        /// m/s2 downwards.
        public var gravity: Float = 9.8
        /// Between these two colours (sRGB, in daylight), and how much one covers.
        public var colours: [SIMD3<Float>], opacity: Float
        /// Where they begin: a box around the emitter (m).
        public var box = SIMD3<Float>(0.03, 0.02, 0.03)
        public var picture = Picture.drop, turns: Float = 0
        public var burst: Burst?

        /// The most that can be there at a time, with what they burst into.
        public var most: Float { rate * (life + lifeSpread) + (burst.map { rate * Burst.most * $0.life } ?? 0) }
    }

    // MARK: Limits

    /// The most particles and emitters at work at a time.
    public static let capacity: Float = 1400, emitters = 8
    /// The share of all rates that keeps within the capacity.
    public static func share(of looks: some Sequence<Look>) -> Float {
        let all = looks.reduce(0) { $0 + $1.most }
        return all > capacity ? capacity / all : 1
    }

    /// Those that may work when more are wanted than there may be.
    public static func kept(_ wanted: some Sequence<Kind>) -> [Kind] {
        let wanted = Set(wanted)
        return Array(Kind.allCases.filter(wanted.contains).prefix(emitters))
    }

    static let gravity: Float = 9.8
    /// Seconds until something that goes up with `up` m/s is down again.
    static func flight(up: Float) -> Float { 2 * up / gravity }

    /// The speed forward (m/s) of what a wheel throws up. A drop leaves the tyre with a part of its speed; `reach`: metres behind the wheel at which it has to be gone,
    /// because the camera follows there: also the one that lives longest (`life`), is slower by `spread` and `end` metres large when it goes.
    static func dragged(speed: Float, life: Float, reach: Float, spread: Float, end: Float) -> Float {
        max(speed * 0.55, speed + spread - max(reach - speed / 30 - end, 0.2) / max(life, 0.05))
    }

    /// How far behind the wheel things may come (m) with a camera `behind` metres behind the rider: half a metre before it all is gone.
    public static func reach(behind: Double) -> Float { max(Float(behind) - 0.5 - 0.5, 0.6) }

    /// Speeds and slopes in steps: the numbers of an emitter are not written every frame.
    public static func step(speed: Double) -> Float { Float((speed * 2).rounded() / 2) }
    public static func step(grade: Double) -> Float { Float((min(max(grade, -0.24), 0.24) * 25).rounded() / 25) }

    // MARK: Wheels and shoes

    static let slowest: Float = 2.2
    static let water = SIMD3<Float>(0.80, 0.85, 0.90), bright = SIMD3<Float>(0.93, 0.96, 0.99)

    /// What a wheel throws up all the time, or a shoe for a moment (`isShoe`) when it lands. `kind`: what the puffs show there (`GroundPuffKind.on`). The clods take the
    /// place of the puffs of mud, the others fly with them; a wet way of small stones, which has no puffs, gets a few drops.
    public static func thrown(_ kind: GroundPuffKind?, surface: RoadSurface, precipitation: PrecipitationKind, inTunnel: Bool, speed: Float, grade: Float, isShoe: Bool, reach: Float) -> [Kind: Look] {
        guard speed >= slowest else { return [:] }
        let hard = min((speed - slowest) / 7, 1), more: Float = isShoe ? 5 : 1
        /// Up with `up`, forward with the wheel, along the slope.
        func velocity(_ up: Float, _ life: Float, _ spread: Float, _ end: Float) -> SIMD3<Float> {
            let forward = isShoe ? speed * 0.35 : dragged(speed: speed, life: life, reach: reach, spread: spread, end: end)
            return SIMD3(0, up + forward * grade, -forward)
        }
        let long = SIMD3<Float>(isShoe ? 0.10 : 0.035, 0.02, isShoe ? 0.2 : speed / 30)
        func drops(_ rate: Float, _ up: Float) -> Look {
            let life = flight(up: up)
            return Look(rate: rate * more, life: life, lifeSpread: life * 0.15, velocity: velocity(up, life * 1.15, 0.5, 0.02), speedSpread: 0.5, cone: 0.16, size: 0.008, sizeSpread: 0.004,
                        colours: [water, bright], opacity: 0.8, box: long, burst: Burst(count: 2, life: 0.14, size: 0.005))
        }
        switch kind {
        case .spray?:
            return [.drops: drops(110 + 190 * hard, 1.4 + 0.8 * hard)]
        case .mud?:
            let up = 1.5 + 0.7 * hard, life = flight(up: up)
            return [.clods: Look(rate: (55 + 80 * hard) * more, life: life, lifeSpread: life * 0.12, velocity: velocity(up, life * 1.12, 0.6, 0.03), speedSpread: 0.6, cone: 0.2, size: 0.013, sizeSpread: 0.006,
                                 colours: [SIMD3(0.36, 0.28, 0.20), SIMD3(0.22, 0.165, 0.115)], opacity: 1, box: long, picture: .lump, turns: 9)]
        case .dust?:
            // (Earth and sand have no stones to throw.)
            guard [.gravel, .gravelPath, .track, .rocky].contains(surface) else { return [:] }
            let up = 1.0 + 0.8 * hard, life = flight(up: up)
            return [.stones: Look(rate: (18 + 30 * hard) * more, life: life, lifeSpread: life * 0.12, velocity: velocity(up, life * 1.12, 0.8, 0.02), speedSpread: 0.8, cone: 0.35, size: 0.010, sizeSpread: 0.005,
                                               colours: [SIMD3(0.62, 0.59, 0.54), SIMD3(0.42, 0.40, 0.37)], opacity: 1, box: long, picture: .lump, turns: 14)]
        case nil:
            guard precipitation == .rain, !inTunnel else { return [:] }
            switch surface {
            case .gravel, .gravelPath, .rocky, .boardwalk, .meadow: return [.drops: drops(40 + 60 * hard, 1.0 + 0.5 * hard)]
            // (Sand drinks the water.)
            default: return [:]
            }
        // (Snow stays with the puffs: small bits of it look like dark specks on the white ground.)
        case .snow?, .breath?, .carSpray?, .carSnow?, .treeSnow?: return [:]
        }
    }

    /// Seconds that a shoe throws something up, and that a wheel does after it has left a puddle (a short one would hardly be seen).
    public static let shoeTime = 0.07, splashTime = 0.07
    /// A wheel or a shoe in a puddle or a ford: the water is pushed out to both sides and falls back.
    public static func splash(speed: Float, grade: Float, isShoe: Bool, reach: Float) -> Look? {
        guard speed >= 1 else { return nil }
        let hard = min(speed / 9, 1), up = 1.5 + 1.1 * hard, life = flight(up: up), forward = isShoe ? speed * 0.25 : dragged(speed: speed, life: life * 1.2, reach: reach, spread: 0.9, end: 0.1)
        return Look(rate: isShoe ? 900 : 300 + 250 * hard, life: life, lifeSpread: life * 0.2, velocity: SIMD3(0, up + forward * grade, -forward), speedSpread: 0.9, cone: isShoe ? 0.7 : 0.42,
                    size: 0.009, sizeSpread: 0.006, colours: [water, bright], opacity: 0.85, box: SIMD3(0.14, 0.02, max(speed / 30, 0.1)),
                    burst: Burst(count: 1.5, life: 0.16, size: 0.006))
    }

    // MARK: Vehicles

    /// Behind a vehicle on a wet road, `half` as wide. `near`: metres from the eye; close to it there is less, and nothing in front of the face.
    public static func behindVehicle(_ kind: GroundPuffKind?, speed: Float, half: Float, near: Float) -> Look? {
        let clear = (smoothstep(3, 9, near) * 5).rounded() / 5, hard = min(speed / 20, 1)
        guard kind == .carSpray, speed > 3, clear > 0 else { return nil }
        // (What it drags along is slower than the vehicle: a trail that stands over the road for a moment, together with the puffs.)
        let up = 1.3 + 1.0 * hard, life = flight(up: up)
        return Look(rate: (90 + 170 * hard) * clear, life: life, lifeSpread: life * 0.2, velocity: SIMD3(0, up, -speed * 0.4), speedSpread: 0.9, cone: 0.16, size: 0.013, sizeSpread: 0.007,
                    colours: [water, bright], opacity: 0.8, box: SIMD3(half * 2, 0.12, speed / 30))
    }

    // MARK: Falling water

    /// A place in a stream where the water falls or rushes.
    public struct Fall: Sendable, Equatable {
        /// On the water, and the way it flows (level).
        public var place: SIMD3<Float>, way: SIMD3<Float>
        public var width: Float
        /// 0 ... 1: a steep brook ... a fall.
        public var strength: Float
    }
    /// How far from the way (m), and how far one is seen.
    static let fallReach = 70.0
    public static let fallSeen: Float = 95
    /// Metres of water between two places, and the stretch that a slope is taken from.
    static let fallSpacing = 14.0, fallStep = 4.0

    /// The places near the way between two distances where the water is white (`StreamMesh`). The same brook may come with several windows of the map: no two places close together.
    public static func falls(_ waterways: [OSMWaterway], route: LocalRoute, from start: Double, to end: Double, heightAt: (_ east: Double, _ north: Double) -> Double?) -> [Fall] {
        var found: [Fall] = []
        for way in waterways where !way.isCovered && way.points.count >= 2 {
            var sinceLast = Double.infinity
            for (a, b) in zip(way.points, way.points.dropFirst()) {
                let run = b - a, length = simd_length(run)
                guard length > 0.05 else { continue }
                let d = run / length, pieces = max(Int((length / fallStep).rounded(.up)), 1), each = length / Double(pieces)
                for n in 0..<pieces {
                    sinceLast += each
                    guard sinceLast >= fallSpacing else { continue }
                    let p = a + d * (each * (Double(n) + 0.5))
                    guard let near = route.nearest(east: p.x, north: p.y, limit: fallReach), near.distance < fallReach, near.distance > 1.5, near.along >= start, near.along <= end,
                          let ground = heightAt(p.x, p.y), let up = heightAt(p.x - d.x * 4, p.y - d.y * 4), let down = heightAt(p.x + d.x * 4, p.y + d.y * 4) else { continue }
                    let slope = abs(up - down) / 8
                    guard slope > StreamMesh.rapids else { continue }
                    sinceLast = 0
                    guard !found.contains(where: { hypot(Double($0.place.x) - p.x, Double(-$0.place.z) - p.y) < fallSpacing * 0.6 }) else { continue }
                    // (The map draws in the direction of the flow, but not always; the white water lies a little higher.)
                    let flow = up >= down ? d : -d, lift = slope > StreamMesh.falls ? 0.1 + 0.6 * min(slope, 2) : 0.1
                    found.append(Fall(place: SIMD3(Float(p.x), Float(ground + lift), Float(-p.y)), way: SIMD3(Float(flow.x), 0, Float(-flow.y)), width: Float(way.width),
                                      strength: smoothstep(Float(StreamMesh.rapids), 0.9, Float(slope))))
                }
            }
        }
        return found
    }

    /// Drops that jump. `away`: metres from the eye. Frozen in winter (`LakeIce`).
    public static func atFall(_ fall: Fall, season: LiveSeason, away: Float) -> Look? {
        guard season != .winter, away < fallSeen else { return nil }
        // (It comes and goes with the distance, in steps.)
        let clear = ((1 - smoothstep(fallSeen * 0.6, fallSeen, away)) * smoothstep(1.5, 5, away) * 5).rounded() / 5, wide = min(max(fall.width, 0.6), 5), much = 0.35 + 0.65 * fall.strength
        guard clear > 0 else { return nil }
        let up = 1.3 + 1.2 * fall.strength, life = flight(up: up) * 1.1
        // (Seen from further away than the wheels: larger ones.)
        return Look(rate: 260 * much * clear, life: life, lifeSpread: life * 0.2, velocity: SIMD3(0, up, -1.4), speedSpread: 0.7, cone: 0.45, size: 0.024, sizeSpread: 0.012,
                    colours: [water, bright], opacity: 0.85, box: SIMD3(wide * 0.8, 0.1, 5))
    }

    // MARK: Pictures

    public static let pictureSize = 32
    /// The shape (RGBA); the colour comes with the particle. RealityKit adds the colour of a particle as it is, without its alpha (unlike `UnlitMaterial`): with a white
    /// picture every soft edge would be a hard one. So the colour holds the alpha too, multiplied in linear light.
    public static func pixels(_ picture: Picture) -> [UInt8] {
        let size = pictureSize
        var pixels = [UInt8](repeating: 255, count: size * size * 4)
        for k in 0..<size * size {
            let u = (Float(k % size) + 0.5) / Float(size) * 2 - 1, v = (Float(k / size) + 0.5) / Float(size) * 2 - 1, r = hypot(u, v), angle = atan2(v, u)
            let shape: Float = switch picture {
            case .drop: 1 - smoothstep(0.55, 0.95, r)
            // (Corners at uneven angles. It fills most of its square: what is clear there would get a dark rim from the contact shadows.)
            case .lump: 1 - smoothstep(-0.05, 0.05, r - 0.80 - 0.08 * sin(angle * 3 + 0.7) - 0.05 * sin(angle * 5 + 2.1))
            }
            let alpha = max(0, min(shape, 1)), colour = UInt8(max(0, min(SunLight.tint(alpha), 1)) * 255)
            for n in 0..<3 { pixels[k * 4 + n] = colour }
            pixels[k * 4 + 3] = UInt8(alpha * 255)
        }
        return pixels
    }
}

extension PuddleMesh {
    /// The water of one puddle, seen from above (x east, y south).
    public struct Place: Sendable, Equatable {
        var middle: SIMD2<Float>, reach: Float, rim: [SIMD2<Double>]
        public func contains(_ place: SIMD3<Float>) -> Bool {
            let p = SIMD2(place.x, place.z)
            return simd_distance(p, middle) < reach && PolygonTriangulator.contains(rim, SIMD2(Double(p.x), Double(p.y)))
        }
    }

    /// Where the puddles of a mesh made by `add` are: its triangles of water have the middle of their puddle first.
    public static func places(_ mesh: MeshData) -> [Place] {
        let water = ObjectPalette.uv(ObjectPalette.Index.puddle)
        var places: [Place] = [], corners: [SIMD2<Float>] = [], middle: SIMD3<Float>?
        func close() {
            guard let middle, corners.count >= 3 else { return }
            let m = SIMD2(middle.x, middle.z)
            func angle(_ p: SIMD2<Float>) -> Float { atan2(p.y - m.y, p.x - m.x) }
            places.append(Place(middle: m, reach: corners.map { simd_distance($0, m) }.max()!, rim: corners.sorted { angle($0) < angle($1) }.map { SIMD2(Double($0.x), Double($0.y)) }))
        }
        for i in stride(from: 0, to: mesh.positions.count - 2, by: 3) where mesh.uvs[i] == water {
            let a = mesh.positions[i]
            if a != middle { close(); (middle, corners) = (a, []) }
            for p in [mesh.positions[i + 1], mesh.positions[i + 2]] { let q = SIMD2(p.x, p.z); if !corners.contains(where: { simd_distance($0, q) < 0.001 }) { corners.append(q) } }
        }
        close()
        return places
    }
}
