// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Streets, paths, railway lines and platforms from the map as flat ribbons laid on the terrain, in the object palette (so they share
/// the material of the houses and plants and fade into fog with them). The ride's own road is not drawn here: stretches of a street
/// that run along the route are left out.
public enum StreetMesh {
    public struct Result: Sendable {
        public var mesh = MeshData()
        /// The surfaces of the streets with places in `StreetTexture` (only when built `textured`, otherwise they are in `mesh`).
        public var roads = MeshData()
        /// Streets left out because the terrain heights there are not loaded yet.
        public var skipped = 0
    }

    /// How far a street floats above the terrain surface (the terrain mesh is coarser than the height samples).
    static let streetLift = 0.35
    /// Width of the pavement beside a street that has one.
    static let pavementWidth = 1.8
    static let platformHeight = 0.9

    /// `roadWidth` is the width of the ride's own road (its junctions with the streets get the corner patches). The streets near the route
    /// (no `minimumDistance`) reach up to the edge of the ride's road and get patches, markings and roundabout islands; the roads of the
    /// distance (`minimumDistance`) stay simple ribbons. `textured`: the surfaces go into `roads`, with snow above `snowLine`.
    public static func build(streets: [OSMStreet], railways: [OSMRailway], heightAt: (_ east: Double, _ north: Double) -> Double?,
                             avoiding route: LocalRoute? = nil, reach: Double = 280, limit: Int = 1500, minimumDistance: Double? = nil,
                             spacing: Double = 6, drawsWhatIsKnown: Bool = false, roadWidth: Double = 6, bridges: [OSMBridge] = [],
                             tunnels: [OSMTunnel] = [], surfaces: RouteSurfaces? = nil, textured: Bool = false, snowLine: Double = .infinity) -> Result {
        var result = Result()
        var drawn = 0
        let detailed = minimumDistance == nil
        // The bridges that cross the ride, and the ways that climb up to them.
        var raises: [Int: Double] = [:], railRaises: [Int: Double] = [:], ramps = Overpass.Ramps(), railRamps = Overpass.Ramps()
        if detailed, let route {
            let crossing = bridges.indices.filter { isNear(resample(bridges[$0].points, spacing: 2), route: route, reach: 4) && !BridgeMesh.routeRunsAlong(bridges[$0], route: route) }
            let crossingRails = railways.indices.filter { railways[$0].isBridge && !railways[$0].isPlatform && isNear(resample(railways[$0].points, spacing: 2), route: route, reach: 4) }
            if !(crossing.isEmpty && crossingRails.isEmpty) {
                let inTunnel = TunnelMesh.routeIntervals(route: route, tunnels: tunnels, from: 0, to: route.totalMeters)
                let onBridge = BridgeMesh.routeIntervals(route: route, bridges: bridges, from: 0, to: route.totalMeters)
                func raise(_ points: [SIMD2<Double>], _ lift: Double) -> Double {
                    guard let extra = Overpass.raise(of: points, lift: lift, route: route, tunnels: inTunnel, bridges: onBridge, heightAt: heightAt) else {
                        result.skipped += 1
                        return 0
                    }
                    return extra
                }
                for i in crossing { raises[i] = raise(bridges[i].points, streetLift) }
                for i in crossingRails { railRaises[i] = raise(railways[i].points, 0.28) }
                ramps = Overpass.Ramps(ways: streets.map(\.points), bridges: raises.map { (bridges[$0.key].points, $0.value) }, length: 60, route: route)
                railRamps = Overpass.Ramps(ways: railways.filter { !$0.isPlatform && !$0.isTunnel && !$0.isBridge }.map(\.points),
                                           bridges: railRaises.map { (railways[$0.key].points, $0.value) }, length: 120, route: nil)
            }
        }
        // The route comes from a routing service and can lie metres beside the road the map draws: the street ends that belong to it move
        // onto the route first, so that they meet the ride's road and get a patch.
        let placed: [OSMStreet]
        if detailed, let route { placed = snapped(streets, route: route) } else { placed = streets }
        var contacts: [RouteContact] = []
        var shown: [OSMStreet] = []
        for street in placed {
            guard drawn < limit else { break }
            if reach > 0, let route, !isNear(street.points, route: route, reach: reach) { continue }
            drawn += 1
            // Near the route the road the ride follows must not be drawn twice (9 m); the roads of the distance start where the detail pieces
            // end (`minimumDistance`).
            let clearance = minimumDistance ?? (street.kind == .path ? 4.5 : 9.0)
            let colour = paletteIndex(for: street)
            let circle = detailed ? roundabout(street) : nil
            let width = circle != nil ? max(street.kind.width, roundaboutWidth) : street.kind.width
            let lineSpacing = circle.map { min(spacing, max(2.5, $0.radius * 0.35)) } ?? spacing
            var shownStreet = street
            if circle != nil { shownStreet.kind = street.kind.width >= roundaboutWidth ? street.kind : .secondary }
            shown.append(shownStreet)
            let cut: [[SIMD2<Double>]]
            if detailed {
                cut = streetRuns(street.points, route: route, clearance: clearance, halfRoad: roadWidth / 2, spacing: lineSpacing,
                                 isPath: street.kind == .path, width: width, surfaces: surfaces, contacts: &contacts)
            } else {
                cut = runs(street.points, avoiding: route, clearance: clearance, spacing: spacing)
            }
            for run in cut {
                // The roads of the distance are drawn as far as the terrain heights are known (the rest comes when more tiles are in).
                let pieces = drawsWhatIsKnown ? knownPieces(run, heightAt) : [run]
                if drawsWhatIsKnown, pieces.count != 1 || pieces[0].count != run.count { result.skipped += 1 }
                for piece in pieces {
                    guard let heights = heights(piece, heightAt) else { result.skipped += 1; continue }
                    let raised = ramps.isEmpty ? [] : ramps.raises(piece, on: street.points)
                    Overpass.walls(piece, heights: heights, raised: raised, width: width, lift: streetLift, heightAt: heightAt, into: &result.mesh)
                    if textured {
                        surface(piece, heights: heights, width: width, look: StreetLook.look(of: street, isRing: circle != nil), snowLine: snowLine,
                                raised: raised, heightAt: heightAt, into: &result.roads)
                    } else {
                        ribbon(piece, heights: heights, width: width, offset: 0, lift: streetLift, palette: colour, raised: raised, heightAt: heightAt, into: &result.mesh)
                    }
                    // Pavements of the other streets (the ride's own road gets its pavement in `SceneryChunk`): a strip beside each tagged side.
                    if detailed, street.sidewalks.any, circle == nil {
                        let offset = width / 2 + pavementWidth / 2
                        if street.sidewalks.left {
                            ribbon(piece, heights: heights, width: pavementWidth, offset: offset, lift: streetLift + 0.1, palette: ObjectPalette.Index.footpath, raised: raised,
                                   heightAt: heightAt, into: &result.mesh)
                        }
                        if street.sidewalks.right {
                            ribbon(piece, heights: heights, width: pavementWidth, offset: -offset, lift: streetLift + 0.1, palette: ObjectPalette.Index.footpath, raised: raised,
                                   heightAt: heightAt, into: &result.mesh)
                        }
                    }
                }
            }
            if let circle {
                if !island(circle, ringWidth: width, route: route, heightAt: heightAt, into: &result.mesh) { result.skipped += 1 }
            }
        }
        if detailed {
            junctions(of: shown, contacts: contacts, route: route, roadWidth: roadWidth, textured: textured, snowLine: snowLine, ramps: ramps, heightAt: heightAt, into: &result)
            // Bridges of the other roads (the ride's own bridge is built with its road chunks).
            for (index, bridge) in bridges.enumerated() {
                if reach > 0, let route, !isNear(bridge.points, route: route, reach: reach) { continue }
                if let route, BridgeMesh.routeRunsAlong(bridge, route: route) { continue }
                let street = OSMStreet(kind: bridge.kind, points: bridge.points)
                var deck = MeshData()
                let look = textured ? StreetLook.look(of: street) : nil
                if !BridgeMesh.addDeck(bridge, width: bridge.kind.width, palette: paletteIndex(for: street), lift: streetLift, look: look, snowLine: snowLine,
                                       raise: raises[index] ?? 0, over: route, heightAt: heightAt, into: &result.mesh, surface: &deck) {
                    result.skipped += 1
                }
                result.roads.append(deck)
            }
        }
        for (index, line) in railways.enumerated() {
            guard drawn < limit * 2 else { break }
            if reach > 0, let route, !isNear(line.points, route: route, reach: reach) { continue }
            drawn += 1
            if line.isTunnel && !line.isPlatform {
                if !railPortals(line, heightAt: heightAt, into: &result.mesh) { result.skipped += 1 }
                continue
            }
            if line.isBridge && !line.isPlatform {
                switch railBridge(line, raise: railRaises[index] ?? 0, over: route, heightAt: heightAt, into: &result.mesh) {
                case .drawn: continue
                case .missingHeights: result.skipped += 1; continue
                case .tooLong: break
                }
            }
            for run in runs(line.points, avoiding: route, clearance: 5) {
                guard let heights = heights(run, heightAt) else { result.skipped += 1; continue }
                if line.isPlatform {
                    platform(run, heights: heights, heightAt: heightAt, into: &result.mesh)
                } else {
                    let raised = railRamps.isEmpty ? [] : railRamps.raises(run, on: line.points)
                    Overpass.walls(run, heights: heights, raised: raised, width: 3.6, lift: 0.28, heightAt: heightAt, into: &result.mesh)
                    ribbon(run, heights: heights, width: 3.6, offset: 0, lift: 0.28, palette: ObjectPalette.Index.ballast, raised: raised, heightAt: heightAt, into: &result.mesh)
                    for side in [-0.72, 0.72] {
                        ribbon(run, heights: heights, width: 0.12, offset: side, lift: 0.37, palette: ObjectPalette.Index.metal, raised: raised, heightAt: heightAt, into: &result.mesh)
                    }
                }
            }
        }
        return result
    }

