// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// What the wheels or shoes touch, for the sound and the dust: the surface of the way together with snow and rain.
public enum GroundContact: String, CaseIterable, Sendable {
    case asphalt, wetAsphalt, gravel, earth, rock, wood, snow, sand, mud

    /// `snowy`: trodden snow lies on the way (`SceneryRules.isSnowy`); `wet`: it rains here.
    public static func on(_ surface: RoadSurface, snowy: Bool, wet: Bool) -> GroundContact {
        if snowy { return .snow }
        switch surface {
        case .asphalt, .pavedPath: return wet ? .wetAsphalt : .asphalt
        case .gravel, .gravelPath, .track: return .gravel
        case .trail, .forestTrail, .meadow: return wet ? .mud : .earth
        case .sand: return .sand
        case .mud: return .mud
        case .rocky: return .rock
        case .boardwalk: return .wood
        }
    }
}

/// How the ride sounds at this moment. Pure numbers; the app plays them (`LiveSound`).
public struct RideSoundMix: Sendable, Equatable {
    public var ground: GroundContact
    /// Volume of the rolling tyres (0 for a runner), of the wind and of one footstep (0 for a cyclist).
    public var rolling: Float
    public var wind: Float
    public var step: Float
    /// How fast the rolling loop is played: a faster wheel sounds higher.
    public var rate: Float

    /// `nil` while nothing moves (paused, waiting for the terrain, at the end of the course).
    public static func make(ground: GroundContact, sport: LiveSport, metersPerSecond speed: Double, moving: Bool) -> RideSoundMix? {
        guard moving, speed > 0.3 else { return nil }
        // The air: hardly there at 15 km/h, loud on a fast descent.
        let wind = Float(min(pow(speed / 17, 2), 1)) * 0.45
        guard sport == .cycling else {
            return RideSoundMix(ground: ground, rolling: 0, wind: wind, step: Float(0.3 + 0.2 * min(speed / 5, 1)), rate: 1)
        }
        let share = min(speed / 14, 1)
        let level: Double = switch ground {
        case .asphalt: 0.22
        case .wetAsphalt: 0.34
        case .gravel, .rock: 0.46
        case .wood: 0.40
        case .earth: 0.30
        case .sand: 0.34
        case .mud: 0.36
        case .snow: 0.36
        }
        return RideSoundMix(ground: ground, rolling: Float(level * share.squareRoot()), wind: wind, step: 0, rate: Float(0.75 + 0.45 * share))
    }
}

/// When the runner's feet touch the ground: twice in a stride, where the forward leg of `RunnerMesh` takes over the weight.
public enum Footfall {
    public enum Foot: Sendable, Equatable { case left, right }
    /// The phase (in strides) at which each foot lands.
    public static let rightPhase = 0.25, leftPhase = 0.75

    /// The foot that landed between two phases, if any. After a long frame only the last one counts, so that steps never come in a burst.
    public static func landing(from old: Double, to new: Double) -> (foot: Foot, count: Int)? {
        guard new > old, new - old < 100 else { return nil }
        // Landings happen at the half strides, shifted by a quarter.
        let before = Int(((old - rightPhase) * 2).rounded(.down)), after = Int(((new - rightPhase) * 2).rounded(.down))
        guard after > before else { return nil }
        return (after.isMultiple(of: 2) ? .right : .left, after)
    }
}

/// What flies up behind a wheel or under a shoe.
public enum GroundPuffKind: String, Sendable, CaseIterable {
    case dust, spray, snow, mud
    /// The breath of the rider in the cold (`ColdBreath`).
    case breath
    /// The water that the wheels of a car throw up (`RoadTraffic`).
    case carSpray
    /// The snow that they whirl up.
    case carSnow
    /// Snow that slides off a tree (`SnowSlides`).
    case treeSnow

    /// What the wheels of a car throw up on an asphalt road (cars drive on no other): `lies`: whether snow lies beside it there.
    public static func ofCar(lies: Bool, precipitation: PrecipitationKind) -> GroundPuffKind? {
        precipitation == .rain ? .carSpray : precipitation == .snow || lies ? .carSnow : nil
    }

