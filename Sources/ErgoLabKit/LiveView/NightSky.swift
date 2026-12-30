// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The sky after sunset: stars, a full moon, and how far the lamps and windows shine. The stars are made up (no real constellations), and so is the
/// place of the moon: high enough to be seen over the mountains.
public enum NightSky {
    static let count = 2200
    /// Colours of the stars by brightness (columns of the texture) for the height in the sky (rows, the zenith in the first one).
    public static let brightnesses = 32, heights = 16

    /// How many stars are out: none until the sun is 5 degrees below the horizon, all of them at 13.
    public static func stars(sunElevation: Double) -> Float { smoothstep(5, 13, Float(-sunElevation)) }
    /// How far lamps and windows shine: from a sun 2 degrees over the horizon to 5 below it.
    public static func lamps(sunElevation: Double) -> Float { smoothstep(-2, 5, Float(-sunElevation)) }
    /// The moon grows out of the evening sky.
    public static func moon(sunElevation: Double) -> Float { smoothstep(2, 9, Float(-sunElevation)) }

    /// Where the moon stands (x east, y up, z south).
    public static func moonDirection(sunAzimuth: Double) -> SIMD3<Float> {
        let a = Float((sunAzimuth + 150) * .pi / 180), e: Float = 27 * .pi / 180
        return SIMD3(sin(a) * cos(e), sin(e), -cos(a) * cos(e))
    }
    public static let moonColour = SIMD3<Float>(0.95, 0.94, 0.88)
    /// The shine around the moon in the picture of the sky.
    static func moonShine(angle: Float) -> SIMD3<Float> {
        SIMD3<Float>(0.62, 0.72, 1) * (0.2 * exp(-pow(angle / 0.06, 2)) + 0.09 * exp(-pow(angle / 0.28, 2)))
    }

    /// Small hexagons on the inside of a dome, many faint and few bright ones.
    public static func starMesh(radius: Float) -> MeshData {
        var mesh = MeshData(), random = DeterministicRandom(seed: 2_026)
        for _ in 0..<count {
            // (Even over the sky, none near the horizon.)
            let y = Float(random.range(0.03, 1)), a = Float(random.unit()) * 2 * .pi, flat = (1 - y * y).squareRoot()
            let bright = Float(pow(random.unit(), 2.6))
            addDisc(SIMD3(sin(a) * flat, y, -cos(a) * flat), radius: radius, size: 0.00055 + 0.0009 * bright, corners: 6, into: &mesh) { _ in
                SIMD2((0.5 + (0.25 + 0.75 * bright) * Float(brightnesses - 1)) / Float(brightnesses), 0)
            }
            for k in mesh.uvs.count - 7..<mesh.uvs.count { mesh.uvs[k].y = 1 - (0.5 + (1 - y) * Float(heights - 1)) / Float(heights) }
        }
        for (n, direction) in MilkyWay.places().enumerated() {
            let light = 0.3 + 0.3 * Float(n % 17) / 16, v = 1 - (0.5 + (1 - direction.y) * Float(heights - 1)) / Float(heights)
            addDisc(direction, radius: radius, size: 0.0005 + 0.0004 * light, corners: 4, into: &mesh) { _ in SIMD2((0.5 + light * Float(brightnesses - 1)) / Float(brightnesses), v) }
        }
        return mesh
    }

    /// The moon, somewhat larger than the real one (like the sun of the live view).
    public static func moonMesh(direction: SIMD3<Float>, radius: Float) -> MeshData {
        var mesh = MeshData()
        addDisc(direction, radius: radius, size: 0.0115, corners: 48, into: &mesh) { SIMD2(0.5 + $0.x * 0.5, 0.5 + $0.y * 0.5) }
        return mesh
    }

