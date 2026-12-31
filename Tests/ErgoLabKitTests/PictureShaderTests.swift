// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

#if canImport(Metal)
import Testing
import Foundation
import Metal
import simd
@testable import ErgoLabKit

/// Runs the passes of the picture effects on small made-up pictures. (A machine without a graphics device skips what needs one.)
@Suite struct PictureShaderTests {
    private static let size = 128

    private struct Bench {
        let device: any MTLDevice, queue: any MTLCommandQueue, libraries: [String: any MTLLibrary]

        init?() throws {
            guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory, let queue = device.makeCommandQueue() else { return nil }
            self.device = device
            self.queue = queue
            // (Each pass by itself, as the app does it.)
            libraries = try Dictionary(uniqueKeysWithValues: PictureShader.Pass.allCases.map { ($0.rawValue, try device.makeLibrary(source: PictureShader.source(of: $0), options: nil)) }
                                   + [("alone", try device.makeLibrary(source: PictureShader.common + ColourGrading.source + ColourGradingTests.alone, options: nil))])
        }

        func texture(_ format: MTLPixelFormat, size: Int, height: Int? = nil, usage: MTLTextureUsage = .shaderRead) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size, height: height ?? size, mipmapped: false)
            descriptor.usage = usage
            descriptor.storageMode = .shared
            return try #require(device.makeTexture(descriptor: descriptor))
        }

        func depth(width n: Int = PictureShaderTests.size, height: Int = PictureShaderTests.size, _ value: (Int, Int) -> Float) throws -> any MTLTexture {
            let texture = try texture(.depth32Float, size: n, height: height)
            let values = (0..<n * height).map { value($0 % n, $0 / n) }
            values.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, n, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: n * 4) }
            return texture
        }

        func picture(_ value: (Int, Int) -> SIMD4<UInt8>) throws -> any MTLTexture {
            let n = PictureShaderTests.size, texture = try texture(.rgba8Unorm, size: n)
            let values = (0..<n * n).map { value($0 % n, $0 / n) }
            values.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: n * 4) }
            return texture
        }

        /// The shade at half size, with the distances it needs.
        func contact(_ params: PictureShader.Params, size: Int, height: Int? = nil, _ depth: any MTLTexture) throws -> [SIMD4<UInt8>] {
            try run("pictureContact", params, size: size, height: height, [depth, try run("pictureDistances", params, size: size, height: height, [depth], .r16Unorm).0]).1
        }

        func run(_ name: String, _ params: PictureShader.Params, size: Int, height: Int? = nil, _ textures: [any MTLTexture], _ format: MTLPixelFormat = .rgba8Unorm) throws -> (any MTLTexture, [SIMD4<UInt8>]) {
            let height = height ?? size, target = try texture(format, size: size, height: height, usage: [.renderTarget, .shaderRead])
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = libraries[name]?.makeFunction(name: "pictureCorner")
            descriptor.fragmentFunction = libraries[name]?.makeFunction(name: name)
            descriptor.colorAttachments[0].pixelFormat = format
            let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            let buffer = try #require(queue.makeCommandBuffer()), encoder = try #require(buffer.makeRenderCommandEncoder(descriptor: pass))
            var params = params
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&params, length: MemoryLayout<PictureShader.Params>.stride, index: 0)
            for (index, texture) in textures.enumerated() { encoder.setFragmentTexture(texture, index: index) }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            buffer.commit()
            buffer.waitUntilCompleted()
            #expect(buffer.error == nil)
            var out = [SIMD4<UInt8>](repeating: .zero, count: format == .rgba8Unorm ? size * height : 0)
            guard !out.isEmpty else { return (target, out) }
            out.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, height), mipmapLevel: 0) }
            return (target, out)
        }
    }

    private var plain: PictureShader.Params {
        var p = PictureShader.Params()
        p.look = SIMD4(1, 160, 0, 1)
        return p
    }

    @Test func layoutIsThatOfTheShader() {
        #expect(MemoryLayout<PictureShader.Params>.stride == 240)
        var p = PictureShader.Params()
        p.setProjection(simd_float4x4(columns: (SIMD4(1.5, 0, 0, 0), SIMD4(0, 2, 0, 0), SIMD4(0, 0, 0.001, -1), SIMD4(0, 0, 0.3, 0))))
        #expect(p.projection == SIMD4(1.5, 2, 0.001, 0.3))
    }

    @Test func raysAndColoursKeepOutOfEachOthersValues() {
        var air = SunRays.Air()
        (air.height, air.shade, air.ridge, air.clouds, air.place) = (1.5, 40, 900, 0.7, SIMD2(0.2, 0.6))
        var one = PictureShader.Params(), other = PictureShader.Params()
        one.setAir(air)
        one.setGrading(.lowSun)
        other.setGrading(.lowSun)
        #expect(one.grade == other.grade && one.shade == other.shade && one.look == other.look)
        other.setAir(air)
        #expect(one == other && one.air == SIMD4(0, 900, 0, 1.5))
    }

    @Test func raysOnlyTowardsALowClearSun() {
        func rays(_ elevation: Double, _ visibility: Float, _ toward: Float) -> Float {
            PictureShader.Params.rays(sunElevation: elevation, visibility: visibility, towardSun: toward)
        }
        #expect(rays(10, 1, 1) > rays(60, 1, 1))
        #expect(rays(60, 1, 1) > 0)
        #expect(rays(10, 1, -0.5) == 0)
        #expect(rays(-5, 1, 1) == 0)
        #expect(rays(10, 0.2, 1) == 0)
    }

    /// Packed into 16 bits the distances stay exact to 0.02 % up to 800 m and to 0.05 % up to 10 km; the sky is further away.
    @Test func smallDistancesAreExact() throws {
        guard let bench = try Bench() else { return }
        let n = Self.size, away = { (y: Int) in Float(0.2 * pow(50_000, Double(y) / Double(n - 1))) }          // 0.2 m to 10 km
        let (texture, _) = try bench.run("pictureDistances", plain, size: n / 2, [try bench.depth { x, y in x < n / 2 ? 0.3 / away(y) : 0 }], .r16Unorm)
        var packed = [UInt16](repeating: 0, count: n * n / 4)
        packed.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!, bytesPerRow: n, from: MTLRegionMake2D(0, 0, n / 2, n / 2), mipmapLevel: 0) }
        func metres(_ value: UInt16) -> Float { let l = Float(value) / 65535 * 14; return exp2(l + max(l - 13, 0) * 3) * 0.1 }
        let worst = (0..<n / 2).map { abs(metres(packed[$0 * n / 2]) / away($0 * 2) - 1) }.max() ?? 1
        #expect(worst < 0.0005)
        #expect((0..<n / 2).allSatisfy { away($0 * 2) > 800 || abs(metres(packed[$0 * n / 2]) / away($0 * 2) - 1) < 0.0002 })
        #expect((0..<n / 2).allSatisfy { metres(packed[$0 * n / 2 + n / 2 - 1]) > 13_000 })
    }

    @Test func contactShadowsLieInCornersOnly() throws {
        guard let bench = try Bench() else { return }
        // A floor 1.5 m below the eye that meets a wall 6 m away; then the floor alone; then nothing but sky.
        let n = Self.size
        func floor(_ y: Int) -> Float { let ndc = 1 - (Float(y) + 0.5) / Float(n) * 2; return ndc < 0 ? 1.5 / -ndc : .infinity }
        let corner = try bench.depth { _, y in 0.3 / min(floor(y), 6) }
        let dark = try bench.contact(plain, size: n / 2, corner)
        let open = try bench.contact(plain, size: n / 2, try bench.depth { _, y in 0.3 / min(floor(y), 1e7) })
        let sky = try bench.contact(plain, size: n / 2, try bench.depth { _, _ in 0 })
        func row(_ pixels: [SIMD4<UInt8>], _ y: Int) -> Int { (16..<48).reduce(0) { $0 + Int(pixels[y * n / 2 + $1].x) } / 32 }
        // The wall meets the floor at ndc -0.25: row 40 of 64.
        #expect(row(dark, 40) < 190)
        #expect(row(dark, 8) > 250)
        #expect(row(open, 40) > 245)
        #expect(sky.allSatisfy { $0.x == 255 })
    }

    /// The picture of an iPhone (lines ran across the slopes there): flat ground, steep slopes and a tilted back are open everywhere.
    @Test(arguments: [SIMD2(1290, 2796), SIMD2(1320, 2868), SIMD2(1640, 2360), SIMD2(1179, 2556)])
    func contactShadowsLeaveNoLinesOnFlatThings(size: SIMD2<Int>) throws {
        guard let bench = try Bench() else { return }
        var p = plain
        p.projection = SIMD4(1.7 * Float(size.y) / Float(size.x), 1.7, 0, 0.3)
        for (normal, distance) in [(SIMD3<Float>(0, 1, 0), Float(1.8)), (SIMD3(-0.5, 0.8, 0.33), 1.5), (SIMD3(0.1, 0.35, 0.93), 4)] {
            let n = simd_normalize(normal)
            let plane = try bench.depth(width: size.x, height: size.y) { x, y in
                let way = SIMD3(((Float(x) + 0.5) / Float(size.x) * 2 - 1) / p.projection.x, (1 - (Float(y) + 0.5) / Float(size.y) * 2) / p.projection.y, -1)
                let along = -simd_dot(way, n)
                return along > 0 ? 0.3 * along / distance : 0
            }
            let shade = try bench.contact(p, size: size.x / 2, height: size.y / 2, plane)
            let darkest = shade.map(\.x).min() ?? 0, dark = shade.filter { $0.x < 250 }.count
            #expect(dark == 0, "\(size) \(normal): \(dark) of \(shade.count) darkened, darkest \(darkest)")
        }
    }

    @Test func raysComeFromTheOpenSkyAroundTheSun() throws {
        guard let bench = try Bench() else { return }
        var p = plain
        p.sun = SIMD4(0, 0, -1, 0.5)
        func rays(_ value: Float) throws -> [SIMD4<UInt8>] {
            let depth = try bench.depth { _, _ in value }
            return try bench.run("pictureRays", p, size: 32, [depth, try bench.run("pictureDistances", p, size: 64, [depth], .r16Unorm).0]).1
        }
        let open = try rays(0), hidden = try rays(0.01)
        #expect(open[16 * 32 + 16].x > 60)
        #expect(open[16 * 32 + 16].x > open[0].x)
        #expect(hidden.allSatisfy { $0.x == 0 })
        p.sun = SIMD4(0, 0, 1, 0.5)
        #expect(try rays(0).allSatisfy { $0.x == 0 })
    }

    /// The colours in the pass before give what a pass of their own gave (to a step or two of the 8 bits that lay between).
    @Test func gradingInTheLastPassIsTheSameAsAfterIt() throws {
        guard let bench = try Bench() else { return }
        let n = Self.size, depth = try bench.depth { _, y in 0.3 / Float(3 + y) }
        let picture = try bench.picture { x, y in SIMD4(UInt8(20 + x * 3 / 2), UInt8(30 + y * 3 / 2), UInt8(40 + (x + y) / 2), 255) }
        let one = try bench.picture { _, _ in SIMD4(255, 255, 255, 255) }, none = try bench.picture { _, _ in SIMD4(0, 0, 0, 255) }
        for look in [GradingLook.day, .lowSun, .night] {
            var p = plain
            p.setGrading(look)
            p.blur.x = 0.05
            p.before = simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0.2, 0, -0.6, 1)))
            for (name, textures) in [("pictureFinish", [depth, picture, one, none, try bench.run("pictureDistances", p, size: n / 2, [depth], .r16Unorm).0]), ("pictureBlur", [depth, picture])] {
                let apart = try bench.run("alone", p, size: n, [try bench.run(name, p, size: n, textures).0]).1, together = try bench.run(name + "Graded", p, size: n, textures).1
                let worst = zip(apart, together).map { a, b in (0..<3).map { abs(Int(a[$0]) - Int(b[$0])) }.max()! }.max()!
                #expect(worst <= 2)
            }
        }
    }

    @Test func finishKeepsFlatColoursAndSoftensStairs() throws {
        guard let bench = try Bench() else { return }
        let n = Self.size, sky = try bench.depth { _, _ in 0 }
        let one = try bench.picture { _, _ in SIMD4(255, 255, 255, 255) }, none = try bench.picture { _, _ in SIMD4(0, 0, 0, 255) }
        let flat = try bench.run("pictureFinish", plain, size: n, [sky, try bench.picture { _, _ in SIMD4(90, 140, 200, 255) }, one, none]).1
        #expect(flat.allSatisfy { $0 == SIMD4(90, 140, 200, 255) })
        // A slanting edge between black and white: only its pixels get values in between.
        let edge = try bench.run("pictureFinish", plain, size: n, [sky, try bench.picture { x, y in x * 3 > y + n ? SIMD4(255, 255, 255, 255) : SIMD4(0, 0, 0, 255) }, one, none]).1
        let between = edge.filter { $0.x > 20 && $0.x < 235 }.count
        #expect(between > n / 2 && between < n * 4)
        // Upright: the top row of the picture stays on top.
        let halves = try bench.run("pictureFinish", plain, size: n, [sky, try bench.picture { _, y in y < n / 2 ? SIMD4(255, 0, 0, 255) : SIMD4(0, 0, 255, 255) }, one, none]).1
        #expect(halves[0].x == 255 && halves[n * n - 1].z == 255)
    }
}
#endif
