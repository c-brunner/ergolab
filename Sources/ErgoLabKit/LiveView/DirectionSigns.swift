// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// One line on a sign: a place, and at the right end what the sign says about the way there ("45 min  7").
public struct SignLine: Sendable, Equatable {
    public var text: String
    public var trailing: String
    /// Local and tourist destinations are white on green on Austrian roads (`destination:colour`).
    public var isLocal: Bool
    public init(_ text: String, trailing: String = "", isLocal: Bool = false) {
        self.text = text
        self.trailing = trailing
        self.isLocal = isLocal
    }
}

/// A plate of a guidepost: where it points (unit vector, east and north) and what stands on it.
public struct GuidePlate: Sendable, Equatable {
    public var direction: SIMD2<Double>
    public var lines: [SignLine]
    public init(direction: SIMD2<Double>, lines: [SignLine]) {
        self.direction = direction
        self.lines = lines
    }

    private static let compass = ["north", "northnortheast", "northeast", "eastnortheast", "east", "eastsoutheast", "southeast", "southsoutheast",
                                  "south", "southsouthwest", "southwest", "westsouthwest", "west", "westnorthwest", "northwest", "northnorthwest"]
    static let maxLines = 4

    /// The plates of a guidepost from its `direction_north` ... tags ("Gerlitzen-Gipfel 45min 7; Tiffen 5h15min 7").
    public static func plates(tags: [String: String]) -> [GuidePlate] {
        compass.enumerated().compactMap { index, name in
            guard let value = tags["direction_\(name)"] else { return nil }
            let lines = value.split(separator: ";").compactMap { line(String($0)) }
            guard !lines.isEmpty else { return nil }
            let angle = Double(index) * .pi / 8
            return GuidePlate(direction: SIMD2(sin(angle), cos(angle)), lines: Array(lines.prefix(maxLines)))
        }
    }

    /// "Seppl Hütte 1h15min 7/44" is a place, a time and the numbers of the paths.
    static func line(_ entry: String) -> SignLine? {
        // (A question mark is a note of the mapper: something there could not be read.)
        var words = entry.split(separator: " ").map(String.init).filter { $0 != "?" }
        guard !words.isEmpty else { return nil }
        // "35 min" and "2 h" are one word.
        for i in words.indices.dropFirst().reversed() where (words[i] == "min" || words[i] == "h") && Int(words[i - 1]) != nil {
            words[i - 1] += words.remove(at: i)
        }
        func minutes(_ word: String) -> Int? {
            guard let match = word.wholeMatch(of: /(?:(\d{1,2})h)?(?:(\d{1,2})(?:min)?)?/), word.contains("h") || word.contains("min") else { return nil }
            return (match.1.flatMap { Int($0) } ?? 0) * 60 + (match.2.flatMap { Int($0) } ?? 0)
        }
        /// "3½h", "8-9h", "1,5h": taken over as they are.
        func isLooseTime(_ word: String) -> Bool { word.wholeMatch(of: /[\d½¼¾][\d½¼¾.,\/-]*h/) != nil }
        func isPath(_ word: String) -> Bool { word.wholeMatch(of: /\d{1,4}[A-Za-z]?([\/,]\d{1,4}[A-Za-z]?)*/) != nil && !word.hasSuffix("h") }
        var trailing: [String] = []
        if words.count > 1, isPath(words[words.count - 1]) { trailing = [words.removeLast()] }
        if words.count > 1, let time = minutes(words[words.count - 1]), time > 0 {
            words.removeLast()
            trailing.insert(time < 60 ? "\(time) min" : String(format: "%d:%02d h", time / 60, time % 60), at: 0)
        } else if words.count > 1, isLooseTime(words[words.count - 1]) {
            trailing.insert(words.removeLast().replacingOccurrences(of: "h", with: " h"), at: 0)
        }
        return SignLine(words.joined(separator: " "), trailing: trailing.joined(separator: "  "))
    }
}

/// What a road sign says about a way that begins at a junction (`destination` on the way: where one gets by entering it).
public struct OSMDestination: Sendable, Equatable {
    /// The way, in the direction the destination counts for.
    public var points: [SIMD2<Double>]
    public var lines: [SignLine]
    /// The number of the road ("B100").
    public var ref: String
    public init(points: [SIMD2<Double>], lines: [SignLine], ref: String = "") {
        self.points = points
        self.lines = lines
        self.ref = ref
    }

