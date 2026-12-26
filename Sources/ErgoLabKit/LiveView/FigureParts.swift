// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// One cross-section of a smooth body part: an ellipse around `centre`, in the plane spanned by `right` and `up` (unit vectors that are
/// perpendicular to each other and to the direction of the part), with the two radii.
public struct LoftSection: Sendable {
    public var centre: SIMD3<Float>
    public var right: SIMD3<Float>
    public var up: SIMD3<Float>
    public var radiusRight: Float
    public var radiusUp: Float

    public init(centre: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, radiusRight: Float, radiusUp: Float) {
        self.centre = centre
        self.right = right
        self.up = up
        self.radiusRight = radiusRight
        self.radiusUp = radiusUp
    }
}

/// Smooth parts for the figures: limbs, torsos, heads and wheels are lofted through elliptical cross-sections, with a normal at every
/// vertex (the average over the faces around it), so that the figure is round and its shading (see `ObjectPalette.shadeCoordinate`) runs
/// smoothly over it instead of showing boxes.
extension MeshData {
    /// A surface through the sections, `sides` points around each. A section with radius 0 is a pole (a rounded end). `closed` joins the last
    /// section to the first (a ring such as a tyre). Every vertex needs a normal, so the mesh must have normals already (or be empty).
    public mutating func addLoft(_ sections: [LoftSection], sides: Int, paletteIndex: Int, closed: Bool = false) {
        guard sections.count >= 2, sides >= 3 else { return }
        let uv = ObjectPalette.uv(paletteIndex)
        let base = positions.count
        for section in sections {
            for i in 0..<sides {
                let angle = 2 * Float.pi * Float(i) / Float(sides)
                let across: SIMD3<Float> = section.right * (cos(angle) * section.radiusRight)
                let along: SIMD3<Float> = section.up * (sin(angle) * section.radiusUp)
                positions.append(section.centre + across + along)
            }
        }
        var vertexNormals = [SIMD3<Float>](repeating: SIMD3<Float>(0, 0, 0), count: sections.count * sides)
        let pairs = closed ? sections.count : sections.count - 1
        for r in 0..<pairs {
            let next = (r + 1) % sections.count
            // The faces face away from the centre of the wider of the two sections (a pole has no width to speak of).
            let thisWidth = sections[r].radiusRight + sections[r].radiusUp, nextWidth = sections[next].radiusRight + sections[next].radiusUp
            let reference = thisWidth >= nextWidth ? sections[r].centre : sections[next].centre
            for i in 0..<sides {
                let j = (i + 1) % sides
                let a = r * sides + i, b = r * sides + j, c = next * sides + j, d = next * sides + i
                for corners in [[a, b, c], [a, c, d]] {
                    let p0 = positions[base + corners[0]], p1 = positions[base + corners[1]], p2 = positions[base + corners[2]]
                    var normal = simd_cross(p1 - p0, p2 - p0)
                    guard simd_length(normal) > 1e-9 else { continue }
                    var order = corners
                    let centroid = (p0 + p1 + p2) / 3
                    if simd_dot(normal, centroid - reference) < 0 {
                        order = [corners[0], corners[2], corners[1]]
                        normal = -normal
                    }
                    for index in order {
                        vertexNormals[index] += normal
                        indices.append(UInt32(base + index))
                    }
                }
            }
        }
        for normal in vertexNormals {
            let length = simd_length(normal)
            normals.append(length > 1e-9 ? normal / length : SIMD3<Float>(0, 1, 0))
            uvs.append(uv)
        }
    }