    /// How far the railway bridges over the ride are raised, and the ramps of the lines that lead to them (as in `build`, for the trains).
    static func railRises(_ railways: [OSMRailway], route: LocalRoute, tunnels: [OSMTunnel], bridges: [OSMBridge], heightAt: (Double, Double) -> Double?) -> (raises: [Int: Double], ramps: Overpass.Ramps) {
        let over = railways.indices.filter { railways[$0].isBridge && !railways[$0].isPlatform && isNear(resample(railways[$0].points, spacing: 2), route: route, reach: 4) }
        guard !over.isEmpty else { return ([:], Overpass.Ramps()) }
        let inTunnel = TunnelMesh.routeIntervals(route: route, tunnels: tunnels, from: 0, to: route.totalMeters), onBridge = BridgeMesh.routeIntervals(route: route, bridges: bridges, from: 0, to: route.totalMeters)
        var raises: [Int: Double] = [:]
        for i in over { raises[i] = Overpass.raise(of: railways[i].points, lift: 0.28, route: route, tunnels: inTunnel, bridges: onBridge, heightAt: heightAt) ?? 0 }
        return (raises, Overpass.Ramps(ways: railways.filter { !$0.isPlatform && !$0.isTunnel && !$0.isBridge }.map(\.points), bridges: raises.map { (railways[$0.key].points, $0.value) }, length: 120, route: nil))
    }