    /// The destinations of a way, one for each direction that has any. Motorways are left out: no course uses them.
    public static func make(tags: [String: String], points: [SIMD2<Double>]) -> [OSMDestination] {
        guard points.count >= 2, let highway = tags["highway"], !highway.hasPrefix("motorway") else { return [] }
        func lines(_ suffix: String) -> [SignLine] {
            guard let value = tags["destination" + suffix] else { return [] }
            let colours = (tags["destination:colour" + suffix] ?? "").split(separator: ";", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            return value.split(separator: ";").enumerated().compactMap { index, part in
                let text = part.trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : SignLine(text, isLocal: index < colours.count && colours[index] == "green")
            }.prefix(4).map { $0 }
        }
        var result: [OSMDestination] = []
        let backwardOnly = tags["oneway"] == "-1"
        let ahead = lines("").isEmpty ? lines(":forward") : lines("")
        if !ahead.isEmpty {
            result.append(OSMDestination(points: backwardOnly ? points.reversed() : points, lines: ahead, ref: tags["destination:ref"] ?? tags["destination:ref:forward"] ?? ""))
        }
        let back = lines(":backward")
        if !back.isEmpty { result.append(OSMDestination(points: points.reversed(), lines: back, ref: tags["destination:ref:backward"] ?? "")) }
        return result
    }
}

/// Lettering on a sign: the app draws it with a real font into a texture. The rest of the sign is part of the ordinary mesh.
public struct SignLabel: Sendable, Equatable {
    public enum Style: Sendable, Equatable { case hiking, road, town, townYellow }
    public var style: Style
    public var lines: [SignLine]
    public var ref: String
    /// Which way an arrow beside the text points: 0 straight on, positive to the right (radians); `nil` without arrow.
    public var arrow: Float?
    /// The lower left corner as seen by the reader, the directions (unit) to the right and up, and the size in metres.
    public var corner: SIMD3<Float>
    public var right: SIMD3<Float>
    public var up: SIMD3<Float>
    public var size: SIMD2<Float>

    public init(style: Style, lines: [SignLine], ref: String = "", arrow: Float? = nil, corner: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float> = SIMD3(0, 1, 0),
                size: SIMD2<Float>) {
        self.style = style
        self.lines = lines
        self.ref = ref
        self.arrow = arrow
        self.corner = corner
        self.right = right
        self.up = up
        self.size = size
    }

    /// Two labels that look alike can share their place in the texture (the two sides of a plate).
    func looksLike(_ other: SignLabel) -> Bool {
        style == other.style && lines == other.lines && ref == other.ref && arrow == other.arrow && size == other.size
    }
}

/// Where the labels of a piece lie in their common texture, and the mesh that shows them.
public struct SignAtlas: Sendable {
    public struct Cell: Sendable, Equatable { public var label: Int; public var x: Int, y: Int, width: Int, height: Int }
    public static let width = 1024, maxHeight = 4096
    static let gap = 4
    public private(set) var height = 0
    /// One cell for every different label (`label`: the first that looks like it); pixels from the top left.
    public private(set) var cells: [Cell] = []
    public private(set) var mesh = MeshData()

    /// Lettering needs about the same number of pixels a letter on every sign: small plates get more of them per metre.
    static func pixelsPerMetre(_ style: SignLabel.Style) -> Float { style == .hiking ? 400 : 170 }

