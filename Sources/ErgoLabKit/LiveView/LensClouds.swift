// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Lens clouds (Altocumulus lenticularis): when a strong wind blows over high mountains, smooth clouds in the shape of lenses, often piled up like
/// plates, stand still in the wave behind the ridge.
public enum LensClouds {
    /// Metres of the way that share their clouds, and between two places where one can stand.
    public static let piece = 12_000.0, grid = 2000.0
    /// How far from the middle of the piece they stand (m), and how far from each other.
    static let nearest = 8000.0, furthest = 20_000.0, apart = 6500.0
    public static let most = 3

    public struct Cloud: Sendable, Equatable {
        /// The place on the grid: two pieces that choose the same mountain have the same cloud.
        public struct ID: Sendable, Hashable { public var x: Int, y: Int }
        public var id: ID
        /// Its middle in the scene, and its width (m).
        public var place: SIMD3<Float>, width: Float
        public var plates: Int, seed: UInt64
    }

    /// Whether this is a day for them: three of five days with a few clouds and no rain. The day follows from the course, the season and the weather.
    public static func stand(environment env: LiveEnvironment, precipitation: PrecipitationKind, course: SIMD2<Double>) -> Bool {
        guard env.sunElevation > -3, precipitation == .none, !env.sky.hasObjectHaze, env.sky.cloudCover > 0.1, env.sky.cloudCover < 0.7 else { return false }
        let season = LiveSeason.allCases.firstIndex(of: env.season) ?? 0
        var random = DeterministicRandom(seed: DeterministicRandom.seed(Int((course.x * 200).rounded()) * 10_000 + Int((course.y * 200).rounded()), season * 100 + Int(env.sky.cloudCover * 100), 2_207))
        return random.unit() < 0.6
    }

    public static func piece(at distance: Double) -> Int { Int((max(distance, 0) / piece).rounded(.down)) }

    /// The clouds of a piece of the way: over the highest mountains around it, rather ahead than behind. Empty where the land is not mountainous; `nil` while not all heights are known.
    public static func clouds(piece k: Int, route: LocalRoute, heightAt: (Double, Double) -> Double?) -> [Cloud]? {
        let from = route.point(at: min(Double(k) * piece, route.totalMeters)), to = route.point(at: min(Double(k + 1) * piece, route.totalMeters))
        let middle = SIMD2((from.x + to.x) / 2, (from.y + to.y) / 2), way = SIMD2(to.x - from.x, to.y - from.y), length = simd_length(way), ahead = length > 100 ? way / length : .zero
        guard let ground = heightAt(middle.x, middle.y) else { return nil }
        let reach = Int(furthest / grid) + 1, cx = Int((middle.x / grid).rounded()), cy = Int((middle.y / grid).rounded())
        var peaks: [(x: Int, y: Int, height: Double, worth: Double)] = []
        for y in cy - reach...cy + reach {
            for x in cx - reach...cx + reach {
                let p = SIMD2(Double(x), Double(y)) * grid, d = p - middle, far = simd_length(d)
                guard far > nearest, far < furthest else { continue }
                guard let h = heightAt(p.x, p.y) else { return nil }
                if h > 1900, h > ground + 700 { peaks.append((x, y, h, h + 700 * simd_dot(d / far, ahead))) }
            }
        }
        peaks.sort { ($0.worth, $0.x, $0.y) > ($1.worth, $1.x, $1.y) }
        guard let first = peaks.first else { return [] }
        var random = DeterministicRandom(seed: DeterministicRandom.seed(first.x, first.y, 2_208)), chosen: [Cloud] = []
        let count = 1 + Int(random.unit() * 2.999)
        for peak in peaks where chosen.count < count {
            let p = SIMD2(Double(peak.x), Double(peak.y)) * grid
            if chosen.contains(where: { hypot(Double($0.place.x) - p.x, -Double($0.place.z) - p.y) < apart }) { continue }
            var own = DeterministicRandom(seed: DeterministicRandom.seed(peak.x, peak.y, 2_209))
            let width = own.range(6000, 9500), altitude = peak.height + own.range(1500, 2700) + width * 0.12
            chosen.append(Cloud(id: .init(x: peak.x, y: peak.y), place: SIMD3(Float(p.x), Float(altitude), Float(-p.y)), width: Float(width), plates: 1 + Int(own.unit() * 2.999), seed: DeterministicRandom.seed(peak.x, peak.y, 2_210)))
        }
        return chosen
    }

