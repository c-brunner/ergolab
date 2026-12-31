// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Procedural noise on the ground and the road: patches, mud, moist places. All of it is computed in the shader from the place in the world, with noise in
/// several sizes of which the wide one bends the smaller ones, so nothing repeats. It only multiplies the colour (one factor for each of red, green and
/// blue): what the picture holds of light, night, season and fog stays. The factors are 1 on average.
enum SurfaceNoise {
    static func colour(_ b: inout ReflectionGraph.Builder, _ colour: String, at place: SurfaceFinish.Place) -> String {
        let change = place.kind == .ground ? ground(&b, at: place) : road(&b, at: place)
        // (Snow lies over all of it.)
        let bare = b.plus(b.times(place.input(.finishSnow), -1), 1)
        func factor(_ v: String) -> String { b.clamp(b.plus(b.times(v, bare), 1), 0.3, 1.9) }
        let factors = b.colour("ND_combine3_color3", ["float in1 -> " + factor(change.r), "float in2 -> " + factor(change.g), "float in3 -> " + factor(change.b)])
        return b.colour("ND_multiply_color3", ["color3f in1 -> \(colour)", "color3f in2 -> \(factors)"])
    }

    /// How much more or less there is of red, green and blue.
    private typealias Change = (r: String, g: String, b: String)
    /// A tint for red, green and blue at full strength.
    private typealias Tint = (r: Float, g: Float, b: Float)

    // MARK: The ground

    /// Metres between two patches of each size, and where each size begins to fade and is gone. The coarse tiles from about 500 m on have another material
    /// without noise, and small patches seen flat from far away would flicker.
    static let wide: (length: Float, start: Float, end: Float) = (58, 120, 480), middle: (length: Float, start: Float, end: Float) = (8.7, 60, 230)
    static let fine: (length: Float, start: Float, end: Float) = (1.15, 12, 55)

    /// Dry against lush meadow, and bare earth in place of grass: another colour of the same brightness.
    private static let dry: Tint = (0.22, -0.035, -0.02), earth: Tint = (0.44, -0.14, 0.26)
    /// Stains on rock, and lichen on it.
    private static let lichen: Tint = (0.05, 0.02, -0.15)
    /// The share of the land that the patches with a limit cover on average (measured, `SurfaceNoiseTests`): taken off, so that nothing gets darker.
    private static let stainMean: Float = 0.27

    private static func ground(_ b: inout ReflectionGraph.Builder, at place: SurfaceFinish.Place) -> Change {
        let far = fade(&b, place.away, wide.start, wide.end), mid = fade(&b, place.away, middle.start, middle.end), near = fade(&b, place.away, fine.start, fine.end)
        let a = noise3(&b, place, 1 / wide.length, shift: (13.37, 71.91), bend: nil)
        let m = noise3(&b, place, 1 / middle.length, shift: (5.83, 37.29), bend: (a.x, a.z, 1.4))
        // (Seen from above, as all of it: on a steep face that draws the patches out from top to bottom, as the stains of water are.)
        let c = b.times(noise1(&b, place, 1 / fine.length, shift: (3.71, 11.3), bend: (m.x, m.z, 1.1)), near)

        let mx = b.times(m.x, mid), my = b.times(m.y, mid), mz = b.times(m.z, mid)
        // Drier and lusher meadow.
        let dryness = b.clamp(b.times(b.plus(b.times(b.times(a.x, far), 1.5), b.times(mx, 0.8)), 1.1), -1, 1)
        // Bare earth where the grass is thin, more of it where it is dry, with a frayed edge.
        let bareness = b.times(b.times(smoothstep(&b, b.plus(b.plus(my, b.times(c, 0.8)), b.times(dryness, 0.15)), 0.2, 0.62), mid), place.grass)
        // Darker moist hollows, on grass and loose stones.
        let soft = b.plus(place.grass, place.loose)
        let moist = b.times(b.clamp(b.plus(b.plus(b.times(b.times(a.y, far), 0.28), b.times(mz, 0.3)), b.times(c, 0.16)), -0.25, 0.25), soft)
        // Rock: dark stains and spots of lichen.
        let rock = b.plus(place.rockEast, place.rockNorth)
        let stain = b.times(b.times(b.plus(smoothstep(&b, b.plus(my, b.times(c, 0.6)), 0.02, 0.4), -stainMean), mid), -0.4)
        let spots = b.times(smoothstep(&b, b.plus(b.times(mx, 0.8), b.times(c, 0.7)), 0.12, 0.38), rock)

        let meadow = b.times(dryness, place.grass), light = b.plus(moist, b.times(stain, rock))
        // (Stones turn a little warmer where the meadow would be dry.)
        let warm = b.times(b.times(dryness, place.loose), 0.12)
        func sum(_ dry: Float, _ earth: Float, _ lichen: Float) -> String {
            b.plus(b.plus(b.plus(light, b.times(meadow, dry)), b.times(bareness, earth)), b.times(spots, lichen))
        }
        return (b.plus(sum(dry.r, earth.r, lichen.r), warm), sum(dry.g, earth.g, lichen.g), b.minus(sum(dry.b, earth.b, lichen.b), warm))
    }