    public init(_ labels: [SignLabel]) {
        var cellOf: [Int] = []
        var x = 0, y = 0, row = 0
        for (index, label) in labels.enumerated() {
            if let same = cells.firstIndex(where: { labels[$0.label].looksLike(label) }) { cellOf.append(same); continue }
            let scale = Self.pixelsPerMetre(label.style)
            let w = min(max(Int((label.size.x * scale).rounded()), 8), Self.width), h = min(max(Int((label.size.y * scale).rounded()), 8), 512)
            if x + w > Self.width { x = 0; y += row + Self.gap; row = 0 }
            guard y + h <= Self.maxHeight else { cellOf.append(-1); continue }
            cells.append(Cell(label: index, x: x, y: y, width: w, height: h))
            cellOf.append(cells.count - 1)
            x += w + Self.gap
            row = max(row, h)
        }
        height = cells.isEmpty ? 0 : (y + row + 3) / 4 * 4
        for (index, label) in labels.enumerated() where cellOf[index] >= 0 {
            let cell = cells[cellOf[index]]
            // (Texture rows count from the bottom of the image.)
            let u0 = Float(cell.x) / Float(Self.width), u1 = Float(cell.x + cell.width) / Float(Self.width)
            let v1 = 1 - Float(cell.y) / Float(height), v0 = 1 - Float(cell.y + cell.height) / Float(height)
            let a = label.corner, b = a + label.right * label.size.x, up = label.up * label.size.y
            mesh.addTexturedQuad(a, b, b + up, a + up, uvA: SIMD2(u0, v0), uvB: SIMD2(u1, v0), uvC: SIMD2(u1, v1), uvD: SIMD2(u0, v1),
                                 awayFrom: (a + b + up) / 2 - simd_cross(label.right, label.up))
        }
    }
}

/// Signs with something to read: the plates of guideposts, direction boards before junctions, town signs with their name.
public enum DirectionSignMesh {
    typealias Index = ObjectPalette.Index
    static let lineHeight: Float = 0.085

    /// The plates of a guidepost, each pointing where it leads, one below the other, readable from both sides. Returns the height of the post.
    static func addPlates(_ plates: [GuidePlate], base: SIMD3<Float>, into mesh: inout MeshData, labels: inout [SignLabel]) -> Float {
        let heights = plates.map { Float($0.lines.count) * lineHeight + 0.03 }
        let total = heights.reduce(0) { $0 + $1 + 0.03 }
        let postHeight = max(2.3, total + 1.1)
        var top = postHeight - 0.05
        for (plate, height) in zip(plates, heights) {
            let along = SIMD3<Float>(Float(plate.direction.x), 0, Float(-plate.direction.y)), side = SIMD3<Float>(-along.z, 0, along.x)
            let longest = plate.lines.map { $0.text.count + ($0.trailing.isEmpty ? 0 : $0.trailing.count + 2) }.max() ?? 0
            let length = min(max(Float(longest) * 0.043 + 0.06, 0.7), 1.5), start: Float = 0.09, tip: Float = 0.12
            let low = base + SIMD3(0, top - height, 0)
            func at(_ x: Float, _ y: Float, _ depth: Float) -> SIMD3<Float> { low + along * (start + x) + SIMD3(0, y, 0) + side * depth }
            let outline: [(Float, Float)] = [(0, 0), (length, 0), (length + tip, height / 2), (length, height), (0, height)]
            let yellow = ObjectPalette.uv(Index.flowerYellow), inside = at(length / 2, height / 2, 0)
            for face: Float in [-1, 1] {
                for i in 1..<(outline.count - 1) {
                    mesh.addFlatTriangle(at(outline[0].0, outline[0].1, face * 0.012), at(outline[i].0, outline[i].1, face * 0.012),
                                         at(outline[i + 1].0, outline[i + 1].1, face * 0.012), uv: yellow, awayFrom: inside - side * face)
                }
                // The reader who looks at this face sees the tip on the right or on the left.
                let right = along * face
                labels.append(SignLabel(style: .hiking, lines: plate.lines, corner: at(face > 0 ? 0.01 : length - 0.01, 0.01, face * 0.016), right: right,
                                        size: SIMD2(length - 0.02, height - 0.02)))
            }
            for i in outline.indices {
                let a = outline[i], b = outline[(i + 1) % outline.count]
                mesh.addFlatQuad(at(a.0, a.1, -0.012), at(b.0, b.1, -0.012), at(b.0, b.1, 0.012), at(a.0, a.1, 0.012), uv: yellow, awayFrom: inside)
            }
            top -= height + 0.03
        }
        return postHeight
    }

    public struct Board: Sendable, Equatable {
        /// Where the way begins, along the route.
        public var junction: Double
        /// Where the board stands, along the route.
        public var place: Double
        public var arrow: Float
        public var lines: [SignLine]
        public var ref: String
    }