    /// Height of the picture as a part of its width.
    public static let shape: Float = 0.42
    /// How the flat picture (in x and y, 1 wide) has to be turned to face the eye, upright.
    public static func facing(from place: SIMD3<Float>, eye: SIMD3<Float>) -> simd_quatf {
        let back = simd_normalize(eye - place), right = simd_normalize(simd_cross(SIMD3(0, 1, 0), back))
        return simd_quatf(simd_float3x3(right, simd_cross(back, right), back))
    }

    public static func mesh() -> MeshData {
        var mesh = MeshData()
        let h = shape / 2
        mesh.positions = [SIMD3(-0.5, -h, 0), SIMD3(0.5, -h, 0), SIMD3(0.5, h, 0), SIMD3(-0.5, h, 0)]
        mesh.normals = Array(repeating: SIMD3(0, 0, 1), count: 4)
        mesh.uvs = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)]
        mesh.indices = [0, 1, 2, 0, 2, 3]
        return mesh
    }

    public static let width = 512, height = 216
    /// The picture of a cloud in the light of the hour. `turn`: how it faces the eye (`facing`), so that the sunny side is the right one.
    public static func pixels(_ cloud: Cloud, environment env: LiveEnvironment, turn: simd_quatf) -> [UInt8] {
        // (Up there the sun stands higher: they glow when the clouds below are grey already.)
        var above = env
        above.sunElevation = max(env.sunElevation, min(env.sunElevation + 5, 4))
        // (A low sun shines on them from below as well.)
        // (Mixed with the blue of the shade their orange would turn green.)
        let low = smoothstep(22, 4, Float(env.sunElevation)), warm = mix(SIMD3(repeating: 1), SIMD3(1.22, 0.99, 1.04), low)
        let look = CloudLook(environment: above), sun = turn.inverse.act(env.sunDirection), bright = simd_min(look.lit * warm * CloudDetail.shine, SIMD3(repeating: 1)), dark = mix(look.shade, look.lit, 0.12 + 0.4 * low) * warm
        var random = DeterministicRandom(seed: cloud.seed)
        // Plates from the top one to the lowest, which is nearest to the eye and the thickest; half widths and heights in halves of the picture's width.
        var plates: [(x: Float, y: Float, half: Float, up: Float, down: Float)] = [], y: Float = -0.13, half = Float(random.range(0.72, 0.86)), x: Float = 0
        for n in 0..<cloud.plates {
            let up = half * Float(n == 0 ? random.range(0.2, 0.27) : random.range(0.13, 0.2))
            plates.insert((x, y, half, up, half * Float(random.range(0.06, 0.09))), at: 0)
            y += up * Float(random.range(0.72, 0.98))
            x += half * Float(random.range(-0.2, 0.2))
            half *= Float(random.range(0.5, 0.8))
        }
        var pixels: [UInt8] = []
        pixels.reserveCapacity(width * height * 4)
        for row in 0..<height {
            let y = (1 - (Float(row) + 0.5) / Float(height) * 2) * shape
            for column in 0..<width {
                let x = (Float(column) + 0.5) / Float(width) * 2 - 1
                var colour = mix(dark, bright, 0.6), cover: Float = 0
                for plate in plates {
                    let along = (x - plate.x) / plate.half
                    guard abs(along) < 1 else { continue }
                    let thick = pow(1 - along * along, 0.85), dy = y - plate.y, t = dy > 0 ? dy / (plate.up * thick) : -dy / (plate.down * thick)
                    guard t < 1 else { continue }
                    let own = smoothstep(1, dy > 0 ? 0.7 : 0.1, t) * smoothstep(1, 0.6, abs(along)), up = dy > 0 ? t : -t
                    let normal = simd_normalize(SIMD3(along * 0.8, 0.15 + up, max(1 - 0.7 * t * t - 0.3 * along * along, 0.1)))
                    // Bright above, grey below, as smooth as the wind that made it; a breath of layers.
                    let layers = 0.02 * sin(dy * 150 + along * 1.7 + plate.x * 40), light = min(max(0.34 + 0.42 * simd_dot(normal, sun) + 0.34 * up * (1 - low) + 0.15 * low + layers, 0.08), 1)
                    // (Thin edges let the light through.)
                    let one = mix(dark, bright, light) + look.rim * (0.4 * (1 - own))
                    colour = cover < 0.01 ? one : mix(colour, one, own)
                    cover += (1 - cover) * own
                }
                pixels += bytes(simd_clamp(colour, .zero, SIMD3(repeating: 1))).prefix(3)
                pixels.append(UInt8(min(cover * 0.94, 1) * 255))
            }
        }
        return pixels
    }
}
