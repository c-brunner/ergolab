// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

#if canImport(Metal)
import Testing
import Foundation
import Metal
import simd
@testable import ErgoLabKit

/// Runs the contact shadows on made-up scenes: a level ground, boxes on it, an eye above it that looks along -z. (A machine without a graphics device skips it.)
@Suite struct ContactShadowTests {
    private struct Box { var low, high: SIMD3<Float> }

    /// A picture of level ground (y = 0) with boxes on it, seen from `eye`.
    private struct View {
        var width = 390, height = 844, eye = SIMD3<Float>(0, 1.6, 0), boxes: [Box] = []
        var params: PictureShader.Params {
            var p = PictureShader.Params()
            p.look = SIMD4(1, 160, 0, 1)
            p.projection = SIMD4(1.7 * Float(height) / Float(width), 1.7, 0, 0.3)
            p.contact = SIMD4(1, 0, 0, 0)
            return p
        }

        /// The values of the depth: 0.3 / distance, 0 for the sky. (Rows of ground first, then only the pixels a box can cover: this runs unoptimised.)
        func depth() -> [Float] {
            let scale = params.projection
            var values: [Float] = []
            values.reserveCapacity(width * height)
            for y in 0..<height {
                let down = ((Float(y) + 0.5) / Float(height) * 2 - 1) / scale.y
                values.append(contentsOf: repeatElement(down > 0 ? 0.3 * down / eye.y : 0, count: width))
            }
            for box in boxes {
                let corners = (0..<8).map { pixel(SIMD3($0 & 1 == 0 ? box.low.x : box.high.x, $0 & 2 == 0 ? box.low.y : box.high.y, $0 & 4 == 0 ? box.low.z : box.high.z)) }
                let xs = corners.map(\.x), ys = corners.map(\.y)
                for y in max(ys.min()! - 1, 0)...min(ys.max()! + 1, height - 1) {
                    for x in max(xs.min()! - 1, 0)...min(xs.max()! + 1, width - 1) {
                        let way = SIMD3(((Float(x) + 0.5) / Float(width) * 2 - 1) / scale.x, (1 - (Float(y) + 0.5) / Float(height) * 2) / scale.y, -1)
                        let a = (box.low - eye) / way, b = (box.high - eye) / way
                        let enter = simd_min(a, b).max(), leave = simd_max(a, b).min()
                        if enter > 0, enter < leave { values[y * width + x] = max(values[y * width + x], 0.3 / enter) }
                    }
                }
            }
            return values
        }

        /// The pixel that shows a place.
        func pixel(_ place: SIMD3<Float>) -> SIMD2<Int> {
            let v = place - eye, p = params.projection
            return SIMD2(Int((v.x * p.x / -v.z * 0.5 + 0.5) * Float(width)), Int((0.5 - v.y * p.y / -v.z * 0.5) * Float(height)))
        }
    }

    private final class Bench {
        let device: any MTLDevice, queue: any MTLCommandQueue, distances, contact, finish: any MTLRenderPipelineState

        init?() throws {
            guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory, let queue = device.makeCommandQueue() else { return nil }
            func pipeline(_ pass: PictureShader.Pass, _ format: MTLPixelFormat = .rgba8Unorm) throws -> any MTLRenderPipelineState {
                let library = try device.makeLibrary(source: PictureShader.source(of: pass), options: nil), descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: "pictureCorner")
                descriptor.fragmentFunction = library.makeFunction(name: pass.rawValue)
                descriptor.colorAttachments[0].pixelFormat = format
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            (self.device, self.queue) = (device, queue)
            (distances, contact, finish) = (try pipeline(.distances, .r16Unorm), try pipeline(.contact), try pipeline(.finish))
        }

