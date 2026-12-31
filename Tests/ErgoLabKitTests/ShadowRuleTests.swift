// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
import simd
#if canImport(Metal)
import Metal
#endif
@testable import ErgoLabKit

@Suite struct ShadowRuleTests {
    private func environment(hour: Double, _ weather: WeatherChoice = .clear) -> LiveEnvironment {
        LiveEnvironment(setting: .summer, time: .custom, customHour: hour, latitude: 47, weather: weather)
    }

    @Test func frameIsSquareAndKeepsPlacesOnARayTogether() {
        for hour in [6.5, 9, 12, 17, 19.5] {
            let sun = environment(hour: hour).sunDirection, frame = ShadowRules.Frame(sun: sun)
            for (a, b) in [(frame.across, frame.along), (frame.across, frame.sun), (frame.along, frame.sun)] { #expect(abs(simd_dot(a, b)) < 1e-4) }
            #expect(abs(simd_length(frame.across) - 1) < 1e-4 && abs(simd_length(frame.along) - 1) < 1e-4)
            // What throws a shadow and where it falls have the same place in the picture; the thing is nearer to the sun.
            let foot = SIMD3<Float>(120, 640, -80), crown = foot + frame.sun * 25, a = frame.place(foot), b = frame.place(crown)
            #expect(abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01 && abs(b.z - a.z - 25) < 0.01)
        }
        #expect(ShadowRules.Frame(sun: SIMD3(0, 1, 0)).across.x.isFinite)
    }

    @Test func boxHoldsAllCorners() {
        let frame = ShadowRules.Frame(sun: environment(hour: 16).sunDirection), low = SIMD3<Float>(3, 5, -20), high = SIMD3<Float>(40, 30, 7), box = frame.box(low: low, high: high)
        for n in 0..<8 {
            let p = frame.place(SIMD3(n & 1 == 0 ? low.x : high.x, n & 2 == 0 ? low.y : high.y, n & 4 == 0 ? low.z : high.z))
            #expect(all(p .>= box.low - 0.001) && all(p .<= box.high + 0.001))
        }
    }

    @Test func thingsAreDrawnInTheRepeatsTheyTouch() {
        let half = SIMD3<Float>(repeating: 5), middle = ShadowRules.span / 2
        func count(_ p: SIMD3<Float>, around centre: SIMD3<Float>) -> Int { ShadowRules.repeats(low: p - half, high: p + half, centre: centre).count }
        // In the middle of a repeat: one; across its border: two; at its corner: four; out of reach: none.
        let centre = SIMD3<Float>(repeating: middle)
        #expect(count(centre, around: centre) == 1)
        #expect(count(SIMD3(0, 60, 0), around: SIMD3(0, 60, 0)) == 2)
        #expect(count(.zero, around: .zero) == 4)
        #expect(count(SIMD3(500, 0, 0), around: .zero) == 0)
        #expect(count(SIMD3(0, 0, 400), around: .zero) == 0)
        // Far from the start of the course as well.
        #expect(count(SIMD3(80_000, -60_000, 0), around: SIMD3(80_000, -60_000, 0)) >= 1)
    }

    @Test func meshIsCutIntoPiecesThatHoldAllButTheSmallest() {
        var mesh = MeshData()
        for n in 0..<40 {
            let p = SIMD3<Float>(Float(n) * 17 - 300, 5, Float(n % 3) * 90), size: Float = n % 4 == 0 ? 0.1 : 3
            mesh.positions += [p, p + SIMD3(size, 0, 0), p + SIMD3(0, size, 0)]
            mesh.indices += [UInt32(n * 3), UInt32(n * 3 + 1), UInt32(n * 3 + 2)]
        }
        let (indices, pieces) = ShadowRules.pieces(mesh)
        #expect(indices.count == 30 * 3 && pieces.reduce(0) { $0 + $1.indices.count } == indices.count)
        for piece in pieces {
            for i in indices[piece.indices] { let p = mesh.positions[Int(i)]; #expect(all(p .>= piece.low) && all(p .<= piece.high)) }
            #expect(piece.high.x - piece.low.x < ShadowRules.square + 4)
        }
        #expect(ShadowRules.pieces(MeshData()).pieces.isEmpty)
    }

    @Test func reachFitsThePicture() {
        // Shadows are gone before the picture ends, also when it is about to be drawn again and the eye is behind the rider.
        #expect(ShadowRules.fadeEnd + ShadowRules.step + 8 <= ShadowRules.span / 2)
        #expect(ShadowRules.fadeStart > ShadowRules.nearReach)
        #expect(ShadowRules.size >> (ShadowRules.levels - 1) >= 16)
    }

    @Test func thinCloudMakesThemWeakerAndSofter() {
        let clear = environment(hour: 13), thin = environment(hour: 13, .partlyCloudy)
        #expect(ShadowRules.spread(sky: thin.sky) >= ShadowRules.spread(sky: clear.sky))
        #expect(SunLight.shadowShare(environment: thin) <= SunLight.shadowShare(environment: clear))
        for weather in [WeatherChoice.foggy, .overcast, .rain] { #expect(SunLight.shadowShare(environment: environment(hour: 13, weather)) == 0) }
        #expect(SunLight.shadowShare(environment: environment(hour: 23)) == 0)
    }

    @Test func graphsHaveTheShadowsOnlyWhenAsked() {
        let plain = [GroundGraph.usda(lit: true), RoadGraph.usda(lit: true), PlantGraph.usda(lit: true), GrassGraph.usda(lit: true)]
        let soft = [GroundGraph.usda(lit: true, soft: true), RoadGraph.usda(lit: true, soft: true), RoadGraph.usda(lit: true, ragged: true, soft: true), PlantGraph.usda(lit: true, soft: true),
                    GrassGraph.usda(lit: true, soft: true), SunlitGraph.usda()]
        for text in plain { #expect(!text.contains("softMap")) }
        for text in soft {
            for input in ShadowRules.Input.allCases { #expect(text.contains("inputs:\(input.rawValue) ") || text.contains("inputs:\(input.rawValue)\n")) }
            // Every connection leads to a node or an input that exists.
            let ends = text.matches(of: /connect = <([^>]+)>/).map { String($0.1) }
            for end in Set(ends) {
                let name = end.split(separator: "/").last!.split(separator: ".")
                if name[1].hasPrefix("inputs") { #expect(text.contains(" \(name[1])"), "\(end)") } else { #expect(text.contains("def Shader \"\(name[0])\""), "\(end)") }
            }
        }
        #expect(RoadGraph.usda(lit: true, ragged: true, soft: true).contains("opacityThreshold"))
        // Under the light of the sky a plant in a shadow keeps that light; ground and grass have it in their glow.
        #expect(PlantGraph.usda(lit: true, soft: true).contains("inputs:softDepth>"))
        #expect(!GrassGraph.usda(lit: true, soft: true).contains("inputs:softDepth>"))
    }

    @Test func groundInTheShadeOfAMountainIsMarked() {
        // A wall across a plane, the sun behind it: its shade is in the picture of the ground, and the mask says that no light is left to take.
        let env = environment(hour: 18), size = 64, az = env.sunAzimuth * .pi / 180
        let heights = (0..<size * size).map { n -> Float in
            let east = Double(n % size) - 32, north = 32 - Double(n / size), towards = east * sin(az) + north * cos(az)
            return towards > 8 && towards < 14 ? 80 : 0
        }
        var mask: [UInt8]? = []
        _ = GroundBaker.bake(heights: heights, size: size, settings: GroundBakeSettings(environment: env, metersPerPixel: 10, noiseOriginX: 0, noiseOriginY: 0, noiseStep: 10, haze: 0), mask: &mask)
        func sunny(_ towards: Double) -> UInt8 { let x = Int(32 + towards * sin(az)), y = Int(32 - towards * cos(az)); return mask?[(y * size + x) * 4 + 3] ?? 0 }
        #expect(sunny(4) < 90)
        #expect(sunny(20) > 240)
    }

    #if canImport(Metal)
    /// Draws a board over the ground and reads the picture where its shadow falls.
    @Test func pictureHoldsWhatIsThereAndHowFar() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory, let queue = device.makeCommandQueue() else { return }
        let library = try device.makeLibrary(source: ShadowRules.source, options: nil), size = 256
        #expect(["shadowThing", "shadowMark", "shadowCorner", "shadowSmaller"].allSatisfy { library.makeFunction(name: $0) != nil })
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "shadowThing")
        descriptor.fragmentFunction = library.makeFunction(name: "shadowMark")
        descriptor.colorAttachments[0].pixelFormat = .rgba32Float
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: size, height: size, mipmapped: false)
        (shape.usage, shape.storageMode) = ([.renderTarget, .shaderRead], .shared)
        let target = try #require(device.makeTexture(descriptor: shape))
        let frame = ShadowRules.Frame(sun: environment(hour: 15).sunDirection), ground = SIMD3<Float>(900, 700, -1300), board = ground + frame.sun * 20
        let corners = [SIMD2<Float>(-10, -10), SIMD2(10, -10), SIMD2(-10, 10), SIMD2(10, -10), SIMD2(10, 10), SIMD2(-10, 10)].map { board + frame.across * $0.x + frame.along * $0.y }
        var params = ShadowRules.Params(frame: frame, centre: frame.place(ground), isRigid: true)
        #expect(MemoryLayout<ShadowRules.Params>.stride == 64)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.5, green: 0.5, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        let buffer = try #require(queue.makeCommandBuffer()), encoder = try #require(buffer.makeRenderCommandEncoder(descriptor: pass))
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(corners, length: corners.count * 16, index: 0)
        encoder.setVertexBytes(&params, length: 64, index: 1)
        encoder.setFragmentBytes(&params, length: 64, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: 4)
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        func look(_ p: SIMD3<Float>) -> SIMD4<Float> {
            let place = frame.place(p) / ShadowRules.span
            var pixel = SIMD4<Float>.zero
            target.getBytes(&pixel, bytesPerRow: size * 16, from: MTLRegionMake2D(Int((place.x - floor(place.x)) * Float(size)), Int((place.y - floor(place.y)) * Float(size)), 1, 1), mipmapLevel: 0)
            return pixel
        }
        let here = look(ground), turns = frame.place(ground).z / ShadowRules.turn, angle = (turns - floor(turns)) * 2 * .pi
        #expect(here.z == 1 && here.w == 1)
        var gap = atan2(here.y * 2 - 1, here.x * 2 - 1) - angle
        if gap < -.pi { gap += 2 * .pi }
        #expect(abs(gap / (2 * .pi) * ShadowRules.turn - 20) < 0.2)
        #expect(look(ground + frame.across * 14).z == 0)
        #expect(look(ground + SIMD3(0, 60, 0)).z == 0)
    }
    #endif
}