    /// A limb from `a` to `b`: the radii (across, and front to back) at evenly spaced stations, rounded at the ends if asked (a dome of two
    /// rings); the ends are open where a neighbouring part hides them. The first axis is the sideways one (x) whenever the limb allows.
    public mutating func addLimb(from a: SIMD3<Float>, to b: SIMD3<Float>, radii: [SIMD2<Float>], sides: Int = 10, paletteIndex: Int,
                                 roundA: Bool = true, roundB: Bool = true) {
        guard radii.count >= 2 else { return }
        let direction = b - a
        let length = simd_length(direction)
        guard length > 1e-4 else { return }
        let axis = direction / length
        var right = SIMD3<Float>(1, 0, 0) - axis * axis.x
        if simd_length(right) < 1e-3 { right = SIMD3<Float>(0, 0, 1) - axis * axis.z }
        right = simd_normalize(right)
        let up = simd_normalize(simd_cross(axis, right))
        func section(_ centre: SIMD3<Float>, _ radius: SIMD2<Float>) -> LoftSection {
            LoftSection(centre: centre, right: right, up: up, radiusRight: radius.x, radiusUp: radius.y)
        }
        var sections: [LoftSection] = []
        let first = radii[0], last = radii[radii.count - 1]
        if roundA {
            let depth = (first.x + first.y) / 2
            for angle: Float in [0, 0.55, 1.1] {
                sections.append(section(a - axis * (depth * cos(angle)), first * sin(angle)))
            }
        }
        for (index, radius) in radii.enumerated() {
            sections.append(section(a + direction * (Float(index) / Float(radii.count - 1)), radius))
        }
        if roundB {
            let depth = (last.x + last.y) / 2
            for angle: Float in [1.1, 0.55, 0] {
                sections.append(section(b + axis * (depth * cos(angle)), last * sin(angle)))
            }
        }
        addLoft(sections, sides: sides, paletteIndex: paletteIndex)
    }

    /// A round bar (or a capsule) of one radius.
    public mutating func addCapsule(from a: SIMD3<Float>, to b: SIMD3<Float>, radius: Float, sides: Int = 8, paletteIndex: Int, rounded: Bool = true) {
        addLimb(from: a, to: b, radii: [SIMD2<Float>(radius, radius), SIMD2<Float>(radius, radius)], sides: sides, paletteIndex: paletteIndex,
                roundA: rounded, roundB: rounded)
    }

    /// An ellipsoid with its poles along `axisY` (a head, a shoe, a saddle); `radii` are along `axisX`, `axisY` and `axisZ`. With `sweep`
    /// under pi only the part from the top pole down to that angle is built (a helmet or a cap: open below).
    public mutating func addEllipsoid(center: SIMD3<Float>, radii: SIMD3<Float>, axisX: SIMD3<Float> = SIMD3<Float>(1, 0, 0),
                                      axisY: SIMD3<Float> = SIMD3<Float>(0, 1, 0), axisZ: SIMD3<Float> = SIMD3<Float>(0, 0, 1),
                                      sides: Int = 12, rings: Int = 8, sweep: Float = Float.pi, paletteIndex: Int) {
        var sections: [LoftSection] = []
        for k in 0...rings {
            let angle = sweep * Float(k) / Float(rings)
            let ring = sin(angle)
            sections.append(LoftSection(centre: center + axisY * (radii.y * cos(angle)), right: axisX, up: axisZ,
                                        radiusRight: radii.x * ring, radiusUp: radii.z * ring))
        }
        addLoft(sections, sides: sides, paletteIndex: paletteIndex)
    }

    /// A ring (a tyre, a rim) around `center`, in the plane perpendicular to `axis`: `radius` from the middle to the middle of the tube, and the
    /// tube's radii (in the plane, and along the axis).
    public mutating func addRing(center: SIMD3<Float>, axis: SIMD3<Float>, radius: Float, tube: SIMD2<Float>, segments: Int = 28, sides: Int = 8,
                                 paletteIndex: Int) {
        let normal = simd_normalize(axis)
        var first = SIMD3<Float>(0, 1, 0) - normal * normal.y
        if simd_length(first) < 1e-3 { first = SIMD3<Float>(1, 0, 0) - normal * normal.x }
        first = simd_normalize(first)
        let second = simd_cross(normal, first)
        var sections: [LoftSection] = []
        for k in 0..<segments {
            let angle = 2 * Float.pi * Float(k) / Float(segments)
            let radial = first * cos(angle) + second * sin(angle)
            sections.append(LoftSection(centre: center + radial * radius, right: radial, up: normal, radiusRight: tube.x, radiusUp: tube.y))
        }
        addLoft(sections, sides: sides, paletteIndex: paletteIndex, closed: true)
    }
}

/// The parts of a person, shared by the cyclist and the runner: legs with shorts and socks, shoes, a torso with a jersey, arms with sleeves,
/// hands with fingers, a head with a face, ears, hair, a helmet or a cap and sunglasses. Everything is in scene coordinates (x right, y up,
/// forward is -z) and in the object palette.
public enum HumanParts {
    typealias Index = ObjectPalette.Index