    // MARK: Railway bridges and tunnels

    /// A concrete frame (two cheeks and a lintel with a dark opening) at both ends of a railway tunnel; between them the track is under the
    /// hill and is not drawn. `false` when terrain heights are missing.
    static func railPortals(_ line: OSMRailway, heightAt: (Double, Double) -> Double?, into mesh: inout MeshData) -> Bool {
        guard line.points.count >= 2 else { return true }
        let ends: [(point: SIMD2<Double>, inward: SIMD2<Double>)] = [
            (line.points[0], line.points[1] - line.points[0]),
            (line.points[line.points.count - 1], line.points[line.points.count - 2] - line.points[line.points.count - 1])
        ]
        var portals: [(base: SIMD3<Float>, forward: SIMD3<Float>)] = []
        for end in ends {
            guard let h = heightAt(end.point.x, end.point.y) else { return false }
            let length = simd_length(end.inward)
            guard length > 1e-6 else { continue }
            let d = end.inward / length
            portals.append((SIMD3(Float(end.point.x), Float(h) + 0.28, Float(-end.point.y)), SIMD3(Float(d.x), 0, Float(-d.y))))
        }
        let concrete = ObjectPalette.Index.wallConcrete
        for portal in portals {
            let forward = portal.forward
            let right = SIMD3<Float>(-forward.z, 0, forward.x)
            for side in [Float(-1), 1] {
                mesh.addOrientedBox(base: portal.base + right * (side * 3.4) - SIMD3(0, 0.6, 0), right: right, forward: forward, halfRight: 0.8, halfForward: 0.9,
                                    height: 7.4, paletteIndex: concrete)
            }
            mesh.addOrientedBox(base: portal.base + SIMD3(0, 5.6, 0), right: right, forward: forward, halfRight: 4.2, halfForward: 0.9, height: 1.2,
                                paletteIndex: concrete)
            // The dark opening, a little inside.
            mesh.addOrientedBox(base: portal.base + forward * 0.6, right: right, forward: forward, halfRight: 2.6, halfForward: 0.1, height: 5.6,
                                paletteIndex: ObjectPalette.Index.tyre)
        }
        return true
    }

    enum RailBridgeResult { case drawn, missingHeights, tooLong }

    /// A railway bridge: a level deck between the ground at both ends (concrete slab, parapets, piers where the ground is far below) with
    /// the ballast and rails on it. A bridge under 6 m or over 800 m long is drawn on the ground like any other track.
    static func railBridge(_ line: OSMRailway, raise: Double = 0, over route: LocalRoute? = nil, heightAt: (Double, Double) -> Double?, into mesh: inout MeshData) -> RailBridgeResult {
        guard let first = line.points.first, let last = line.points.last, let startGround = heightAt(first.x, first.y),
              let endGround = heightAt(last.x, last.y) else { return .missingHeights }
        let points = resample(line.points, spacing: 5)
        guard points.count >= 2 else { return .tooLong }
        var cumulative = [0.0]
        for i in 1..<points.count { cumulative.append(cumulative[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)) }
        let total = cumulative[cumulative.count - 1]
        guard total >= 6, total <= 800 else { return .tooLong }
        let bridge = OSMBridge(kind: .service, points: line.points)
        var none = MeshData()
        guard BridgeMesh.addDeck(bridge, width: 4.4, palette: ObjectPalette.Index.ballast, lift: 0.28, look: nil, snowLine: .infinity, raise: raise, over: route,
                                 heightAt: heightAt, into: &mesh, surface: &none) else {
            return .missingHeights
        }
        let levels = cumulative.map { startGround + (endGround - startGround) * $0 / total + raise }
        for side in [-0.72, 0.72] {
            levelRibbon(points, heights: levels, width: 0.12, offset: side, lift: 0.37, palette: ObjectPalette.Index.metal, into: &mesh)
        }
        return .drawn
    }

