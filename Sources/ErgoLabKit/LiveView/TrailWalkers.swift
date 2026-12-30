// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// People who walk on the paths and trails towards the rider, alone or up to three behind each other. When the rider comes
/// near they step aside, off the path, and wait there until they are out of sight. A small simulation like `RoadTraffic`.
public struct TrailWalkers: Sendable {
    public struct Group: Sendable, Equatable {
        public var number: Int, count: Int, look: Int
        /// The first one: metres along the ride (gets smaller), metres walked so far, seconds since they appeared.
        public var along: Double, walked = 0.0, age = 0.0
        /// How far they have stepped aside, 0 ... 1, and whether they stand.
        public var aside = 0.0, stands = false
        public var clear: Float { smoothstep(0, 3, Float(age)) }
        /// Where one of them is along the ride: `k` metres and a bit behind each other.
        public func place(_ k: Int) -> Double { along + Double(k) * 1.5 }
    }

    public static let capacity = 2, looks = 3
    static let near = 150.0, far = 230.0, behind = 60.0, speed = 1.15, waitsFrom = 28.0, stepsAside = 2.0
    /// Metres that two steps take.
    public static let stride = 1.35

    public private(set) var groups: [Group] = []
    private var wait = 5.0, made = 0
    private var random = DeterministicRandom(seed: 6_133)
    public init() {}
    public mutating func reset() { self = TrailWalkers() }

    /// By day, dry.
    public static func areOut(sunElevation: Double, precipitation: PrecipitationKind) -> Bool { sunElevation > -2 && precipitation == .none }
    /// Paths of every kind; planks are too narrow to step aside.
    public static func walk(on surface: RoadSurface) -> Bool { surface.isPath && surface != .boardwalk }

    /// `isTrail`: whether people can be at a place of the ride.
    public mutating func step(_ dt: Double, rider: Double, total: Double, open: Double, areOut: Bool, isTrail: (Double) -> Bool) {
        let dt = min(max(dt, 0), 0.1)
        for i in groups.indices {
            let gap = groups[i].along - rider, isClose = gap < Self.waitsFrom
            // (They stay aside behind the rider too: on the way back they would have to turn round.)
            groups[i].stands = isClose || !isTrail(groups[i].along - 2)
            groups[i].aside = min(max(groups[i].aside + (isClose ? dt : -dt) / Self.stepsAside, 0), 1)
            groups[i].age += dt
            if !groups[i].stands {
                groups[i].along -= Self.speed * dt
                groups[i].walked += Self.speed * dt
            }
        }
        groups.removeAll { $0.along + 4 < rider - Self.behind }
        wait -= dt
        guard wait <= 0, areOut, groups.count < Self.capacity else { return }
        wait = 2
        let start = min(rider + random.range(Self.near, Self.far), total - 20, open - 10)
        guard start > rider + Self.near - 1, isTrail(start), isTrail(start + 5), isTrail(start - 10), !groups.contains(where: { abs($0.along - start) < 40 }) else { return }
        made += 1
        groups.append(Group(number: made, count: 1 + Int(random.unit() * 2.99), look: Int(random.unit() * 2.99), along: start))
        wait = random.range(18, 55)
    }

    /// Metres from the middle of the way: they walk on it, and wait beside it.
    public static func offset(_ group: Group, halfWidth: Double) -> Double { (halfWidth + 0.65) * smooth(group.aside) }
    /// The turn towards the side while they step there (radians), and strides for the legs. `nil`: they stand.
    public static func gait(_ group: Group, halfWidth: Double) -> (turn: Double, strides: Double?) {
        let moves = group.aside > 0 && group.aside < 1
        guard moves || !group.stands else { return (0, nil) }
        return (moves ? 1.2 * sin(.pi * group.aside) : 0, (group.walked + offset(group, halfWidth: halfWidth)) / stride)
    }
    private static func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }
}

