// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Where roads meet: one patch of asphalt that fills the corners between the arms (with rounded kerbs), a stop line and a zebra crossing on the
/// arms that have to give way. Engine-neutral, in the object palette like the streets.
public enum JunctionMesh {
    /// One road that leaves the junction.
    public struct Arm: Sendable, Equatable {
        /// Unit vector (east, north) pointing away from the centre.
        public var direction: SIMD2<Double>
        public var halfWidth: Double
        /// The arm has to give way: a stop line is drawn.
        public var yields: Bool
        /// A zebra crossing is drawn in front of the stop line.
        public var crossing: Bool

        public init(direction: SIMD2<Double>, halfWidth: Double, yields: Bool = false, crossing: Bool = false) {
            self.direction = direction
            self.halfWidth = halfWidth
            self.yields = yields
            self.crossing = crossing
        }
    }

    /// The outline of the patch: corner points around the centre (counter-clockwise), and for each arm (same order as the input) the
    /// distance along it where the patch ends.
    public struct Shape: Sendable {
        public var polygon: [SIMD2<Double>] = []
        public var reach: [Double] = []
    }

    /// How far the patch lies above the terrain; the ride's own road floats 0.45 m above it, so it covers the part of the patch under it.
    static let patchLift = 0.38
    static let markingLift = 0.41
    /// How far the kerbs reach past the corner point along the arms (the radius of the rounding).
    public static let fillet = 3.0
    /// The corners that are rounded with a curve: gaps between arms outside this range (nearly straight or sharp) are cut straight, so a street that
    /// joins at a shallow angle does not spread a patch of 17 m along the road (the ride's road curves away from the straight arm).
    static let roundedGaps: ClosedRange<Double> = (50 * Double.pi / 180)...(160 * Double.pi / 180)

    static func angle(_ v: SIMD2<Double>) -> Double {
        let a = atan2(v.y, v.x)
        return a < 0 ? a + 2 * .pi : a
    }