    /// A ribbon at the given heights (not at the terrain beneath): for the rails on a bridge deck.
    static func levelRibbon(_ points: [SIMD2<Double>], heights: [Double], width: Double, offset: Double, lift: Double, palette: Int, into mesh: inout MeshData) {
        guard points.count >= 2, heights.count == points.count else { return }
        let uv = ObjectPalette.uv(palette)
        var left: [SIMD3<Float>] = [], right: [SIMD3<Float>] = []
        for i in points.indices {
            let e = edges(points, i, width: width, offset: offset)
            left.append(SIMD3(Float(e.left.x), Float(heights[i] + lift), Float(-e.left.y)))
            right.append(SIMD3(Float(e.right.x), Float(heights[i] + lift), Float(-e.right.y)))
        }
        for i in 0..<(points.count - 1) {
            let centre = (left[i] + right[i] + left[i + 1] + right[i + 1]) / 4
            mesh.addFlatQuad(left[i], right[i], right[i + 1], left[i + 1], uv: uv, awayFrom: centre - SIMD3<Float>(0, 1, 0))
        }
    }

    // MARK: Junctions and roundabouts

    /// The width of the carriageway of a roundabout.
    static let roundaboutWidth = 7.0

    /// A place where a street ends at the ride's road: the point on the route, its direction, and which way the street leaves.
    struct RouteContact {
        var point: SIMD2<Double>
        var along: Double
        var tangent: SIMD2<Double>
        var away: SIMD2<Double>
        var width: Double
    }

    /// The centre and mean radius of a roundabout: a closed way of at least six points that is round (4 ... 60 m).
    static func roundabout(_ street: OSMStreet) -> (center: SIMD2<Double>, radius: Double)? {
        guard street.isRoundabout, street.points.count >= 6, let first = street.points.first, let last = street.points.last,
              hypot(first.x - last.x, first.y - last.y) < 0.5 else { return nil }
        let ring = Array(street.points.dropLast())
        let center = ring.reduce(SIMD2<Double>(0, 0), +) / Double(ring.count)
        let radii = ring.map { hypot($0.x - center.x, $0.y - center.y) }
        let mean = radii.reduce(0, +) / Double(radii.count)
        guard mean >= 4, mean <= 60, (radii.max() ?? 0) - (radii.min() ?? 0) < 0.35 * mean else { return nil }
        return (center, mean)
    }

    /// The island in the middle of a roundabout: a light kerb ring, grass inside and a bush in the middle. Left out where the ride's road
    /// crosses it. `false` when terrain heights are missing.
    @discardableResult
    static func island(_ circle: (center: SIMD2<Double>, radius: Double), ringWidth: Double, route: LocalRoute?,
                       heightAt: (Double, Double) -> Double?, into mesh: inout MeshData) -> Bool {
        let inner = circle.radius - ringWidth / 2
        guard inner >= 3 else { return true }
        if let route, route.distanceToRoute(east: circle.center.x, north: circle.center.y, limit: inner + 3) < inner + 1.5 { return true }
        guard let centreHeight = heightAt(circle.center.x, circle.center.y) else { return false }
        let segments = min(max(Int((2 * Double.pi * inner / 3).rounded()), 12), 40)
        let kerbOuter = inner - 0.1, kerbInner = inner - 0.55
        var outer: [SIMD3<Float>] = [], rim: [SIMD3<Float>] = []
        for i in 0..<segments {
            let angle = 2 * Double.pi * Double(i) / Double(segments)
            let direction = SIMD2(cos(angle), sin(angle))
            let a = circle.center + direction * kerbOuter, b = circle.center + direction * kerbInner
            guard let ha = heightAt(a.x, a.y), let hb = heightAt(b.x, b.y) else { return false }
            outer.append(SIMD3(Float(a.x), Float(ha + 0.42), Float(-a.y)))
            rim.append(SIMD3(Float(b.x), Float(hb + 0.44), Float(-b.y)))
        }
        let kerb = ObjectPalette.uv(ObjectPalette.Index.trimLight), grass = ObjectPalette.uv(ObjectPalette.Index.tuft)
        let middle = SIMD3(Float(circle.center.x), Float(centreHeight + 0.44), Float(-circle.center.y))
        let below = SIMD3<Float>(0, 1, 0)
        for i in 0..<segments {
            let j = (i + 1) % segments
            mesh.addFlatQuad(outer[i], outer[j], rim[j], rim[i], uv: kerb, awayFrom: (outer[i] + rim[j]) / 2 - below)
            mesh.addFlatTriangle(middle, rim[i], rim[j], uv: grass, awayFrom: (middle + rim[i] + rim[j]) / 3 - below)
        }
        if inner >= 5 {
            let size = Float(min(max(inner * 0.22, 0.9), 2.4))
            mesh.addRock(center: middle + SIMD3<Float>(0, size * 0.35, 0), scale: SIMD3(size, size * 0.7, size),
                         seed: UInt64(truncatingIfNeeded: Int(abs(circle.center.x) * 7 + abs(circle.center.y) * 3)),
                         paletteA: ObjectPalette.Index.bush, paletteB: ObjectPalette.Index.leaf)
        }
        return true
    }