    static func circle(_ radius: Float) -> SIMD2<Float> { SIMD2<Float>(radius, radius) }

    /// The torso frame that the arms and the decorations hang on.
    public struct Torso {
        public var hip: SIMD3<Float>
        public var spine: SIMD3<Float>
        public var length: Float
        public var right: SIMD3<Float>
        /// Perpendicular to the spine, towards the belly (down and forward on a leaning rider).
        public var belly: SIMD3<Float>

        public func point(_ t: Float) -> SIMD3<Float> { hip + spine * (length * t) }
        public func shoulder(_ side: Float) -> SIMD3<Float> { point(0.95) + right * (side * 0.178) }
    }

    public static func leg(_ mesh: inout MeshData, hip: SIMD3<Float>, knee: SIMD3<Float>, ankle: SIMD3<Float>, shorts: Int, shortsReach: Float,
                           skin: Int = ObjectPalette.Index.skin, sock: Int = ObjectPalette.Index.postWhite) {
        func thigh(_ t: Float) -> Float { 0.100 - 0.044 * t + 0.010 * sin(Float.pi * t) }
        let reach = shortsReach
        let hem = hip + (knee - hip) * reach
        mesh.addLimb(from: hip, to: hem, radii: [circle(thigh(0) + 0.004), circle(thigh(reach * 0.5) + 0.007), circle(thigh(reach) + 0.008)], sides: 12,
                     paletteIndex: shorts, roundA: true, roundB: false)
        let skinStart = hip + (knee - hip) * max(reach - 0.04, 0)
        mesh.addLimb(from: skinStart, to: knee, radii: [circle(thigh(max(reach - 0.04, 0))), circle(thigh(0.5 + reach * 0.5)), circle(thigh(1))],
                     sides: 10, paletteIndex: skin, roundA: false, roundB: true)
        let shin = ankle - knee
        mesh.addLimb(from: knee, to: knee + shin * 0.56, radii: [circle(0.054), circle(0.061), circle(0.047)], sides: 10, paletteIndex: skin,
                     roundA: false, roundB: false)
        mesh.addLimb(from: knee + shin * 0.5, to: ankle, radii: [circle(0.050), circle(0.040), circle(0.031)], sides: 10, paletteIndex: sock,
                     roundA: false, roundB: true)
    }

    /// A shoe with its sole: `ankle` is the ankle joint, `forward` the direction of the toes, `soleDrop` the distance from the ankle down to the
    /// bottom of the sole.
    public static func shoe(_ mesh: inout MeshData, ankle: SIMD3<Float>, forward: SIMD3<Float>, soleDrop: Float, upper: Int, sole: Int, strap: Int) {
        let toes = simd_normalize(forward)
        let up = SIMD3<Float>(0, 1, 0)
        let right = simd_normalize(simd_cross(toes, up))
        let bottom = ankle - up * soleDrop
        mesh.addEllipsoid(center: bottom + up * 0.046 + toes * 0.05, radii: SIMD3<Float>(0.043, 0.118, 0.042), axisX: right, axisY: toes, axisZ: up,
                          sides: 10, rings: 8, paletteIndex: upper)
        mesh.addEllipsoid(center: bottom + up * 0.012 + toes * 0.05, radii: SIMD3<Float>(0.046, 0.128, 0.014), axisX: right, axisY: toes, axisZ: up,
                          sides: 10, rings: 6, paletteIndex: sole)
        mesh.addEllipsoid(center: ankle - toes * 0.012, radii: SIMD3<Float>(0.042, 0.036, 0.045), axisX: right, axisY: up, axisZ: toes,
                          sides: 10, rings: 5, paletteIndex: upper)
        for offset: Float in [0.05, 0.10] {
            let centre = ankle - up * (soleDrop * 0.45) + toes * offset
            mesh.addCapsule(from: centre - right * 0.036, to: centre + right * 0.036, radius: 0.007, sides: 6, paletteIndex: strap)
        }
    }

