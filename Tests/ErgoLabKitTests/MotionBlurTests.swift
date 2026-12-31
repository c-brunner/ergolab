// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
import simd
#if canImport(Metal)
import Metal
#endif
@testable import ErgoLabKit

@Suite struct MotionBlurTests {
    private static let straight = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)

    /// Rides ahead (-z) at a speed (m/s), turning left at a rate (radians a second).
    private func ride(_ speed: Double, turning rate: Double = 0, seconds: Double = 3, dt: Double = 1 / 60) -> CameraMovement {
        var movement = CameraMovement(), position = SIMD3<Float>(100, 5, -300), angle = 0.0
        for _ in 0..<Int(seconds / dt) {
            angle += rate * dt
            let orientation = simd_quatf(angle: Float(angle), axis: [0, 1, 0])
            position += orientation.act([0, 0, Float(-speed * dt)])
            movement.step(position: position, orientation: orientation, view: 0, isMoving: true, dt: dt)
        }
        return movement
    }

    @Test func speedDoesNotDependOnThePictureRate() {
        for dt in [1.0 / 120, 1.0 / 60, 1.0 / 20] {
            let movement = ride(15, dt: dt)
            #expect(abs(movement.velocity.z + 15) < 0.1 && abs(movement.velocity.x) < 0.1, "\(dt): \(movement.velocity)")
        }
        // A pause of the app of 1.5 s: the same speed, so the same smear as before.
        var movement = ride(15)
        let before = movement.before
        movement.step(position: [100, 5, -300 - 45], orientation: Self.straight, view: 0, isMoving: true, dt: 1 / 60)          // (where the ride is after 3 s)
        movement.step(position: [100, 5, -300 - 45 - 22.5], orientation: Self.straight, view: 0, isMoving: true, dt: 1.5)
        #expect(abs(movement.before.columns.3.z - before.columns.3.z) < 0.01)
    }

    @Test func nothingWhenStandingAfterAJumpOrWithAnotherCamera() {
        #expect(CameraMovement().limit == 0 && CameraMovement().before == matrix_identity_float4x4)
        #expect(ride(15, seconds: 0.3).limit == 0)
        let end = SIMD3<Float>(100, 5, -345), next = end + SIMD3(0, 0, -0.25)
        var standing = ride(15), jumped = ride(15), other = ride(15), on = ride(15)
        standing.step(position: end, orientation: Self.straight, view: 0, isMoving: false, dt: 1 / 60)
        jumped.step(position: end + SIMD3(500, 0, 0), orientation: Self.straight, view: 0, isMoving: true, dt: 1 / 60)
        other.step(position: next, orientation: Self.straight, view: 1, isMoving: true, dt: 1 / 60)
        on.step(position: next, orientation: Self.straight, view: 0, isMoving: true, dt: 1 / 60)
        #expect(standing.limit == 0 && jumped.limit == 0 && other.limit == 0)
        #expect(on.limit > 0.01)
    }

    @Test func growsWithTheSpeedAndStaysSmall() {
        let limits = [0, 5, 30, 50, 70].map { MotionBlur.limit(speed: Float($0) / 3.6) }
        #expect(limits[0] == 0 && limits == limits.sorted())
        #expect(limits[2] < 0.01 && limits[4] > 0.019 && limits[4] <= 0.02)
        #expect(MotionBlur.shutter(speed: 100) <= 1 / 59 && MotionBlur.shutter(speed: 0) >= 1 / 101)
    }

    @Test func turningLeavesOutSwayingAndHasALimit() {
        func angle(_ rate: Double) -> Float { let m = ride(10, turning: rate).before; return acos(min(m.columns.0.x, 1)) }
        #expect(angle(0.02) < 1e-3)
        #expect(angle(0.2) > 5e-4 && angle(3) < 0.3 * 0.5 / 60 + 5e-4)
        // Turning left, a thing straight ahead was further left in the picture before: the camera looked further right then.
        let then = ride(0.01, turning: 0.5).before * SIMD4<Float>(0, 0, -1000, 1)
        #expect(then.x < -0.5)
    }