    /// The streets with their ends near the ride's road moved onto the middle of the route. The route comes from a routing service and often
    /// lies several metres beside the road the map draws, so a side street that ends at the map's road stopped short of the ride's road
    /// (a gap, no patch, no crossing) or ran on past its middle. An end moves when the route lies within `reach` metres behind it and the street
    /// does not run along the route; the points behind it follow less and less over `fade` metres (not the points that other streets share,
    /// and not the other end), so the street bends instead of kinking.
    static func snapped(_ streets: [OSMStreet], route: LocalRoute, reach: Double = 12, fade: Double = 18) -> [OSMStreet] {
        struct Key: Hashable { var x: Int, y: Int }
        func key(_ p: SIMD2<Double>) -> Key { Key(x: Int((p.x * 50).rounded()), y: Int((p.y * 50).rounded())) }
        var uses: [Key: Int] = [:]
        for street in streets { for p in street.points { uses[key(p), default: 0] += 1 } }
        var out = streets
        for s in out.indices {
            let points = streets[s].points
            guard points.count >= 2, !streets[s].isRoundabout, let first = points.first, let last = points.last,
                  hypot(first.x - last.x, first.y - last.y) > 1 else { continue }
            var total = 0.0
            for i in 1..<points.count { total += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y) }
            var moved = points
            for atStart in [true, false] {
                let end = atStart ? 0 : points.count - 1
                let step = atStart ? 1 : -1
                let e = points[end]
                guard let near = route.nearest(east: e.x, north: e.y, limit: reach), near.distance > 0.25,
                      let arm = armDirection(points, from: end, step: step) else { continue }
                let tangent = route.tangent(at: near.along)
                guard abs(arm.x * tangent.x + arm.y * tangent.y) < 0.8 else { continue }
                let shift = route.point(at: near.along) - e
                // The road lies behind the end of the street; a street that already crosses it is left alone.
                guard shift.x * arm.x + shift.y * arm.y < 0 else { continue }
                moved[end] = moved[end] + shift
                let reachAlong = min(fade, total * 0.6)
                var walked = 0.0
                var previous = e
                var i = end + step
                while i >= 0, i < points.count {
                    walked += hypot(points[i].x - previous.x, points[i].y - previous.y)
                    previous = points[i]
                    if walked >= reachAlong || (uses[key(points[i])] ?? 0) >= 2 { break }
                    let weight = 1 - walked / reachAlong
                    moved[i] = moved[i] + shift * (weight * weight)
                    i += step
                }
            }
            out[s].points = moved
        }
        return out
    }

    /// The line cut into pieces of `spacing` metres, in runs, for the streets near the ride. Where the line runs along the ride's road
    /// (the same road in the map), it is left out; where it comes in from the side, it is drawn up to the middle of the road (the road
    /// is drawn above it) and the place is noted in `contacts`, so that the junction gets a patch.
    static func streetRuns(_ points: [SIMD2<Double>], route: LocalRoute?, clearance: Double, halfRoad: Double, spacing: Double, isPath: Bool, width: Double,
                           surfaces: RouteSurfaces? = nil, contacts: inout [RouteContact]) -> [[SIMD2<Double>]] {
        let samples = resample(points, spacing: spacing)
        guard let route else { return samples.count >= 2 ? [samples] : [] }
        var close: [(distance: Double, along: Double)?] = []
        var blocked: [Bool] = []
        for i in samples.indices {
            let p = samples[i]
            guard let near = route.nearest(east: p.x, north: p.y, limit: clearance), near.distance < clearance else {
                close.append(nil)
                blocked.append(false)
                continue
            }
            // The ride is on a path: only the path itself is left out. A street beside it stays, and one that crosses it runs on.
            let ridesPath = surfaces?.isPath(at: near.along) == true
            if ridesPath, near.distance > 3.5 {
                close.append(nil)
                blocked.append(false)
                continue
            }
            close.append(near)
            if !ridesPath, near.distance < halfRoad - 0.3 {
                blocked.append(true)
                continue
            }
            let a = samples[max(i - 1, 0)], b = samples[min(i + 1, samples.count - 1)]
            let length = hypot(b.x - a.x, b.y - a.y)
            let along = length > 1e-6 ? (b - a) / length : SIMD2(1, 0)
            let tangent = route.tangent(at: near.along)
            blocked.append(abs(along.x * tangent.x + along.y * tangent.y) > 0.8)
        }
        func touch(_ blockedIndex: Int, kept: SIMD2<Double>) {
            guard !isPath, let near = close[blockedIndex], near.distance < halfRoad + 3, surfaces?.isPath(at: near.along) != true else { return }
            let point = route.point(at: near.along)
            let away = kept - point
            let length = hypot(away.x, away.y)
            guard length > 0.5 else { return }
            contacts.append(RouteContact(point: point, along: near.along, tangent: route.tangent(at: near.along), away: away / length, width: width))
        }
        var runs: [[SIMD2<Double>]] = []
        var current: [SIMD2<Double>] = []
        for i in samples.indices {
            if blocked[i] {
                if let kept = current.last {
                    current.append(samples[i])
                    touch(i, kept: kept)
                    runs.append(current)
                    current = []
                }
            } else {
                if current.isEmpty, i > 0, blocked[i - 1] {
                    current.append(samples[i - 1])
                    touch(i - 1, kept: samples[i])
                }
                current.append(samples[i])
            }
        }
        if current.count >= 2 { runs.append(current) }
        return runs
    }

    /// The direction in which a line leaves its point `index` (towards the next point for `step` 1, the previous one for -1), measured
    /// `distance` metres along the line so that a long first segment does not turn the arm of a curved street.
    static func armDirection(_ points: [SIMD2<Double>], from index: Int, step: Int, distance: Double = 4) -> SIMD2<Double>? {
        let origin = points[index]
        var walked = 0.0
        var previous = origin
        var target = origin
        var j = index + step
        while j >= 0, j < points.count {
            let p = points[j]
            let segment = hypot(p.x - previous.x, p.y - previous.y)
            if segment > 1e-6 {
                if walked + segment >= distance {
                    target = previous + (p - previous) * ((distance - walked) / segment)
                    break
                }
                walked += segment
                target = p
            }
            previous = p
            j += step
        }
        let d = target - origin
        let length = hypot(d.x, d.y)
        return length > 0.5 ? d / length : nil
    }

    /// Patches for all places where three or more roads meet: the points that several streets (or one street twice) share, and the places
    /// where a street ends at the ride's road.
    static func junctions(of streets: [OSMStreet], contacts: [RouteContact], route: LocalRoute?, roadWidth: Double, textured: Bool = false,
                          snowLine: Double = .infinity, ramps: Overpass.Ramps = Overpass.Ramps(),
                          heightAt: (Double, Double) -> Double?, into result: inout Result) {
        func addPatch(_ center: SIMD2<Double>, _ arms: [JunctionMesh.Arm]) -> Bool {
            let up = ramps.isEmpty ? 0 : ramps.raise(at: center), heightAt = { (x: Double, y: Double) in heightAt(x, y).map { $0 + up } }
            guard textured else {
                return JunctionMesh.add(center: center, arms: arms, palette: ObjectPalette.Index.asphalt, heightAt: heightAt, into: &result.mesh)
            }
            return JunctionMesh.add(center: center, arms: arms, snowLine: snowLine, heightAt: heightAt, into: &result.mesh, surface: &result.roads)
        }
        struct Key: Hashable { var x: Int, y: Int }
        struct Node { var center: SIMD2<Double>; var arms: [JunctionMesh.Arm] = []; var paths = 0 }
        var nodes: [Key: Node] = [:]
        for street in streets {
            let points = street.points
            let isPath = street.kind == .path
            for i in points.indices {
                let key = Key(x: Int((points[i].x * 50).rounded()), y: Int((points[i].y * 50).rounded()))
                var node = nodes[key] ?? Node(center: points[i])
                for step in [-1, 1] where i + step >= 0 && i + step < points.count {
                    if let direction = armDirection(points, from: i, step: step) {
                        node.arms.append(JunctionMesh.Arm(direction: direction, halfWidth: street.kind.width / 2))
                        if isPath { node.paths += 1 }
                    }
                }
                nodes[key] = node
            }
        }
        for node in nodes.values where node.arms.count >= 3 && node.paths < node.arms.count {
            // Junctions at the ride's road are made from the contacts.
            if let route, route.distanceToRoute(east: node.center.x, north: node.center.y, limit: 12) < 12 { continue }
            var arms = node.arms
            giveWay(&arms)
            if !addPatch(node.center, arms) {
                result.skipped += 1
            }
        }
        // Streets that end at the ride's road: contacts within 9 m of each other along the road are one junction (a crossing street has two).
        let sorted = contacts.sorted { $0.along < $1.along }
        var index = 0
        while index < sorted.count {
            var group = [sorted[index]]
            index += 1
            while index < sorted.count, sorted[index].along - group[0].along < 9 {
                group.append(sorted[index])
                index += 1
            }
            let tangent = group[0].tangent
            var arms = [JunctionMesh.Arm(direction: tangent, halfWidth: roadWidth / 2), JunctionMesh.Arm(direction: -tangent, halfWidth: roadWidth / 2)]
            for contact in group where abs(contact.away.x * tangent.x + contact.away.y * tangent.y) < 0.97 {
                arms.append(JunctionMesh.Arm(direction: contact.away, halfWidth: contact.width / 2, yields: true, crossing: contact.width >= 5))
            }
            guard arms.count >= 3 else { continue }
            let centre = group.reduce(SIMD2<Double>(0, 0)) { $0 + $1.point } / Double(group.count)
            if !addPatch(centre, arms) {
                result.skipped += 1
            }
        }
    }

    /// The narrower roads of a junction give way to the widest one (a stop line, and a crossing where the road is wide enough).
    static func giveWay(_ arms: inout [JunctionMesh.Arm]) {
        let widest = arms.map(\.halfWidth).max() ?? 0
        for i in arms.indices where arms[i].halfWidth < widest - 0.4 && arms[i].halfWidth >= 1.7 {
            arms[i].yields = true
            arms[i].crossing = arms[i].halfWidth * 2 >= 5
        }
    }

    /// The colour of a street: asphalt, a gravel road, or a light footpath.
    static func paletteIndex(for street: OSMStreet) -> Int {
        switch street.kind {
        case .path: return street.surface == .gravel ? ObjectPalette.Index.gravelRoad : ObjectPalette.Index.footpath
        case .track: return street.surface == .asphalt ? ObjectPalette.Index.asphalt : ObjectPalette.Index.gravelRoad
        default: return street.surface == .gravel ? ObjectPalette.Index.gravelRoad : ObjectPalette.Index.asphalt
        }
    }

    /// Whether a corner of the line is within `reach` of the route (lines further away belong to a window's wider box and are skipped).
    static func isNear(_ points: [SIMD2<Double>], route: LocalRoute, reach: Double) -> Bool {
        points.contains { route.distanceToRoute(east: $0.x, north: $0.y, limit: reach) < reach }
    }

    /// The parts of a run whose points all have a terrain height (at least two points each).
    static func knownPieces(_ run: [SIMD2<Double>], _ heightAt: (Double, Double) -> Double?) -> [[SIMD2<Double>]] {
        var pieces: [[SIMD2<Double>]] = []
        var current: [SIMD2<Double>] = []
        for p in run {
            if heightAt(p.x, p.y) != nil {
                current.append(p)
            } else {
                if current.count >= 2 { pieces.append(current) }
                current = []
            }
        }
        if current.count >= 2 { pieces.append(current) }
        return pieces
    }

    /// The line cut into pieces of about 6 m, in runs: a run ends where the line comes within `clearance` of the route.
    static func runs(_ points: [SIMD2<Double>], avoiding route: LocalRoute?, clearance: Double, spacing: Double = 6) -> [[SIMD2<Double>]] {
        let samples = resample(points, spacing: spacing)
        var runs: [[SIMD2<Double>]] = []
        var current: [SIMD2<Double>] = []
        for p in samples {
            if let route, route.distanceToRoute(east: p.x, north: p.y, limit: clearance) < clearance {
                if current.count >= 2 { runs.append(current) }
                current = []
            } else {
                current.append(p)
            }
        }
        if current.count >= 2 { runs.append(current) }
        return runs
    }

    static func resample(_ points: [SIMD2<Double>], spacing: Double) -> [SIMD2<Double>] {
        guard let first = points.first else { return [] }
        var out = [first]
        var carried = 0.0
        for i in 0..<(points.count - 1) {
            let a = points[i], b = points[i + 1]
            let length = hypot(b.x - a.x, b.y - a.y)
            guard length > 1e-6 else { continue }
            var at = spacing - carried
            while at < length {
                out.append(a + (b - a) * (at / length))
                at += spacing
            }
            carried = length - (at - spacing)
        }
        if let last = points.last, let lastOut = out.last, hypot(last.x - lastOut.x, last.y - lastOut.y) > 0.5 { out.append(last) }
        return out
    }

    static func heights(_ points: [SIMD2<Double>], _ heightAt: (Double, Double) -> Double?) -> [Double]? {
        var out: [Double] = []
        out.reserveCapacity(points.count)
        for p in points {
            guard let h = heightAt(p.x, p.y) else { return nil }
            out.append(h)
        }
        return out
    }

    /// The left and right edge of the line at a sample (`offset` shifts the centre line sideways, to the left when positive).
    static func edges(_ points: [SIMD2<Double>], _ i: Int, width: Double, offset: Double) -> (left: SIMD2<Double>, right: SIMD2<Double>) {
        let a = points[max(i - 1, 0)], b = points[min(i + 1, points.count - 1)]
        var d = b - a
        let length = hypot(d.x, d.y)
        d = length > 1e-6 ? d / length : SIMD2(1, 0)
        let normal = SIMD2(-d.y, d.x)
        let centre = points[i] + normal * offset
        return (centre + normal * (width / 2), centre - normal * (width / 2))
    }

    /// A street bends across its width where the ground between its edges lies more than this (m) off the line between them.
    static let flatEnough = 0.1

    /// The surface of a street in `StreetTexture`, with snow where it lies above `snowLine`. It lies on the ground across its whole width, like the
    /// cars and the junctions: a wide road that ran straight from edge to edge was cut by a strip of ground where that bulges.
    static func surface(_ points: [SIMD2<Double>], heights: [Double], width: Double, look: StreetLook, snowLine: Double, raised: [Double] = [],
                        heightAt: (Double, Double) -> Double?, into mesh: inout MeshData) {
        guard points.count >= 2 else { return }
        let parts = max(Int((width / 2).rounded()), 1)
        var before: (places: [SIMD3<Float>], isFlat: Bool, along: Double)?
        for i in points.indices {
            let e = edges(points, i, width: width, offset: 0)
            let up = streetLift + (raised.count == points.count ? raised[i] : 0)
            let left = heightAt(e.left.x, e.left.y) ?? heights[i], right = heightAt(e.right.x, e.right.y) ?? heights[i]
            let straight = (0...parts).map { left + (right - left) * Double($0) / Double(parts) }
            let ground = (0...parts).map { k -> Double in
                guard k > 0, k < parts else { return straight[k] }
                let p = e.left + (e.right - e.left) * (Double(k) / Double(parts))
                return heightAt(p.x, p.y) ?? straight[k]
            }
            let isFlat = zip(ground, straight).allSatisfy { abs($0 - $1) <= flatEnough }
            let places = (0...parts).map { k -> SIMD3<Float> in
                let p = e.left + (e.right - e.left) * (Double(k) / Double(parts))
                return SIMD3(Float(p.x), Float((isFlat ? straight[k] : ground[k]) + up), Float(-p.y))
            }
            var along = 0.0
            if let before {
                along = before.along + simd_distance(points[i - 1], points[i])
                let look = heights[i] > snowLine ? look.snowy : look
                if isFlat && before.isFlat {
                    mesh.addStreetQuad(before.places[0], before.places[parts], places[parts], places[0], look: look, from: before.along, to: along)
                } else {
                    for k in 0..<parts {
                        mesh.addStreetQuad(before.places[k], before.places[k + 1], places[k + 1], places[k], look: look, from: before.along, to: along,
                                           across: (Double(k) / Double(parts), Double(k + 1) / Double(parts)))
                    }
                }
            }
            before = (places, isFlat, along)
        }
    }

    static func ribbon(_ points: [SIMD2<Double>], heights: [Double], width: Double, offset: Double, lift: Double, palette: Int, raised: [Double] = [],
                       heightAt: (Double, Double) -> Double?, into mesh: inout MeshData) {
        guard points.count >= 2 else { return }
        let uv = ObjectPalette.uv(palette)
        var left: [SIMD3<Float>] = [], right: [SIMD3<Float>] = []
        for i in points.indices {
            let e = edges(points, i, width: width, offset: offset)
            let hl = heightAt(e.left.x, e.left.y) ?? heights[i], hr = heightAt(e.right.x, e.right.y) ?? heights[i]
            let up = lift + (raised.count == points.count ? raised[i] : 0)
            left.append(SIMD3(Float(e.left.x), Float(hl + up), Float(-e.left.y)))
            right.append(SIMD3(Float(e.right.x), Float(hr + up), Float(-e.right.y)))
        }
        for i in 0..<(points.count - 1) {
            let centre = (left[i] + right[i] + left[i + 1] + right[i + 1]) / 4
            mesh.addFlatQuad(left[i], right[i], right[i + 1], left[i + 1], uv: uv, awayFrom: centre - SIMD3<Float>(0, 1, 0))
        }
    }

    /// A platform: a slab 0.9 m high and 3 m wide with walls down to the ground.
    static func platform(_ points: [SIMD2<Double>], heights: [Double], heightAt: (Double, Double) -> Double?, into mesh: inout MeshData) {
        guard points.count >= 2 else { return }
        let uv = ObjectPalette.uv(ObjectPalette.Index.platform)
        var topLeft: [SIMD3<Float>] = [], topRight: [SIMD3<Float>] = [], footLeft: [SIMD3<Float>] = [], footRight: [SIMD3<Float>] = []
        for i in points.indices {
            let e = edges(points, i, width: 3, offset: 0)
            let hl = heightAt(e.left.x, e.left.y) ?? heights[i], hr = heightAt(e.right.x, e.right.y) ?? heights[i]
            let top = Float(heights[i] + platformHeight)
            topLeft.append(SIMD3(Float(e.left.x), top, Float(-e.left.y)))
            topRight.append(SIMD3(Float(e.right.x), top, Float(-e.right.y)))
            footLeft.append(SIMD3(Float(e.left.x), Float(hl) + 0.05, Float(-e.left.y)))
            footRight.append(SIMD3(Float(e.right.x), Float(hr) + 0.05, Float(-e.right.y)))
        }
        for i in 0..<(points.count - 1) {
            let centre = (topLeft[i] + topRight[i] + topLeft[i + 1] + topRight[i + 1]) / 4
            mesh.addFlatQuad(topLeft[i], topRight[i], topRight[i + 1], topLeft[i + 1], uv: uv, awayFrom: centre - SIMD3<Float>(0, 1, 0))
            mesh.addFlatQuad(topLeft[i], footLeft[i], footLeft[i + 1], topLeft[i + 1], uv: uv, awayFrom: centre)
            mesh.addFlatQuad(topRight[i], footRight[i], footRight[i + 1], topRight[i + 1], uv: uv, awayFrom: centre)
        }
    }
}