    /// Shorts, jersey, neck-line and shoulders, from `hip` to the shoulder line (`neck`). Returns the frame for arms and decorations.
    @discardableResult
    public static func torso(_ mesh: inout MeshData, hip: SIMD3<Float>, neck: SIMD3<Float>, jersey: Int, shorts: Int) -> Torso {
        let along = neck - hip
        let length = max(simd_length(along), 0.1)
        let spine = along / length
        let right = SIMD3<Float>(1, 0, 0)
        let belly = simd_normalize(simd_cross(spine, right))
        let frame = Torso(hip: hip, spine: spine, length: length, right: right, belly: belly)
        func section(_ t: Float, _ across: Float, _ depth: Float) -> LoftSection {
            LoftSection(centre: frame.point(t), right: right, up: belly, radiusRight: across, radiusUp: depth)
        }
        mesh.addLoft([section(-0.30, 0, 0), section(-0.22, 0.090, 0.070), section(-0.10, 0.150, 0.108), section(0.02, 0.160, 0.113),
                      section(0.14, 0.150, 0.104)], sides: 14, paletteIndex: shorts)
        mesh.addLoft([section(0.08, 0.156, 0.109), section(0.24, 0.148, 0.101), section(0.52, 0.160, 0.110), section(0.80, 0.182, 0.113),
                      section(0.95, 0.188, 0.100), section(1.03, 0.140, 0.083), section(1.09, 0.062, 0.056), section(1.12, 0, 0)],
                     sides: 14, paletteIndex: jersey)
        return frame
    }

    /// An arm: a rounded shoulder and a sleeve over the upper arm, then bare skin to the wrist.
    public static func arm(_ mesh: inout MeshData, shoulder: SIMD3<Float>, elbow: SIMD3<Float>, wrist: SIMD3<Float>, sleeve: Int,
                           skin: Int = ObjectPalette.Index.skin, sleeveReach: Float = 0.6) {
        mesh.addEllipsoid(center: shoulder, radii: SIMD3<Float>(0.060, 0.060, 0.060), sides: 10, rings: 6, paletteIndex: sleeve)
        let upper = elbow - shoulder
        mesh.addLimb(from: shoulder, to: shoulder + upper * sleeveReach, radii: [circle(0.056), circle(0.052)], sides: 10, paletteIndex: sleeve,
                     roundA: false, roundB: false)
        mesh.addLimb(from: shoulder + upper * max(sleeveReach - 0.05, 0), to: elbow, radii: [circle(0.044), circle(0.040)], sides: 10,
                     paletteIndex: skin, roundA: false, roundB: true)
        mesh.addLimb(from: elbow, to: wrist, radii: [circle(0.040), circle(0.037), circle(0.027)], sides: 10, paletteIndex: skin, roundA: false, roundB: true)
    }

    /// A hand (or a glove): the palm, four fingers curled towards `curl`, and a thumb. `along` runs from the wrist to the knuckles.
    public static func hand(_ mesh: inout MeshData, wrist: SIMD3<Float>, along: SIMD3<Float>, across: SIMD3<Float>, curl: SIMD3<Float>, colour: Int) {
        let forward = simd_normalize(along)
        var sideways = across - forward * simd_dot(across, forward)
        if simd_length(sideways) < 1e-3 { sideways = simd_cross(forward, SIMD3<Float>(0, 1, 0)) }
        sideways = simd_normalize(sideways)
        let thick = simd_normalize(simd_cross(forward, sideways))
        let bend = simd_dot(curl, thick) >= 0 ? thick : -thick
        mesh.addEllipsoid(center: wrist + forward * 0.055, radii: SIMD3<Float>(0.040, 0.058, 0.022), axisX: sideways, axisY: forward, axisZ: thick,
                          sides: 10, rings: 6, paletteIndex: colour)
        for i in 0..<4 {
            let start = wrist + forward * 0.098 + sideways * ((Float(i) - 1.5) * 0.0185)
            let end = start + forward * 0.03 + bend * 0.034
            mesh.addCapsule(from: start, to: end, radius: 0.0088, sides: 6, paletteIndex: colour)
        }
        let thumbStart = wrist + forward * 0.03 + sideways * 0.036
        mesh.addCapsule(from: thumbStart, to: thumbStart + forward * 0.04 + sideways * 0.008 + bend * 0.012, radius: 0.0115, sides: 6, paletteIndex: colour)
    }

    public enum HeadGear: Sendable { case helmet, cap }