    static func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.y - a.y * b.x }

    /// The outline for three or more arms; `nil` with fewer.
    public static func shape(arms: [Arm], fillet: Double = JunctionMesh.fillet) -> Shape? {
        let count = arms.count
        guard count >= 3 else { return nil }
        let order = arms.indices.sorted { angle(arms[$0].direction) < angle(arms[$1].direction) }
        var shape = Shape()
        shape.reach = [Double](repeating: 0, count: count)
        for k in 0..<count {
            let ia = order[k], ib = order[(k + 1) % count]
            let a = arms[ia], b = arms[ib]
            var gap = angle(b.direction) - angle(a.direction)
            if gap <= 0 { gap += 2 * .pi }
            // The left edge of arm `a` (as seen from the centre) faces the right edge of arm `b`.
            let leftOfA = SIMD2(-a.direction.y, a.direction.x) * a.halfWidth
            let rightOfB = SIMD2(b.direction.y, -b.direction.x) * b.halfWidth
            var along = max(a.halfWidth, b.halfWidth)
            var alongB = along
            var corner: SIMD2<Double>?
            if roundedGaps.contains(gap) {
                let rhs = rightOfB - leftOfA
                let denominator = cross(a.direction, b.direction)
                if abs(denominator) > 1e-6 {
                    let s = cross(rhs, b.direction) / denominator, u = cross(rhs, a.direction) / denominator
                    if s > 0, u > 0, s < 10, u < 10 {
                        along = s
                        alongB = u
                        corner = leftOfA + a.direction * s
                    }
                }
            }
            let start = leftOfA + a.direction * (along + fillet)
            let end = rightOfB + b.direction * (alongB + fillet)
            shape.polygon.append(start)
            if let corner {
                // A quadratic curve from the kerb of one arm to the other with the corner point as its control point.
                for t in [0.25, 0.5, 0.75] {
                    shape.polygon.append(start * ((1 - t) * (1 - t)) + corner * (2 * (1 - t) * t) + end * (t * t))
                }
            }
            shape.polygon.append(end)
            shape.reach[ia] = max(shape.reach[ia], along + fillet)
            shape.reach[ib] = max(shape.reach[ib], alongB + fillet)
        }
        return shape
    }

    /// Adds the patch and the markings of a junction at `center`. `false` when a terrain height is missing (nothing is added then).
    @discardableResult
    public static func add(center: SIMD2<Double>, arms: [Arm], palette: Int, heightAt: (_ east: Double, _ north: Double) -> Double?,
                           into mesh: inout MeshData) -> Bool {
        add(center: center, arms: arms, heightAt: heightAt, into: &mesh) { mesh, middle, a, b in
            mesh.addFlatTriangle(middle, a, b, uv: ObjectPalette.uv(palette), awayFrom: (middle + a + b) / 3 - SIMD3<Float>(0, 1, 0))
        }
    }

    /// The same with the patch in `StreetTexture` (into `surface`; the markings go into `mesh`), with remains of snow above `snowLine`.
    static func add(center: SIMD2<Double>, arms: [Arm], snowLine: Double, heightAt: (Double, Double) -> Double?, into mesh: inout MeshData,
                    surface: inout MeshData) -> Bool {
        var patch = MeshData()
        let done = add(center: center, arms: arms, heightAt: heightAt, into: &mesh) { _, middle, a, b in
            let look: StreetLook = Double(middle.y) > snowLine ? .junctionSnow : .side
            // (Laid on from above, 24 m wide: more than a junction has.)
            patch.addStreetTriangle([middle, a, b].map { p in
                (p, StreetTexture.uv(look, across: 0.5 + Double(p.x - middle.x) / 24, along: Double(p.z - middle.z)))
            })
        }
        surface.append(patch)
        return done
    }

    private static func add(center: SIMD2<Double>, arms: [Arm], heightAt: (Double, Double) -> Double?, into mesh: inout MeshData,
                            face: (inout MeshData, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) -> Void) -> Bool {
        guard let outline = Self.shape(arms: arms), let centreHeight = heightAt(center.x, center.y) else { return false }
        var corners: [SIMD3<Float>] = []
        for offset in outline.polygon {
            let p = center + offset
            guard let h = heightAt(p.x, p.y) else { return false }
            corners.append(SIMD3(Float(p.x), Float(h + patchLift), Float(-p.y)))
        }
        let middle = SIMD3(Float(center.x), Float(centreHeight + patchLift), Float(-center.y))
        for i in corners.indices {
            let a = corners[i], b = corners[(i + 1) % corners.count]
            face(&mesh, middle, a, b)
        }
        for (index, arm) in arms.enumerated() where arm.yields {
            markings(center: center, arm: arm, reach: outline.reach[index], heightAt: heightAt, fallback: centreHeight, into: &mesh)
        }
        return true
    }

    /// A zebra crossing (stripes along the arm, across its width) just past the end of the patch and a stop line in front of it, on the
    /// lane that drives towards the junction (the left side of an arm that points away: right-hand traffic).
    static func markings(center: SIMD2<Double>, arm: Arm, reach: Double, heightAt: (Double, Double) -> Double?, fallback: Double, into mesh: inout MeshData) {
        let white = ObjectPalette.Index.postWhite
        let d = arm.direction
        let left = SIMD2(-d.y, d.x)
        var start = reach + 0.3
        if arm.crossing {
            let stripes = min(max(Int((arm.halfWidth * 2 - 0.6) / 1.0), 3), 7)
            let first = -Double(stripes - 1) / 2
            for i in 0..<stripes {
                quad(center: center + d * (start + 1.5) + left * ((first + Double(i)) * 0.95), along: d, length: 3, across: left, width: 0.5,
                     palette: white, heightAt: heightAt, fallback: fallback, into: &mesh)
            }
            start += 3.9
        }
        quad(center: center + d * start + left * (arm.halfWidth / 2), along: d, length: 0.4, across: left, width: arm.halfWidth - 0.3,
             palette: white, heightAt: heightAt, fallback: fallback, into: &mesh)
    }

    /// A flat rectangle on the ground, `length` along `along` and `width` along `across`.
    static func quad(center: SIMD2<Double>, along: SIMD2<Double>, length: Double, across: SIMD2<Double>, width: Double, palette: Int,
                     heightAt: (Double, Double) -> Double?, fallback: Double, into mesh: inout MeshData) {
        func corner(_ a: Double, _ b: Double) -> SIMD3<Float> {
            let p = center + along * (a * length / 2) + across * (b * width / 2)
            return SIMD3(Float(p.x), Float((heightAt(p.x, p.y) ?? fallback) + markingLift), Float(-p.y))
        }
        let a = corner(-1, -1), b = corner(1, -1), c = corner(1, 1), e = corner(-1, 1)
        mesh.addFlatQuad(a, b, c, e, uv: ObjectPalette.uv(palette), awayFrom: (a + c) / 2 - SIMD3<Float>(0, 1, 0))
    }
}