    // MARK: The road

    /// Metres between two patches, two spots and two clods, and where each is gone.
    static let patch: (length: Float, start: Float, end: Float) = (4.6, 60, 170), spot: (length: Float, start: Float, end: Float) = (0.83, 15, 70)
    static let clod: (length: Float, start: Float, end: Float) = (0.17, 4, 22)

    /// How much mud a surface gets (0 ... 1), and whether it has the ruts of two wheels (else it is trodden in the middle), as in `RoadTextureBaker`.
    static func mud(_ surface: RoadSurface) -> (amount: Float, hasRuts: Bool) {
        switch surface {
        case .mud: (1, false)
        case .trail: (0.9, false)
        case .track: (0.85, true)
        case .forestTrail: (0.75, false)
        case .gravel: (0.45, true)
        case .gravelPath: (0.45, false)
        case .rocky: (0.4, false)
        case .meadow: (0.65, true)
        case .sand: (0.35, false)
        case .asphalt, .pavedPath: (0.16, true)
        case .boardwalk: (0, false)
        }
    }

    /// The mud of a road at a place: how wet and dark it is, how much of a dry crust it has (both 0 ... 1), the clods (about -0.4 ... 0.4, 0 on average, none in
    /// the wet), and how much of all that the surface has (0 ... 1).
    struct Mud { var wet: String, crust: String, clods: String, amount: String }

    static func mud(_ b: inout ReflectionGraph.Builder, at place: SurfaceFinish.Place) -> Mud {
        // The kind of surface comes as a number: 1 for its own code, 0 for all others.
        var amount = "", ruts = ""
        for surface in RoadSurface.allCases {
            let mud = mud(surface)
            guard mud.amount > 0 else { continue }
            let off = b.number("ND_absval_float", ["float in -> " + b.plus(place.input(.finishKind), -surface.finishCode)])
            let own = b.plus(b.times(b.clamp(off, 0, 1), -1), 1)
            amount = amount.isEmpty ? b.times(own, mud.amount) : b.plus(amount, b.times(own, mud.amount))
            if mud.hasRuts { ruts = ruts.isEmpty ? own : b.plus(ruts, own) }
        }
        let a = noise3(&b, place, 1 / patch.length, shift: (17.13, 5.77), bend: nil)
        let m = noise3(&b, place, 1 / spot.length, shift: (2.41, 29.63), bend: (a.x, a.z, 0.8))
        let c = noise1(&b, place, 1 / clod.length, shift: (7.19, 3.87), bend: (m.x, m.z, 0.7))
        let mid = fade(&b, place.away, spot.start, spot.end), near = fade(&b, place.away, clod.start, clod.end)

        // Across the road (0 ... 1): wheels go left and right of the middle, feet and narrow tyres in it; never quite straight.
        let uv = b.add("ND_separate2_vector2", [("float", "outx"), ("float", "outy")], ["float2 in -> " + b.add("ND_texcoord_vector2", [("float2", "out")], ["int index = 0"]) + "out"])
        let side = b.number("ND_absval_float", ["float in -> " + b.plus(b.plus(uv + "outx", b.times(a.z, 0.08)), -0.5)])
        let wheel = b.plus(b.times(smoothstep(&b, b.number("ND_absval_float", ["float in -> " + b.plus(side, -0.22)]), 0.03, 0.16), -1), 1)
        let foot = b.plus(b.times(smoothstep(&b, side, 0.06, 0.34), -1), 1)
        let pressed = b.plus(b.times(wheel, ruts), b.times(foot, b.plus(b.times(ruts, -1), 1)))

        let level = b.plus(b.plus(b.times(a.x, 0.75), b.times(b.times(m.x, mid), 0.6)), b.plus(b.times(pressed, 0.34), b.times(b.times(c, near), 0.15)))
        let wet = smoothstep(&b, level, 0.1, 0.44)
        let crust = b.times(smoothstep(&b, b.plus(b.plus(b.times(b.times(m.y, mid), 0.8), b.times(a.y, 0.5)), b.times(b.times(c, near), 0.25)), 0.08, 0.36), b.plus(b.times(wet, -1), 1))
        let clods = b.times(b.times(c, near), b.plus(b.times(wet, -0.75), 1))
        return Mud(wet: wet, crust: crust, clods: clods, amount: amount)
    }

