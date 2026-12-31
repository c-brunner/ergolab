// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

#if canImport(Metal)
import Testing
import Foundation
import Metal
import simd
@testable import ErgoLabKit

/// The light of the sun in the air: its rules, and its passes on small made-up scenes. (A machine without a graphics device skips what needs one.)
@Suite struct SunRayTests {
    private typealias Params = PictureShader.Params
    private static let size = 256, small = 64

    private struct Bench {
        let device: any MTLDevice, queue: any MTLCommandQueue, pipelines: [PictureShader.Pass: any MTLRenderPipelineState]

        init?() throws {
            guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory, let queue = device.makeCommandQueue() else { return nil }
            (self.device, self.queue) = (device, queue)
            pipelines = try Dictionary(uniqueKeysWithValues: [PictureShader.Pass.distances, .rays, .raysSoft, .finish].map { pass in
                let library = try device.makeLibrary(source: PictureShader.source(of: pass), options: nil), descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: "pictureCorner")
                descriptor.fragmentFunction = library.makeFunction(name: pass.rawValue)
                descriptor.colorAttachments[0].pixelFormat = pass == .distances ? .r16Unorm : .rgba32Float
                return (pass, try device.makeRenderPipelineState(descriptor: descriptor))
            })
        }

        func texture(_ format: MTLPixelFormat, _ n: Int) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: n, height: n, mipmapped: false)
            descriptor.usage = [.shaderRead, .renderTarget]
            descriptor.storageMode = .shared
            return try #require(device.makeTexture(descriptor: descriptor))
        }

        func filled<T>(_ format: MTLPixelFormat, _ n: Int, _ values: [T]) throws -> any MTLTexture {
            let texture = try texture(format, n)
            values.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: n * MemoryLayout<T>.stride) }
            return texture
        }

        func run(_ pass: PictureShader.Pass, _ params: Params, _ n: Int, _ textures: [any MTLTexture], _ format: MTLPixelFormat = .rgba32Float) throws -> (texture: any MTLTexture, pixels: [SIMD4<Float>]) {
            let target = try texture(format, n), descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = target
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].storeAction = .store
            let buffer = try #require(queue.makeCommandBuffer()), encoder = try #require(buffer.makeRenderCommandEncoder(descriptor: descriptor))
            var params = params
            encoder.setRenderPipelineState(try #require(pipelines[pass]))
            encoder.setFragmentBytes(&params, length: MemoryLayout<Params>.stride, index: 0)
            for (index, texture) in textures.enumerated() { encoder.setFragmentTexture(texture, index: index) }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            buffer.commit()
            buffer.waitUntilCompleted()
            #expect(buffer.error == nil)
            var out = [SIMD4<Float>](repeating: .zero, count: n * n)
            if format == .rgba32Float { out.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: n * 16, from: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0) } }
            return (target, out)
        }

        /// The light in the air (x) and what is missing of it (y) after the blur, `small` x `small`. `metres`: how far away what is seen there is.
        func air(_ params: Params, _ metres: (_ x: Int, _ y: Int) -> Float) throws -> (texture: any MTLTexture, pixels: [SIMD4<Float>]) {
            let n = SunRayTests.size, depth = try filled(.depth32Float, n, (0..<n * n).map { 0.3 / metres($0 % n, $0 / n) })
            let distances = try run(.distances, params, n / 2, [depth], .r16Unorm).texture
            return try run(.raysSoft, params, SunRayTests.small, [try run(.rays, params, SunRayTests.small, [depth, distances]).texture])
        }
    }

    /// A camera that looks level, 90 degrees wide; the sun `up` and `right` of the middle (degrees).
    private func params(up: Double, right: Double, strength: Float = 0.5, shade: Float = -10_000) -> Params {
        var p = Params(), air = SunRays.Air()
        let u = up * .pi / 180, r = right * .pi / 180
        p.sun = SIMD4(Float(cos(u) * sin(r)), Float(sin(u)), Float(-cos(u) * cos(r)), strength)
        air.shade = shade
        p.setAir(air)
        return p
    }

    private let sky: Float = 1e7

    @Test func strongAtALowSunFaintAtNoonAndNoneInRainOrAtNight() {
        func rays(_ elevation: Double, _ visibility: Float = 1, dry: Bool = true, mist: Float = 0) -> Float {
            Params.rays(sunElevation: elevation, visibility: visibility, towardSun: 1, isDry: dry, mist: mist)
        }
        #expect(rays(6) > 0.5)
        #expect(rays(62) < rays(6) * 0.1)
        #expect(rays(-3) == 0)
        #expect(rays(6, dry: false) == 0)
        #expect(rays(6, SkyConditions(cloudCover: 1, fog: 0.12).sunVisibility) == 0)
        #expect(rays(6, mist: 1) > rays(6))
        // The sun wanders out of sight without a jump.
        let turn = (0...180).map { Params.rays(sunElevation: 6, visibility: 1, towardSun: Float(cos(Double($0) * .pi / 180))) }
        #expect(zip(turn, turn.dropFirst()).allSatisfy { abs($0 - $1) < 0.03 })
        #expect(turn[180] == 0)
    }

    @Test func aTreeThrowsABeamIntoTheAirBeforeAFarSlope() throws {
        guard let bench = try Bench() else { return }
        // Wide land 100 m below the eye that goes on to the horizon, a trunk 40 m away; the sun stands high over the middle, inside of the picture.
        let p = params(up: 30, right: 0), n = Self.size, small = Self.small
        func land(_ y: Int) -> Float { y <= n / 2 ? sky : 100 / ((Float(y) + 0.5) / Float(n) * 2 - 1) }
        let open = try bench.air(p) { _, y in land(y) }.pixels
        let tree = try bench.air(p) { x, y in (x > 120 && x < 136 && y > 80 && y < 150) ? 40 : land(y) }.pixels
        // Below the tree, away from the sun, the light in front of the land is weaker; far to the side nothing changes.
        let below = 46 * small + 32, aside = 46 * small + 4
        #expect(tree[below].x < open[below].x * 0.93)
        #expect(tree[below].y > open[below].y)
        #expect(abs(tree[aside].x - open[aside].x) < 0.002)
    }

    @Test func behindARidgeItIsDarkAndAboveItIsLight() throws {
        guard let bench = try Bench() else { return }
        // The sun behind a mountain wall 2 km away that fills the left half; a slope 6 km away in the right half.
        let p = params(up: 5, right: -20), n = Self.size, small = Self.small
        let air = try bench.air(p) { x, y in y < 100 ? self.sky : x < n / 2 ? 2000 : 6000 }.pixels
        let ridge = air[40 * small + 20], high = air[20 * small + 20]
        #expect(ridge.x < 0.02)
        #expect(ridge.y > ridge.x)
        #expect(high.x > ridge.x)
        // Mountains outside of the picture: their shadow comes from the heights of the land.
        let sunny = try bench.air(params(up: 10, right: 80)) { _, _ in 3000 }.pixels, shady = try bench.air(params(up: 10, right: 80, shade: 2000)) { _, _ in 3000 }.pixels
        #expect(sunny[32 * small + 50].x > 0.005)
        #expect(shady[32 * small + 50].x < 0.001)
    }

    @Test func noJumpWhenTheSunLeavesThePicture() throws {
        guard let bench = try Bench() else { return }
        let small = Self.small
        var last: [SIMD4<Float>]?
        for right in stride(from: 30.0, through: 100, by: 1) {
            let air = try bench.air(params(up: 8, right: right)) { x, y in y < 112 ? self.sky : x % 64 < 12 ? 30 : 2500 }.pixels
            #expect(air.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.x >= 0 && $0.y >= 0 })
            if let last {
                let change = (0..<small * small).map { abs(air[$0].x - last[$0].x) }.reduce(0, +) / Float(small * small)
                #expect(change < 0.012, "sun at \(right) degrees")
            }
            last = air
        }
    }

    @Test func thePatternOfTheStepsIsGoneAfterTheBlur() throws {
        guard let bench = try Bench() else { return }
        let small = Self.small, air = try bench.air(params(up: 12, right: 10)) { _, y in y < 110 ? self.sky : 2000 }.pixels
        // Fourth differences along the rows and columns, away from the edges: nothing of a smooth glow, sixteen times a ripple. (0.005: a ripple of 0.0003, which no screen shows.)
        func ripple(_ i: Int, _ step: Int) -> Float { abs(air[i - 2 * step].x - 4 * air[i - step].x + 6 * air[i].x - 4 * air[i + step].x + air[i + 2 * step].x) }
        for y in 34..<60 {
            for x in 4..<60 {
                #expect(ripple(y * small + x, 1) < 0.005)
                #expect(ripple(y * small + x, small) < 0.005)
            }
        }
    }

    @Test func switchedOffThePictureStaysAsItIs() throws {
        guard let bench = try Bench() else { return }
        var p = params(up: 5, right: 0)
        p.look = SIMD4(0, 0, 0, 1)
        let n = Self.size, depth = try bench.filled(.depth32Float, n, [Float](repeating: 0.001, count: n * n))
        let picture = try bench.filled(.rgba32Float, n, (0..<n * n).map { SIMD4<Float>(0.2, 0.4 + 0.1 * Float($0 / n) / Float(n), 0.6, 1) })
        let white = try bench.filled(.rgba32Float, Self.small, [SIMD4<Float>](repeating: SIMD4(1, 1, 1, 1), count: Self.small * Self.small))
        // (Whatever lies in the texture of the rays, even no numbers at all.)
        let broken = try bench.filled(.rgba32Float, Self.small, [SIMD4<Float>](repeating: SIMD4(repeating: .nan), count: Self.small * Self.small))
        p.rays.x = 0
        let off = try bench.run(.finish, p, n, [depth, picture, white, broken]).pixels, clean = try bench.run(.finish, p, n, [depth, picture, white, white]).pixels
        #expect(off == clean)
        #expect(abs(off[0].x - 0.2) < 1e-5)
        p.rays.x = 1
        let on = try bench.run(.finish, p, n, [depth, picture, white, try bench.air(p) { _, _ in 300 }.texture]).pixels
        #expect(on.allSatisfy { $0.x.isFinite && $0.x <= 1 })
    }

    @Test func valleyAndMountainsAreFound() {
        // A valley floor at 500 m that rises to the south; the sun low in the south behind a ridge 3 km away, 1,500 m high.
        func height(_ east: Double, _ north: Double) -> Double? { north < -2500 && north > -3500 ? 1500 : 500 + max(-north - 3500, 0) * 0.01 }
        let elevation = 12 * Double.pi / 180, sun = SIMD3(0, sin(elevation), cos(elevation)), eye = SIMD3(0.0, 502, 0)
        #expect(SunRays.floor(around: eye, heightAt: height) == 500)
        var around = SunRays.Surroundings(), calls = 0
        let air = around.air(eye: eye, sun: sun, dt: 0.02, tiles: 9) { calls += 1; return height($0, $1) }
        #expect(air.shade > 200 && air.shade < 600)
        #expect(air.height < 0.05)
        #expect(calls < 90)
        // Standing still costs nothing more, and from the top of the ridge the sun is seen.
        _ = around.air(eye: eye, sun: sun, dt: 0.02, tiles: 9) { calls += 1; return height($0, $1) }
        #expect(calls < 90)
        #expect(around.air(eye: SIMD3(0, 1560, 3400), sun: sun, dt: 0.02, tiles: 9, heightAt: height).shade < 0)
        // Nothing known of the land: as in the sun.
        var empty = SunRays.Surroundings()
        #expect(empty.air(eye: eye, sun: sun, dt: 0.02, tiles: 0) { _, _ in nil } .shade < -1000)
    }

    @Test func flatLandThrowsNoShadowWhenTheSunIsOutOfThePicture() throws {
        guard let bench = try Bench() else { return }
        // Level ground 2 m below the eye; the sun 60 degrees to the right, 20 high.
        let n = Self.size, elevation = 20 * Double.pi / 180, sun = SIMD3(sin(1.047) * cos(elevation), sin(elevation), -cos(1.047) * cos(elevation))
        func land(_ y: Int) -> Float { y <= n / 2 ? sky : 2 / ((Float(y) + 0.5) / Float(n) * 2 - 1) }
        var around = SunRays.Surroundings(), found = params(up: 20, right: 60), hill = found
        found.setAir(around.air(eye: SIMD3(0, 2, 0), sun: sun, dt: 0.02, tiles: 1) { _, _ in 0 })
        let open = try bench.air(params(up: 20, right: 60)) { _, y in land(y) }.pixels, flat = try bench.air(found) { _, y in land(y) }.pixels
        let sums = (open.map(\.x).reduce(0, +), flat.map(\.x).reduce(0, +))
        #expect(sums.1 > sums.0 * 0.9, "\(sums)")
        // A mountain 4 km away in the direction of the sun does.
        around = SunRays.Surroundings()
        hill.setAir(around.air(eye: SIMD3(0, 2, 0), sun: sun, dt: 0.02, tiles: 1) { e, n in simd_length(SIMD2(e, n)) > 4000 ? 2600 : 0 })
        #expect(try bench.air(hill) { _, y in land(y) }.pixels.map(\.x).reduce(0, +) < sums.0 * 0.5)
    }

    @Test func cloudBeamsNeedGapsAndGoOnOverTheEdge() {
        #expect(SunRays.clouds(SkyConditions(cloudCover: 0, fog: 0)) == 0)
        #expect(SunRays.clouds(SkyConditions(cloudCover: 0.5, fog: 0)) > 0.9)
        #expect(SunRays.clouds(SkyConditions(cloudCover: 1, fog: 0)) == 0)
        let sun = simd_normalize(SIMD3(0.5, 0.2, -0.8)), side = SunRays.across(sun: sun).side
        let a = SunRays.place(eye: .zero, sun: sun), b = SunRays.place(eye: side * SunRays.period * 40.25, sun: sun)
        #expect(abs(b.x - a.x - 0.25) < 1e-3)
        #expect(abs(simd_dot(side, sun)) < 1e-9)
    }
}
#endif