/// A hiker with a rucksack and two sticks, looking along -z, the shoes on the ground at y = 0. `phase` in strides; `nil`: stands.
public enum HikerMesh {
    /// (Frames of a stride that the app keeps.)
    public static let frames = 12
    public static func build(phase: Double?, look: Int) -> MeshData {
        typealias Index = ObjectPalette.Index
        var mesh = MeshData()
        let clothes: [(shirt: Int, trousers: Int, sack: Int, cap: Int)] = [(Index.shutterGreen, Index.post, Index.flowerRed, Index.wallBeige), (Index.flowerBlue, Index.plinth, Index.flowerYellow, Index.postWhite),
                                                                         (Index.flowerYellow, Index.shutterBrown, Index.frame, Index.shutterRed)]
        let c = clothes[look % clothes.count], turn = Float((phase ?? 0) - (phase ?? 0).rounded(.down)) * 2 * .pi, walks: Float = phase == nil ? 0 : 1
        func point(_ x: Float, _ y: Float, _ f: Float) -> SIMD3<Float> { SIMD3(x, y, -f) }
        func legPose(_ angle: Float) -> (knee: SIMD2<Float>, ankle: SIMD2<Float>) {
            let thigh = 0.36 * sin(angle) * walks + 0.03, shin = thigh - (0.06 + 0.62 * pow(max(0, cos(angle)), 1.6) * walks)
            let knee = SIMD2(0.43 * sin(thigh), -0.43 * cos(thigh))
            return (knee, knee + SIMD2(0.42 * sin(shin), -0.42 * cos(shin)))
        }
        let right = legPose(turn), left = legPose(turn + .pi), hip: Float = 0.08 - min(right.ankle.y, left.ankle.y)
        for (side, pose) in [(Float(1), right), (-1, left)] {
            let ankle = point(side * 0.09, hip + pose.ankle.y, pose.ankle.x), knee = point(side * 0.09, hip + pose.knee.y, pose.knee.x)
            HumanParts.leg(&mesh, hip: point(side * 0.09, hip, 0), knee: knee, ankle: ankle, shorts: c.trousers, shortsReach: 0.9, skin: c.trousers, sock: c.trousers)
            HumanParts.shoe(&mesh, ankle: ankle, forward: SIMD3(0, min(max(-(ankle - knee).z * 0.4, -0.12), 0.3), -1), soleDrop: 0.08, upper: Index.shutterBrown, sole: Index.tyre, strap: Index.trunk)
        }
        let shoulders = hip + 0.58, torso = HumanParts.torso(&mesh, hip: point(0, hip, 0), neck: point(0, shoulders, 0.05), jersey: c.shirt, shorts: c.trousers), head = point(0, shoulders + 0.2, 0.08)
        HumanParts.neck(&mesh, from: torso.point(1), to: head + SIMD3(0, -0.07, -0.01))
        HumanParts.head(&mesh, centre: head, forward: SIMD3(0, -0.08, -1), up: SIMD3(0, 1, 0), gear: .cap, gearColour: c.cap)
        // The rucksack with its lid.
        let back = torso.point(0.55) - torso.belly * 0.2
        mesh.addEllipsoid(center: back, radii: SIMD3(0.16, 0.25, 0.12), axisX: torso.right, axisY: torso.spine, axisZ: -torso.belly, sides: 10, rings: 8, paletteIndex: c.sack)
        mesh.addEllipsoid(center: back + torso.spine * 0.24, radii: SIMD3(0.14, 0.07, 0.11), axisX: torso.right, axisY: torso.spine, axisZ: -torso.belly, sides: 10, rings: 6, paletteIndex: Index.tyre)
        for (side, opposite) in [(Float(1), turn + .pi), (-1, turn)] {
            let swing = 0.3 * sin(opposite) * walks, shoulder = torso.shoulder(side), elbow = shoulder + point(side * 0.03, -0.27 * cos(swing), 0.27 * sin(swing) - 0.02), fore = swing + 1.05
            let wrist = elbow + point(0, -0.25 * cos(fore), 0.25 * sin(fore))
            HumanParts.arm(&mesh, shoulder: shoulder, elbow: elbow, wrist: wrist, sleeve: c.shirt, sleeveReach: 0.6)
            HumanParts.hand(&mesh, wrist: wrist, along: wrist - elbow, across: SIMD3(0, 1, 0), curl: SIMD3(-side, 0, 0), colour: Index.skin)
            // The stick: from the hand to the ground, a little behind it.
            let grip = wrist + simd_normalize(wrist - elbow) * 0.07
            mesh.addBeam(from: grip + SIMD3(0, 0.08, -0.01), to: SIMD3(grip.x + side * 0.03, 0.01, grip.z + 0.2 - swing * 0.4), width: 0.022, height: 0.022, paletteIndex: Index.metal)
        }
        return mesh
    }
}