        func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int, _ usage: MTLTextureUsage = .shaderRead) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.usage = usage
            descriptor.storageMode = .shared
            return try #require(device.makeTexture(descriptor: descriptor))
        }

        func depth(_ view: View) throws -> any MTLTexture {
            let texture = try texture(.depth32Float, view.width, view.height)
            view.depth().withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, view.width, view.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: view.width * 4) }
            return texture
        }

        func plain(_ colour: SIMD4<UInt8>, _ width: Int, _ height: Int) throws -> any MTLTexture {
            let texture = try texture(.rgba8Unorm, width, height)
            [SIMD4<UInt8>](repeating: colour, count: width * height).withUnsafeBytes {
                texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 4)
            }
            return texture
        }

        func draw(_ pipeline: any MTLRenderPipelineState, _ params: PictureShader.Params, _ width: Int, _ height: Int, _ textures: [any MTLTexture], _ format: MTLPixelFormat = .rgba8Unorm) throws -> (any MTLTexture, [SIMD4<UInt8>]) {
            let target = try texture(format, width, height, [.renderTarget, .shaderRead]), pass = MTLRenderPassDescriptor()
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
            var out = [SIMD4<UInt8>](repeating: .zero, count: format == .rgba8Unorm ? width * height : 0)
            guard !out.isEmpty else { return (target, out) }
            out.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0) }
            return (target, out)
        }

        /// The distances at half size.
        func small(_ depth: any MTLTexture, _ params: PictureShader.Params) throws -> any MTLTexture {
            try draw(distances, params, depth.width / 2, depth.height / 2, [depth], .r16Unorm).0
        }

        func shade(_ view: View, _ params: PictureShader.Params) throws -> (any MTLTexture, [SIMD4<UInt8>]) {
            let depth = try depth(view)
            return try draw(contact, params, view.width / 2, view.height / 2, [depth, try small(depth, params)])
        }

        /// A picture of one colour after both passes.
        func whole(_ view: View, _ params: PictureShader.Params, colour: SIMD4<UInt8> = SIMD4(200, 200, 200, 255)) throws -> [SIMD4<UInt8>] {
            let depth = try depth(view), small = try small(depth, params), shade = try draw(contact, params, view.width / 2, view.height / 2, [depth, small]).0
            return try draw(finish, params, view.width, view.height, [depth, try plain(colour, view.width, view.height), shade, try plain(SIMD4(0, 0, 0, 255), 4, 4), small]).1
        }
    }

    private static func sun(_ x: Float, _ y: Float, _ z: Float) -> SIMD4<Float> { SIMD4(simd_normalize(SIMD3(x, y, z)), 0) }
    private static let post = Box(low: SIMD3(-0.04, 0, -4.08), high: SIMD3(0.04, 0.8, -4))

    /// The mean of 5 x 5 pixels at a place.
    private func light(_ picture: [SIMD4<UInt8>], _ view: View, _ place: SIMD3<Float>) -> Double {
        let middle = view.pixel(place)
        var sum = 0
        for y in -2...2 { for x in -2...2 { sum += Int(picture[(middle.y + y) * view.width + middle.x + x].x) } }
        return Double(sum) / 25
    }

    @Test(arguments: [SIMD2(1290, 2796), SIMD2(1320, 2868), SIMD2(1640, 2360), SIMD2(1179, 2556)])
    func theSunLeavesNoLinesOnFlatGround(size: SIMD2<Int>) throws {
        guard let bench = try Bench() else { return }
        let view = View(width: size.x, height: size.y), depth = try bench.depth(view)
        for sun in [Self.sun(1, 0.13, 0), Self.sun(0.2, 0.1, -1), Self.sun(-0.3, 0.2, 1), Self.sun(0.1, 1, 0.3)] {
            var p = view.params
            p.sun = sun
            p.contact.y = 0.6
            let shade = try bench.draw(bench.contact, p, size.x / 2, size.y / 2, [depth]).1
            #expect(!shade.contains { $0.x <= 250 || $0.y != 255 }, "\(size) \(sun)")
        }
    }

    @Test func aPostThrowsAShortShadowAwayFromTheSun() throws {
        guard let bench = try Bench() else { return }
        let view = View(width: 1170, height: 2532, boxes: [Self.post])
        var p = view.params
        p.sun = Self.sun(1, 0.7, 0)
        let without = try bench.whole(view, p)
        p.contact.y = 0.5
        let with = try bench.whole(view, p)
        let shadow = SIMD3<Float>(-0.15, 0, -4.04), sunny = SIMD3<Float>(0.15, 0, -4.04), away = SIMD3<Float>(-1, 0, -4.04)
        #expect(light(with, view, shadow) < light(without, view, shadow) * 0.75)
        #expect(abs(light(with, view, sunny) - light(without, view, sunny)) < 2)
        #expect(light(with, view, away) > 195)
        // The shade of the sun keeps some blue.
        let dark = view.pixel(shadow), colour = with[dark.y * view.width + dark.x]
        #expect(colour.z > colour.x)
        // From the other side.
        p.sun = Self.sun(-1, 0.7, 0)
        let other = try bench.whole(view, p)
        #expect(light(other, view, sunny) < light(other, view, shadow))
    }

    @Test func thingsStandOnTheGroundWithoutSun() throws {
        guard let bench = try Bench() else { return }
        let view = View(width: 1170, height: 2532, boxes: [Box(low: SIMD3(-0.4, 0, -5), high: SIMD3(0.4, 0.8, -4.2))])
        let picture = try bench.whole(view, view.params)
        #expect(light(picture, view, SIMD3(0, 0, -4.17)) < 165)
        #expect(light(picture, view, SIMD3(0, 0, -3.2)) > 195)
        #expect(picture[0].x == 200)
    }

    /// The rider in front of ground far behind: no dark rim around it.
    @Test func noHaloAroundThingsInFront() throws {
        guard let bench = try Bench() else { return }
        let view = View(width: 1170, height: 2532, boxes: [Box(low: SIMD3(-0.25, 0.9, -4.3), high: SIMD3(0.25, 1.5, -4))])
        var p = view.params
        p.sun = Self.sun(0.5, 0.4, 1)
        p.contact.y = 0.6
        let picture = try bench.whole(view, p)
        let left = view.pixel(SIMD3(-0.25, 1.2, -4)), right = view.pixel(SIMD3(0.25, 1.2, -4))
        for away in [3, 8, 20, 60] {
            #expect(picture[left.y * view.width + left.x - away].x > 194, "\(away) left")
            #expect(picture[right.y * view.width + right.x + away].x > 194, "\(away) right")
        }
    }

    @Test func skyAndFarThingsHaveNoneAndOffIsOff() throws {
        guard let bench = try Bench() else { return }
        let view = View(boxes: [Self.post])
        var p = view.params
        p.sun = Self.sun(1, 0.7, 0)
        p.contact.y = 0.6
        let shade = try bench.shade(view, p).1
        #expect(shade[..<(view.width / 2 * 100)].allSatisfy { $0 == SIMD4(255, 255, 255, 255) })
        // Fog: only what is near.
        p.look.y = 3.5
        #expect(try bench.whole(view, p).allSatisfy { $0 == SIMD4(200, 200, 200, 255) })
        p.look.y = 160
        p.contact.x = 0
        #expect(try bench.whole(view, p).allSatisfy { $0 == SIMD4(200, 200, 200, 255) })
    }

    /// A ride past a post, 1/10 s and a little from one picture to the next: the shade at its foot stays as dark as it is.
    @Test func theShadeDoesNotShimmer() throws {
        guard let bench = try Bench() else { return }
        var foot: [Double] = [], beside: [Double] = []
        for step in 0..<12 {
            let view = View(width: 1170, height: 2532, eye: SIMD3(0.003 * Float(step), 1.6, -0.0013 * Float(step) * Float(step)), boxes: [Self.post, Box(low: SIMD3(0.8, 0, -5), high: SIMD3(1.4, 0.6, -4.4))])
            var p = view.params
            p.sun = Self.sun(1, 0.7, 0)
            p.contact.y = 0.5
            let picture = try bench.whole(view, p)
            foot.append(light(picture, view, SIMD3(-0.15, 0, -4.04)))
            beside.append(light(picture, view, SIMD3(1.1, 0, -4.36)))
        }
        for row in [foot, beside] {
            let jumps = zip(row, row.dropFirst()).map { abs($0 - $1) }
            #expect(jumps.max()! < 8, "\(row)")
        }
    }

    @Test func onlyTheSunThrowsThem() {
        func strength(_ weather: WeatherChoice, hour: Double, maps: Bool = false, tunnel: Double = 0, open: Float = 1) -> Float {
            let environment = LiveEnvironment(setting: .summer, time: .custom, customHour: hour, latitude: 47, weather: weather)
            return ContactShadows.sun(environment: environment, hasShadowMaps: maps, tunnelDark: tunnel, open: open)
        }
        #expect(strength(.clear, hour: 12) > 0.4)
        #expect(strength(.clear, hour: 0) == 0 && strength(.foggy, hour: 12) == 0 && strength(.overcast, hour: 12) == 0)
        #expect(strength(.clear, hour: 12, maps: true) == 0 && strength(.clear, hour: 12, tunnel: 1) == 0 && strength(.clear, hour: 12, open: 0) == 0)
    }
}
#endif