    /// The shares of the road that are wet and have a crust on average (measured, `SurfaceNoiseTests`).
    private static let wetMean: Float = 0.36, crustMean: Float = 0.17

    private static func road(_ b: inout ReflectionGraph.Builder, at place: SurfaceFinish.Place) -> Change {
        let mud = mud(&b, at: place), rain = place.input(.finishWet)
        let share = b.times(b.times(mud.amount, fade(&b, place.away, patch.start, patch.end)), b.plus(b.times(rain, 0.45), 0.55))
        // Wet earth is darker and browner; in rain hardly anything is dry.
        let dark = b.times(b.plus(mud.wet, -wetMean), -0.62), pale = b.times(b.plus(mud.crust, -crustMean), b.plus(b.times(rain, -0.2), 0.42))
        let light = b.plus(b.plus(dark, pale), b.times(mud.clods, 0.75)), brown = b.times(b.plus(mud.wet, -wetMean), 0.1)
        return (b.times(b.plus(light, brown), share), b.times(light, share), b.times(b.minus(light, brown), share))
    }

    // MARK: Nodes

    private static func smoothstep(_ b: inout ReflectionGraph.Builder, _ v: String, _ low: Float, _ high: Float) -> String {
        b.number("ND_smoothstep_float", ["float in -> \(v)", "float low = \(low)", "float high = \(high)"])
    }
    /// 1 near the eye, 0 from `end` metres on.
    private static func fade(_ b: inout ReflectionGraph.Builder, _ away: String, _ start: Float, _ end: Float) -> String { b.plus(b.times(smoothstep(&b, away, start, end), -1), 1) }

    /// The place in a noise seen from above. `bend`: noise that moves it, and how far.
    private static func spot(_ b: inout ReflectionGraph.Builder, _ place: SurfaceFinish.Place, _ scale: Float, _ shift: (Float, Float), _ bend: (x: String, z: String, by: Float)?) -> String {
        var x = b.plus(b.times(place.world.x, scale), shift.0), z = b.plus(b.times(place.world.z, scale), shift.1)
        if let bend { x = b.plus(x, b.times(bend.x, bend.by)); z = b.plus(z, b.times(bend.z, bend.by)) }
        return b.add("ND_combine2_vector2", [("float2", "out")], ["float in1 -> \(x)", "float in2 -> \(z)"]) + "out"
    }
    /// Three noises in one node: about -0.7 ... 0.7, 0 on average. (Noise in the plane costs half of one in space.)
    private static func noise3(_ b: inout ReflectionGraph.Builder, _ place: SurfaceFinish.Place, _ scale: Float, shift: (Float, Float),
                               bend: (x: String, z: String, by: Float)?) -> (x: String, y: String, z: String) {
        let at = spot(&b, place, scale, shift, bend)
        return b.parts(b.vector("ND_noise2d_vector3", ["float2 texcoord -> \(at)"]))
    }
    private static func noise1(_ b: inout ReflectionGraph.Builder, _ place: SurfaceFinish.Place, _ scale: Float, shift: (Float, Float), bend: (x: String, z: String, by: Float)) -> String {
        let at = spot(&b, place, scale, shift, bend)
        return b.number("ND_noise2d_float", ["float2 texcoord -> \(at)"])
    }
}
