// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
import simd
@testable import ErgoLabKit
#if canImport(Metal)
import Metal
#endif

@Suite struct ColourGradingTests {
    private static func environment(_ season: LiveSeasonSetting, _ hour: Double, _ weather: WeatherChoice) -> LiveEnvironment {
        LiveEnvironment(setting: season, time: .custom, customHour: hour, latitude: 47, weather: weather)
    }

    /// Every look that a season, an hour and a weather can give, outside and in a tunnel.
    private static let all: [GradingLook] = [LiveSeasonSetting.spring, .summer, .autumn, .winter].flatMap { season in
        WeatherChoice.allCases.flatMap { weather in
            stride(from: 0.0, to: 24, by: 0.5).flatMap { hour in [0, 0.5, 1].map { GradingLook(environment: environment(season, hour, weather), inTunnel: $0) } }
        }
    }

    @Test func curvesRiseAndKeepBlackAndWhite() {
        for look in Self.all {
            for k in 0..<3 {
                #expect(GradingLook.curve(0, low: look.low[k], high: look.high[k]) == 0)
                #expect(GradingLook.curve(1, low: look.low[k], high: look.high[k]) == 1)
                var last: Float = 0, least: Float = 1
                for n in 1...255 {
                    let y = GradingLook.curve(Float(n) / 255, low: look.low[k], high: look.high[k])
                    least = min(least, (y - last) * 255)
                    last = y
                }
                #expect(least > 0.5, "\(look)")          // (steps of a ramp stay steps)
            }
        }
    }

    @Test func looksFollowTheLight() {
        func look(_ season: LiveSeasonSetting, _ hour: Double, _ weather: WeatherChoice) -> GradingLook { GradingLook(environment: Self.environment(season, hour, weather)) }
        let noon = look(.summer, 12, .clear), evening = look(.summer, 18, .clear), rain = look(.summer, 12, .rain), night = look(.summer, 0, .clear)
        #expect(noon == GradingLook.day)
        #expect(noon.low.x == noon.low.y && noon.low.y == noon.low.z && noon.high.x == noon.high.y && noon.high.y == noon.high.z)
        #expect(evening.high.x > evening.high.z && evening.low.z > evening.low.x)
        #expect(rain.colour < 0 && look(.summer, 12, .foggy).colour < 0)
        #expect(rain.high.z > rain.high.x)
        // Night only gets brighter; clouds do not take that away.
        #expect(night == GradingLook.night && look(.summer, 0, .rain) == night)
        #expect(simd_reduce_min(night.low) > 0 && simd_reduce_min(night.high) > 0)
        #expect(simd_reduce_max(look(.winter, 12, .clear).high) < simd_reduce_min(noon.high))
    }

    @Test func nothingJumpsWithTheHour() {
        for season in [LiveSeasonSetting.summer, .winter] {
            for weather in WeatherChoice.allCases {
                var before = GradingLook(environment: Self.environment(season, 0, weather))
                // (A minute of the sun at a time: what goes over within half an hour at dusk changes by little, a jump would show.)
                for hour in stride(from: 1.0 / 60, to: 24, by: 1.0 / 60) {
                    let now = GradingLook(environment: Self.environment(season, hour, weather))
                    #expect(simd_reduce_max(simd_abs(now.low - before.low)) < 0.03 && simd_reduce_max(simd_abs(now.high - before.high)) < 0.03)
                    before = now
                }
            }
        }
    }

    @Test func goesOverSmoothly() {
        #expect(GradingLook.step(from: nil, to: .night, dt: 0.02) == .night)
        var look = GradingLook.day, steps = 0
        while look != .night, steps < 1000 {
            let next = GradingLook.step(from: look, to: .night, dt: 1.0 / 60)
            #expect(simd_reduce_max(simd_abs(next.low - look.low)) < 0.03)
            look = next
            steps += 1
        }
        #expect(steps > 60 && steps < 400)
    }