    static let distanceBefore = 22.0, boardSpacing = 14.0

    /// The boards of the route: a way with a destination that begins at the route and that the rider could take there gets one on the right, some
    /// metres before it. The map cuts roads into many ways, so the same text again within 500 m is left out.
    public static func boards(_ destinations: [OSMDestination], route: LocalRoute) -> [Board] {
        var found: [Board] = []
        for destination in destinations {
            guard let first = destination.points.first, let near = route.nearest(east: first.x, north: first.y, limit: 12) else { continue }
            guard let ahead = destination.points.first(where: { simd_distance($0, first) > 6 }) ?? destination.points.last, simd_distance(ahead, first) > 0.5 else { continue }
            let leaving = simd_normalize(ahead - first), tangent = route.tangent(at: near.along)
            let turn = atan2(tangent.y * leaving.x - tangent.x * leaving.y, simd_dot(tangent, leaving))          // (positive: to the right)
            guard abs(turn) < 2.1 else { continue }          // the rider comes from there
            found.append(Board(junction: near.along, place: max(near.along - distanceBefore, 0), arrow: Float(abs(turn) < 0.45 ? 0 : turn), lines: destination.lines,
                               ref: destination.ref))
        }
        var result: [Board] = []
        for var board in found.sorted(by: { $0.junction < $1.junction }) {
            guard !result.contains(where: { $0.lines == board.lines && $0.ref == board.ref && board.junction - $0.junction < 500 }) else { continue }
            while result.contains(where: { abs($0.place - board.place) < boardSpacing }), board.place > boardSpacing { board.place -= boardSpacing }
            result.append(board)
        }
        return result
    }

    public struct Result: Sendable {
        public var mesh = MeshData()
        public var labels: [SignLabel] = []
        public var skipped = 0
        public var count = 0
    }

    /// Builds the boards whose place lies in `range` (metres along the route).
    public static func build(boards: [Board], in range: Range<Double>, route: LocalRoute, surfaces: RouteSurfaces,
                             heightAt: (_ east: Double, _ north: Double) -> Double?) -> Result {
        var result = Result()
        for board in boards where range.contains(board.place) {
            let t = route.tangent(at: board.place), p = route.point(at: board.place), toRight = SIMD2(t.y, -t.x)
            let letters = board.lines.map(\.text.count).max() ?? 0
            let width = min(max(Float(letters) * 0.17 + 0.9, 1.8), 3.6), height = Float(board.lines.count) * 0.34 + (board.ref.isEmpty ? 0.16 : 0.5)
            let place = p + toRight * (surfaces.width(at: board.place) / 2 + 1.2 + Double(width) / 2)
            guard route.distanceToRoute(east: place.x, north: place.y) > surfaces.width(at: board.place) / 2 + Double(width) / 2 else { continue }
            guard let ground = heightAt(place.x, place.y) else { result.skipped += 1; continue }
            let base = SIMD3(Float(place.x), Float(ground) - 0.1, Float(-place.y))
            // Turned a little towards the road.
            let look = simd_normalize(-t - toRight * 0.15)
            let forward = SIMD3<Float>(Float(look.x), 0, Float(-look.y)), right = SIMD3<Float>(forward.z, 0, -forward.x)
            let bottom: Float = 1.7
            for side: Float in [-0.35, 0.35] {
                result.mesh.addOrientedBox(base: base + right * (side * width), right: right, forward: forward, halfRight: 0.04, halfForward: 0.04, height: bottom + height - 0.1,
                                           paletteIndex: Index.metal)
            }
            result.mesh.addOrientedBox(base: base + forward * 0.06 + SIMD3(0, bottom, 0), right: right, forward: forward, halfRight: width / 2, halfForward: 0.02,
                                       height: height, paletteIndex: Index.metal)
            result.labels.append(SignLabel(style: .road, lines: board.lines, ref: board.ref, arrow: board.arrow,
                                           corner: base + forward * 0.085 + SIMD3(0, bottom, 0) - right * (width / 2), right: right, size: SIMD2(width, height)))
            result.count += 1
        }
        return result
    }
}