    /// A head looking along `forward`: skull, jaw, nose, ears, hair under a cap, a helmet with vents and straps or a cap with a brim, and
    /// sunglasses. `gearColour` is the colour of the helmet or the cap. The camera mostly sees the back of it.
    public static func head(_ mesh: inout MeshData, centre: SIMD3<Float>, forward: SIMD3<Float>, up upHint: SIMD3<Float>, gear: HeadGear, gearColour: Int,
                            skin: Int = ObjectPalette.Index.skin, hair: Int = ObjectPalette.Index.trunk) {
        let f = simd_normalize(forward)
        let right = simd_normalize(simd_cross(f, upHint))
        let u = simd_normalize(simd_cross(right, f))
        func at(_ r: Float, _ height: Float, _ ahead: Float) -> SIMD3<Float> { centre + right * r + u * height + f * ahead }
        func blob(_ c: SIMD3<Float>, _ radii: SIMD3<Float>, _ colour: Int, sweep: Float = Float.pi, sides: Int = 12, rings: Int = 8) {
            mesh.addEllipsoid(center: c, radii: radii, axisX: right, axisY: u, axisZ: f, sides: sides, rings: rings, sweep: sweep, paletteIndex: colour)
        }
        blob(at(0, 0.010, -0.005), SIMD3<Float>(0.078, 0.108, 0.096), skin, sides: 16, rings: 10)           // skull
        blob(at(0, -0.075, 0.030), SIMD3<Float>(0.062, 0.050, 0.065), skin, sides: 12, rings: 6)            // jaw
        blob(at(0, -0.020, 0.095), SIMD3<Float>(0.014, 0.026, 0.022), skin, sides: 8, rings: 5)             // nose
        for side: Float in [-1, 1] {
            blob(at(side * 0.077, -0.005, -0.005), SIMD3<Float>(0.010, 0.027, 0.019), skin, sides: 8, rings: 5)   // ears
        }
        // Shell of the helmet or the cap: the top of an ellipsoid. `shell(x, f)` is its height at a spot, for the vents.
        func shell(_ x: Float, _ ahead: Float) -> Float {
            let inside = 1 - (x / 0.090) * (x / 0.090) - ((ahead + 0.012) / 0.122) * ((ahead + 0.012) / 0.122)
            return 0.045 + 0.088 * max(inside, 0).squareRoot()
        }
        switch gear {
        case .helmet:
            blob(at(0, 0.045, -0.012), SIMD3<Float>(0.090, 0.088, 0.122), gearColour, sweep: 1.75, sides: 16, rings: 8)
            for x: Float in [-0.036, 0, 0.036] {
                var previous = at(x, shell(x, -0.07) + 0.002, -0.07)
                for ahead: Float in [0, 0.07] {
                    let next = at(x, shell(x, ahead) + 0.002, ahead)
                    mesh.addCapsule(from: previous, to: next, radius: 0.008, sides: 6, paletteIndex: Index.tyre)
                    previous = next
                }
            }
            for side: Float in [-1, 1] {
                mesh.addCapsule(from: at(side * 0.080, 0.02, 0.01), to: at(side * 0.046, -0.085, 0.04), radius: 0.004, sides: 5, paletteIndex: Index.tyre)
            }
        case .cap:
            blob(at(0, 0.0, -0.018), SIMD3<Float>(0.083, 0.105, 0.100), hair, sweep: 2.0, sides: 16, rings: 8)
            blob(at(0, 0.045, -0.012), SIMD3<Float>(0.090, 0.088, 0.122), gearColour, sweep: 1.7, sides: 16, rings: 8)
            blob(at(0, 0.030, 0.118), SIMD3<Float>(0.066, 0.007, 0.056), gearColour, sides: 12, rings: 4)
        }
        blob(at(0, 0.012, 0.083), SIMD3<Float>(0.071, 0.021, 0.020), Index.window, sides: 12, rings: 5)       // sunglasses
        for side: Float in [-1, 1] {
            mesh.addCapsule(from: at(side * 0.071, 0.012, 0.07), to: at(side * 0.079, 0.010, -0.010), radius: 0.004, sides: 5, paletteIndex: Index.tyre)
        }
    }

    /// The neck from the shoulder line up to the head.
    public static func neck(_ mesh: inout MeshData, from base: SIMD3<Float>, to top: SIMD3<Float>, skin: Int = ObjectPalette.Index.skin) {
        mesh.addLimb(from: base, to: top, radii: [circle(0.056), circle(0.048)], sides: 10, paletteIndex: skin, roundA: false, roundB: false)
    }
}