#if canImport(Metal)
    private static let width = 400, height = 800

    /// Runs the pass on a flat road seen from 1.85 m above it, under an empty sky. `rider`: draws the figure as a red board that stands 4.5 m ahead, `handlebar`: one close
    /// to the eye. `roadLift`: how much higher the road is drawn than the rider stands.
    private func blurred(_ movement: CameraMovement, rider: Bool = false, near: Bool = false, handlebar: Bool = false, roadLift: Float = 0) throws -> (before: [SIMD4<UInt8>], after: [SIMD4<UInt8>])? {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory, let queue = device.makeCommandQueue() else { return nil }
        let w = Self.width, h = Self.height
        var p = PictureShader.Params()
        p.projection = SIMD4(1.732 * Float(h) / Float(w), 1.732, 0, 0.3)
        p.before = movement.before
        p.blur = SIMD4(movement.limit, 0, 0, 0)
        p.rider = handlebar ? SIMD4(0, 0, 0, -1.15) : SIMD4(0, -1.85, -4.5, 0.05)
        var depths = [Float](), colours = [SIMD4<UInt8>]()
        for y in 0..<h { for x in 0..<w {
            let sx = ((Float(x) + 0.5) / Float(w) * 2 - 1) / p.projection.x, sy = (1 - (Float(y) + 0.5) / Float(h) * 2) / p.projection.y
            let far = sy < 0 ? (1.85 - roadLift) / -sy : .infinity
            let grey: UInt8 = (y / 2) % 2 == 0 ? 200 : 60
            let up = sy * 4.5 + 1.85
            if handlebar, abs(sy + 0.4) < 0.05 {
                depths.append(0.3 / 0.8); colours.append(SIMD4(255, 0, 0, 255))
            } else if rider, up > 0.03, up < 1.8, abs(sx * 4.5) < (up < 0.11 ? 0.04 : 0.2) {
                depths.append(0.3 / 4.5); colours.append(SIMD4(255, 0, 0, 255))
            } else if near, sx > 0.1, sx < 0.2, sy > -0.3 {
                depths.append(0.3 / 5); colours.append(SIMD4(0, 255, 0, 255))
            } else { depths.append(0.3 / far); colours.append(sy < 0 ? SIMD4(grey, grey, grey, 255) : SIMD4(120, 160, 220, 255)) }
        } }
        func texture(_ format: MTLPixelFormat, _ usage: MTLTextureUsage) throws -> any MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.usage = usage
            d.storageMode = .shared
            return try #require(device.makeTexture(descriptor: d))
        }
        let all = MTLRegionMake2D(0, 0, w, h)
        let depth = try texture(.depth32Float, .shaderRead), picture = try texture(.rgba8Unorm, .shaderRead), target = try texture(.rgba8Unorm, [.renderTarget, .shaderRead])
        depths.withUnsafeBytes { depth.replace(region: all, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
        colours.withUnsafeBytes { picture.replace(region: all, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
        let library = try device.makeLibrary(source: PictureShader.source(of: .blur), options: nil), descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "pictureCorner")
        descriptor.fragmentFunction = library.makeFunction(name: "pictureBlur")
        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let buffer = try #require(queue.makeCommandBuffer()), encoder = try #require(buffer.makeRenderCommandEncoder(descriptor: pass))
        encoder.setRenderPipelineState(try device.makeRenderPipelineState(descriptor: descriptor))
        encoder.setFragmentBytes(&p, length: MemoryLayout<PictureShader.Params>.stride, index: 0)
        encoder.setFragmentTexture(depth, index: 0)
        encoder.setFragmentTexture(picture, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        #expect(buffer.error == nil)
        var out = [SIMD4<UInt8>](repeating: .zero, count: w * h)
        out.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: all, mipmapLevel: 0) }
        return (colours, out)
    }

    /// Mean change of the red channel in a row, between two columns.
    private func change(_ r: (before: [SIMD4<UInt8>], after: [SIMD4<UInt8>]), row: Int, _ columns: Range<Int> = 0..<400) -> Double {
        columns.reduce(0.0) { $0 + abs(Double(r.before[row * Self.width + $1].x) - Double(r.after[row * Self.width + $1].x)) } / Double(columns.count)
    }

    @Test func roadCloseByIsSmearedAndTheDistanceIsSharp() throws {
        guard let fast = try blurred(ride(70 / 3.6)), let still = try blurred(CameraMovement()) else { return }
        #expect(still.before == still.after)
        #expect(change(fast, row: 780) > 30)
        #expect(change(fast, row: 420) == 0)
        #expect((0..<400).allSatisfy { change(fast, row: $0) == 0 }, "the sky moved")
    }

    /// (Seen in the app: a sharp patch of 2 m lay around the bike where the road was drawn 5 cm higher.)
    @Test(arguments: [Float(0), 0.05, 0.09]) func roadAroundTheBikeIsSmearedToo(lift: Float) throws {
        guard let r = try blurred(ride(70 / 3.6), roadLift: lift) else { return }
        for row in [670, 680, 690, 700] {
            #expect(change(r, row: row, 150..<190) > 20 && change(r, row: row, 210..<250) > 20, "row \(row)")
        }
    }

    @Test(arguments: [false, true]) func theRiderStaysSharpAndDoesNotRunIntoTheRoad(handlebar: Bool) throws {
        guard let r = try blurred(ride(70 / 3.6), rider: !handlebar, handlebar: handlebar) else { return }
        var checked = 0, wrong = 0
        for (a, b) in zip(r.before, r.after) {
            if a.y == 0 { checked += 1; wrong += b == a ? 0 : 1 } else if a.x == a.y { wrong += b.x == b.y && b.y == b.z ? 0 : 1 }
        }
        #expect(checked > 1000 && wrong == 0)
    }

    @Test func nearThingsDoNotRunIntoTheSky() throws {
        guard let r = try blurred(ride(12, turning: 0.5), near: true) else { return }
        #expect(zip(r.before, r.after).allSatisfy { a, b in a.z != 220 || b.x == 120 || b == a })
        // In a bend the edge of the near thing itself is smeared.
        #expect(zip(r.before, r.after).contains { a, b in a.y == 255 && b != a })
    }
#endif
}