    /// The dust of a path needs dry ground: there is none in rain, in snowfall and in winter.
    public static func on(_ surface: RoadSurface, snowy: Bool, precipitation: PrecipitationKind, season: LiveSeason, inTunnel: Bool) -> GroundPuffKind? {
        if inTunnel { return nil }
        if snowy { return .snow }
        switch precipitation {
        case .rain:
            switch surface {
            case .asphalt, .pavedPath: return .spray
            case .trail, .forestTrail, .track, .mud: return .mud
            case .gravel, .gravelPath, .rocky, .boardwalk, .meadow, .sand: return nil
            }
        case .snow: return nil
        case .none: break
        }
        if surface == .mud { return .mud }
        guard season != .winter else { return nil }
        switch surface {
        case .gravel, .gravelPath, .track, .trail, .rocky, .sand: return .dust
        case .asphalt, .pavedPath, .forestTrail, .boardwalk, .meadow, .mud: return nil
        }
    }

    /// Colour (0 ... 1), in daylight.
    public var colour: SIMD3<Float> {
        switch self {
        case .dust: return SIMD3(0.80, 0.72, 0.58)
        case .spray, .carSpray: return SIMD3(0.80, 0.85, 0.90)
        case .snow, .carSnow, .treeSnow: return SIMD3(0.97, 0.98, 1)
        case .mud: return SIMD3(0.36, 0.28, 0.20)
        case .breath: return SIMD3(0.95, 0.97, 1)
        }
    }
    /// The most a puff covers of what is behind it.
    var opacity: Float { self == .treeSnow ? 0.7 : self == .carSnow ? 0.42 : self == .carSpray ? 0.32 : self == .breath ? 0.40 : self == .dust ? 0.50 : (self == .spray ? 0.45 : 0.70) }
    /// Seconds until it is gone, the diameter at the start and the growth in metres per second.
    var life: Float { self == .treeSnow ? 2.4 : self == .carSnow ? 1.5 : self == .carSpray ? 0.95 : self == .breath ? 1.1 : self == .dust ? 0.9 : (self == .spray ? 0.45 : 0.6) }
    /// (Mud flies in small clods, which do not grow.)
    var size: Float { self == .treeSnow ? 0.8 : self == .carSnow ? 0.4 : self == .carSpray ? 0.35 : self == .breath ? 0.10 : self == .dust ? 0.16 : (self == .mud ? 0.06 : 0.10) }
    var growth: Float { self == .treeSnow ? 0.95 : self == .carSnow ? 1.7 : self == .carSpray ? 1.5 : self == .breath ? 0.42 : self == .dust ? 0.6 : (self == .mud ? 0.05 : 0.5) }
    /// Speed upwards at the start and how strongly it falls again.
    var rise: Float { self == .treeSnow ? -1.2 : self == .carSnow ? 0.75 : self == .carSpray ? 0.9 : self == .breath ? 0.18 : self == .dust ? 0.5 : (self == .spray ? 1.9 : 1.2) }
    var gravity: Float { self == .treeSnow ? 0.9 : self == .carSnow ? 0.35 : self == .carSpray ? 0.5 : self == .breath ? -0.1 : self == .dust ? 0.15 : 4 }
}

/// The puffs of dust, spray or snow behind the rider: a few soft discs that stay where they were thrown up, grow and fade. A fixed number of
/// places is used again and again, so the scene needs no more entities than `capacity`.
public struct GroundPuffs: Sendable {
    public struct Puff: Sendable, Equatable {
        public var position: SIMD3<Float>
        var velocity: SIMD3<Float>
        public var kind: GroundPuffKind
        var age: Float = 0
        var strength: Float
        public var isAlive: Bool { age < kind.life }
        public var size: Float { kind.size + kind.growth * age }
        /// 0 ... 1: quickly there, slowly gone.
        public var opacity: Float {
            guard isAlive else { return 0 }
            let t = age / kind.life
            return kind.opacity * strength * min(age / 0.05, 1) * (1 - t) * (1 - t * 0.5)
        }
    }

    public static let capacity = 40
    /// Metres between two puffs of a wheel, and the slowest wheel that throws anything up (m/s).
    static let spacing = 0.25, slowest = 2.2
    public private(set) var puffs: [Puff] = []
    private var next = 0
    private var travelled = 0.0
    private var random = DeterministicRandom(seed: 71)

    public init() {}

    public mutating func reset() { self = GroundPuffs() }

    /// Moves the puffs on.
    public mutating func advance(_ dt: Double) {
        let dt = Float(min(max(dt, 0), 0.1))
        for i in puffs.indices where puffs[i].isAlive {
            puffs[i].age += dt
            puffs[i].position += puffs[i].velocity * dt
            puffs[i].velocity.y -= puffs[i].kind.gravity * dt
            puffs[i].velocity *= max(1 - 1.5 * dt, 0)
        }
    }