    /// A round disc at the middle of the sphere's direction, facing the middle of the sphere. `size`: its radius as an angle.
    private static func addDisc(_ direction: SIMD3<Float>, radius: Float, size: Float, corners: Int, into mesh: inout MeshData, uv: (SIMD2<Float>) -> SIMD2<Float>) {
        let across = simd_normalize(simd_cross(direction, abs(direction.y) < 0.95 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0))), up = simd_cross(across, direction)
        let base = UInt32(mesh.positions.count)
        mesh.positions.append(direction * radius); mesh.uvs.append(uv(.zero)); mesh.normals.append(-direction)
        for i in 0..<corners {
            let t = Float(i) / Float(corners) * 2 * .pi, p = SIMD2(cos(t), sin(t))
            mesh.positions.append((direction + (across * p.x + up * p.y) * size) * radius); mesh.uvs.append(uv(p)); mesh.normals.append(-direction)
            mesh.indices += [base, base + 1 + UInt32((i + 1) % corners), base + 1 + UInt32(i)]
        }
    }

    /// Pixels (`brightnesses` x `heights`, RGBA) of the stars: the sky behind them plus their light. So they are opaque and the clouds cover them.
    public static func starPixels(environment env: LiveEnvironment) -> [UInt8] {
        let share = stars(sunElevation: env.sunElevation) * (1 - 0.8 * env.sky.greyness), sky = SkyBaker.colours(sunElevation: env.sunElevation, sky: env.sky)
        var pixels: [UInt8] = []
        for row in 0..<heights {
            let y = 1 - Float(row) / Float(heights - 1), up = asin(y) / (.pi / 2), behind = mix(sky.horizon, sky.zenith, pow(up, 0.55))
            // (Low stars are dimmed by the air.)
            let clear = smoothstep(0, 0.35, y)
            for column in 0..<brightnesses {
                let light = Float(column) / Float(brightnesses - 1), tint = column % 3 == 0 ? SIMD3<Float>(1, 0.92, 0.8) : column % 3 == 1 ? SIMD3<Float>(0.85, 0.91, 1) : SIMD3<Float>(1, 1, 1)
                pixels += bytes(simd_min(behind + tint * (light * share * clear), SIMD3(repeating: 1)))
            }
        }
        return pixels
    }

    public static let moonSize = 128
    /// Pixels (`moonSize` squared, RGBA) of the full moon: dark plains and bright craters, growing out of the colour of the sky.
    public static func moonPixels(environment env: LiveEnvironment) -> [UInt8] {
        let share = moon(sunElevation: env.sunElevation) * (1 - 0.5 * env.sky.greyness), sky = SkyBaker.colours(sunElevation: env.sunElevation, sky: env.sky)
        let behind = mix(sky.horizon, sky.zenith, pow(Float(0.3), 0.55))
        var pixels: [UInt8] = []
        pixels.reserveCapacity(moonSize * moonSize * 4)
        for row in 0..<moonSize {
            for column in 0..<moonSize {
                let x = (Double(column) + 0.5) / Double(moonSize) * 2 - 1, y = (Double(row) + 0.5) / Double(moonSize) * 2 - 1, r = Float((x * x + y * y).squareRoot())
                let plains = smoothstep(0.5, 0.64, Float(ValueNoise.fbm(x * 1.5 + 3, y * 1.5 + 7, octaves: 3, seed: 31)))
                let grain = Float(ValueNoise.fbm(x * 9, y * 9, octaves: 2, seed: 32)) - 0.5
                let light = (1 - 0.3 * plains + 0.14 * grain) * (1 - 0.18 * smoothstep(0.7, 1, r))
                pixels += bytes(simd_clamp(mix(behind, moonColour * light, share), .zero, SIMD3(repeating: 1)))
            }
        }
        return pixels
    }
}

/// Thin ice clouds high up: fine fibres in patches, drawn into the picture of the sky behind the other clouds.
enum HighClouds {
    /// How much there is for a weather: none in a clear sky, and none to be seen above a closed cover.
    static func share(_ sky: SkyConditions) -> Float { smoothstep(0.02, 0.2, Float(sky.cloudCover)) * max(1 - 1.6 * sky.greyness, 0) }

    /// How much of the sky they cover in a direction (0 ... about 0.5).
    static func alpha(_ direction: SIMD3<Float>) -> Float {
        guard direction.y > 0.03 else { return 0 }
        let at = CloudDetail.layer(direction), along = Double(at.x * 0.83 + at.y * 0.56), across = Double(at.y * 0.83 - at.x * 0.56)
        let patch = smoothstep(0.42, 0.66, Float(ValueNoise.fbm(along * 0.22 + 11, across * 0.34 + 5, octaves: 2, seed: 61)))
        guard patch > 0.01 else { return 0 }
        // (The fibres bend: what runs across is shifted along the way.)
        let bent = across + 0.9 * ValueNoise.fbm(along * 0.3, across * 0.3, octaves: 2, seed: 62)
        let fibre = smoothstep(0.3, 0.78, Float(ValueNoise.fbm(along * 0.7, bent * 4.2, octaves: 4, seed: 63)))
        return 0.55 * patch * (0.2 + 0.8 * fibre) * smoothstep(0.03, 0.22, direction.y)
    }
}