    @Test func strengthScalesEverything() {
        var p = PictureShader.Params()
        p.setGrading(.lowSun, strength: 0)
        #expect(p.grade == .zero && p.shade == .zero && p.look.w == 0)
        p.setGrading(.lowSun, strength: 0.5)
        #expect(p.grade == SIMD4(GradingLook.lowSun.low, GradingLook.lowSun.colour) * 0.5 && p.shade.w == GradingLook.lowSun.corners * 0.5)
    }

    #if canImport(Metal)
    /// The colours alone (in the app they belong to the pass before).
    static let alone = """
    fragment float4 alone(Corner in [[stage_in]], constant Params &p [[buffer(0)]], texture2d<float> picture [[texture(0)]]) {
        return float4(graded(picture.read(uint2(in.position.xy)).rgb, in, p), 1);
    }
    """

    /// The colours on a picture like the one of the app: 8 bits, sRGB.
    private static func graded(_ look: GradingLook, strength: Float = 1, width: Int, height: Int, _ pixels: [SIMD4<UInt8>]) throws -> [SIMD4<UInt8>]? {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory, let queue = device.makeCommandQueue() else { return nil }
        let form = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: width, height: height, mipmapped: false)
        form.usage = [.renderTarget, .shaderRead]
        form.storageMode = .shared
        let picture = try #require(device.makeTexture(descriptor: form)), target = try #require(device.makeTexture(descriptor: form))
        let area = MTLRegionMake2D(0, 0, width, height)
        pixels.withUnsafeBytes { picture.replace(region: area, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 4) }
        let library = try device.makeLibrary(source: PictureShader.common + ColourGrading.source + Self.alone, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "pictureCorner")
        descriptor.fragmentFunction = library.makeFunction(name: "alone")
        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm_srgb
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let buffer = try #require(queue.makeCommandBuffer()), encoder = try #require(buffer.makeRenderCommandEncoder(descriptor: pass))
        var params = PictureShader.Params()
        params.setGrading(look, strength: strength)
        encoder.setRenderPipelineState(try device.makeRenderPipelineState(descriptor: descriptor))
        encoder.setFragmentBytes(&params, length: MemoryLayout<PictureShader.Params>.stride, index: 0)
        encoder.setFragmentTexture(picture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        #expect(buffer.error == nil)
        var out = pixels
        out.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: area, mipmapLevel: 0) }
        return out
    }

    private static let looks: [GradingLook] = [.day, .lowSun, .blueHour, .night, .grey, .fog, .tunnel]

    /// Without corners, so that every place of a test picture counts the same.
    private static func flat(_ look: GradingLook) -> GradingLook { GradingLook(low: look.low, high: look.high, colour: look.colour) }

    private static func mean(_ pixels: ArraySlice<SIMD4<UInt8>>) -> SIMD3<Float> {
        pixels.reduce(SIMD3<Float>.zero) { $0 + SIMD3(Float($1.x), Float($1.y), Float($1.z)) } / Float(pixels.count)
    }

    /// One patch of 16 x 16 for each colour, one below the other: the mean of each afterwards.
    private static func patches(_ look: GradingLook, _ colours: [SIMD3<UInt8>]) throws -> [SIMD3<Float>]? {
        let pixels = colours.flatMap { [SIMD4<UInt8>](repeating: SIMD4($0, 255), count: 256) }
        return try graded(flat(look), width: 16, height: 16 * colours.count, pixels).map { out in colours.indices.map { mean(out[$0 * 256..<($0 + 1) * 256]) } }
    }

    @Test func neutralNumbersChangeNothing() throws {
        let ramp: [SIMD4<UInt8>] = (0..<256 * 16).map { n in
            let x = UInt8(n % 256), y = UInt8(n / 256 * 16)
            return SIMD4<UInt8>(x, 255 - x, y, 255)
        }
        guard let out = try Self.graded(.lowSun, strength: 0, width: 256, height: 16, ramp) else { return }
        var most = 0
        for (a, b) in zip(out, ramp) { for k in 0..<3 { most = max(most, abs(Int(a[k]) - Int(b[k]))) } }
        #expect(most <= 1)
    }

    @Test func aRampKeepsItsStepsAndGreyStaysGrey() throws {
        for look in Self.looks {
            guard let out = try Self.patches(look, (0...255).map { SIMD3(repeating: UInt8($0)) }) else { return }
            #expect(simd_reduce_max(out[0]) < 0.5 && simd_reduce_min(out[255]) > 254.5)
            // No tone runs into the end, and each is brighter than the one three below it.
            #expect(simd_reduce_max(out[252]) < 254.9, "\(look) \(out[252])")
            for n in 3...255 { #expect(simd_reduce_min(out[n] - out[n - 3]) > 0.5, "\(look) at \(n)") }
            if look == .day { for one in out { #expect(simd_reduce_max(one) - simd_reduce_min(one) < 0.01) } }
        }
    }

    @Test func coloursStayInsideAndKeepTheirHue() throws {
        // Skin, a red, a yellow and a blue jersey, meadow, spruce, sky, a blue and a red sign.
        let colours: [SIMD3<UInt8>] = [SIMD3(224, 172, 140), SIMD3(200, 40, 45), SIMD3(240, 200, 40), SIMD3(40, 90, 190), SIMD3(120, 160, 70), SIMD3(50, 80, 45), SIMD3(120, 170, 225), SIMD3(20, 70, 160), SIMD3(210, 30, 30)]
        func hue(_ c: SIMD3<Float>) -> Float {
            let across: Float = 1.7320508 * (c.y - c.z), along: Float = 2 * c.x - c.y - c.z
            return atan2(across, along) * 180 / Float.pi
        }
        func share(_ c: SIMD3<Float>) -> Float { (simd_reduce_max(c) - simd_reduce_min(c)) / simd_reduce_max(c) }
        for look in Self.looks {
            guard let out = try Self.patches(look, colours) else { return }
            for (before, after) in zip(colours, out) {
                let old = SIMD3<Float>(Float(before.x), Float(before.y), Float(before.z))
                var turn = abs(hue(after) - hue(old))
                turn = min(turn, 360 - turn)
                #expect(turn < 14, "\(look): \(before) becomes \(after)")
                #expect(simd_reduce_max(after) < 254)
            }
            // The meadow does not become neon.
            #expect(share(out[4]) < share(SIMD3(120, 160, 70)) + 0.12, "\(look): \(out[4])")
        }
    }

    @Test func saturatedColoursAreNotCutOff() throws {
        // From dull to full red next to white: every step differs from the one before.
        for look in Self.looks {
            guard let out = try Self.patches(look, stride(from: 0, through: 240, by: 12).map { SIMD3(250, UInt8($0), UInt8($0)) }) else { return }
            #expect(out.allSatisfy { $0.x < 254.9 })
            for n in 1..<out.count { #expect(out[n].y > out[n - 1].y + 2) }
        }
    }

    @Test func grainBreaksBandsAndCornersAreSoft() throws {
        // A sky that takes 256 pixels for four steps: the edges between the bands are no lines any more.
        let sky = (0..<256 * 256).map { let v = UInt8(150 + ($0 / 256) / 64); return SIMD4<UInt8>(v - 30, v, v + 50, 255) }
        guard let out = try Self.graded(Self.flat(.lowSun), width: 256, height: 256, sky) else { return }
        #expect(Set(out[0..<256].map(\.y)).count == 2 || Set(out[0..<256].map(\.x)).count == 2)
        let white = [SIMD4<UInt8>](repeating: SIMD4(200, 200, 200, 255), count: 256 * 256)
        guard let corners = try Self.graded(GradingLook(corners: 0.05), width: 256, height: 256, white) else { return }
        #expect(corners[128 * 256 + 128].x >= 199)
        #expect(corners[0].x > 180 && corners[0].x < 196)
    }
    #endif
}