    private mutating func add(_ kind: GroundPuffKind, at place: SIMD3<Float>, forward: SIMD3<Float>, drag: Float, strength: Float) {
        let across = SIMD3<Float>(-forward.z, 0, forward.x)
        let side = Float(random.range(-1, 1)), up = Float(random.range(0.6, 1.2))
        let puff = Puff(position: place + across * side * 0.05 + SIMD3(0, 0.04, 0),
                        velocity: forward * drag + across * side * 0.45 + SIMD3(0, kind.rise * up, 0), kind: kind,
                        strength: strength * Float(random.range(0.6, 1)))
        if puffs.count < Self.capacity { puffs.append(puff) } else { puffs[next] = puff }
        next = (next + 1) % Self.capacity
    }

    /// A wheel that rolled `meters` and touches the ground at `place`; `forward` is the direction of travel. What it throws up is dragged along
    /// behind it for a moment (otherwise the camera would have passed it before it can be seen).
    public mutating func roll(_ kind: GroundPuffKind?, meters: Double, speed: Double, at place: SIMD3<Float>, forward: SIMD3<Float>) {
        guard let kind, speed >= Self.slowest, meters < 20 else { travelled = 0; return }
        travelled += meters
        guard travelled >= Self.spacing else { return }
        // (One puff a frame: at high speed they lie further apart instead of becoming more.)
        travelled = travelled.truncatingRemainder(dividingBy: Self.spacing)
        let strength = Float(min((speed - Self.slowest) / 6, 1)) * 0.7 + 0.3
        add(kind, at: place, forward: forward, drag: Float(speed) * 0.6, strength: strength)
    }

    /// A shoe that lands at `place`.
    public mutating func step(_ kind: GroundPuffKind?, at place: SIMD3<Float>, forward: SIMD3<Float>) {
        guard let kind else { return }
        for _ in 0..<2 { add(kind, at: place, forward: forward, drag: 0.3, strength: 0.75) }
    }

    /// A small cloud of breath at the mouth, which the wind of the ride takes along beside the head.
    public mutating func breathe(at mouth: SIMD3<Float>, forward: SIMD3<Float>, speed: Double, strength: Float) {
        add(.breath, at: mouth, forward: forward, drag: Float(speed) * 0.72 + 0.6, strength: strength)
    }

    /// A puff of the snow that falls off a tree.
    public mutating func fall(at place: SIMD3<Float>) { add(.treeSnow, at: place, forward: SIMD3(0, 0, -1), drag: 0, strength: 1) }

    /// The soft, slightly uneven white disc that every puff is drawn with (RGBA, the alpha holds the shape).
    public static func texture(size: Int = 64) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let u = (Double(x) + 0.5) / Double(size) * 2 - 1, v = (Double(y) + 0.5) / Double(size) * 2 - 1
                let uneven = ValueNoise.fbm(u * 3 + 9, v * 3 + 9, octaves: 3, seed: 5) - 0.5
                let radius = (u * u + v * v).squareRoot()
                let shape = (1 - smoothstep(0.1, 0.95, radius + uneven * 0.5)) * (1 - smoothstep(0.8, 1, radius))
                pixels[(y * size + x) * 4 + 3] = UInt8(max(0, min(255, shape * 255)))
            }
        }
        return pixels
    }
}

/// The breath that is seen in the cold: when, and how it follows the breathing.
public enum ColdBreath {
    /// The mouth of the figures (m, seen from the middle between the wheels or shoes, looking along -z).
    public static func mouth(_ sport: LiveSport) -> SIMD3<Float> { sport == .cycling ? SIMD3(0, 1.49, -0.52) : SIMD3(0, 1.64, -0.27) }
    /// Seconds between two breaths at hard work and at rest, and the share of them that blows out.
    static let hard = 1.7, rest = 3.6, blowing = 0.36

    /// In winter, in snowfall and above the snow line; never in rain, in fog it is lost against the grey.
    public static func isCold(season: LiveSeason, altitude: Double, snowLine: Double, precipitation: PrecipitationKind) -> Bool {
        precipitation != .rain && (season == .winter || precipitation == .snow || altitude > snowLine)
    }

    /// How hard it blows out at a point of the breath (`phase` in breaths): 0 ... 1.
    public static func strength(phase: Double) -> Float {
        let t = Float((phase - phase.rounded(.down)) / blowing)
        return t < 1 ? smoothstep(0, 0.25, t) * smoothstep(1, 0.5, t) : 0
    }

    /// Breaths a second.
    public static func rate(moving: Bool) -> Double { 1 / (moving ? hard : rest) }
}
