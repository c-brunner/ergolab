// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Metal
import RealityKit
import Synchronization
import ErgoLabKit

/// What the scene tells the picture effects every frame (the effect runs on the render thread).
final class PictureState: Sendable {
    private let values = Mutex(PictureShader.Params())
    private let failure = Mutex<String?>(nil)

    var params: PictureShader.Params {
        get { values.withLock { $0 } }
        set { values.withLock { $0 = newValue } }
    }

    private let graphics = Mutex<(sum: Double, frames: Int, average: Double)>((0, 0, 0))

    /// Milliseconds the graphics chip works on a frame (mean of the last 120), for the report; 0 = not known yet. Only the effects can measure it.
    var graphicsTime: Double { graphics.withLock { $0.average } }

    func addGraphicsTime(_ seconds: Double) {
        graphics.withLock {
            $0.sum += seconds
            $0.frames += 1
            if $0.frames == 120 { $0 = (0, 0, $0.sum / 120 * 1000) }
        }
    }

    /// Why the effects do not run (for the report).
    var problem: String? {
        get { failure.withLock { $0 } }
        set { failure.withLock { $0 = newValue } }
    }
}

/// Runs the passes of `PictureShader` on the finished picture: contact shadows (half size), sun rays (quarter size), and both put together with the
/// picture. If anything of it cannot be made, the picture is passed on as it is.
struct PictureEffect: PostProcessEffect {
    private struct Pipelines: @unchecked Sendable {          // (made once, not changed afterwards)
        let contact, rays, finish: any MTLRenderPipelineState
    }

    private struct Targets: @unchecked Sendable { let contact, rays: any MTLTexture }

    let state: PictureState
    private var pipelines: Pipelines?
    private var targets: Targets?
    private var gaveUp = false

    init(state: PictureState) { self.state = state }

    nonisolated mutating func postProcess(context: borrowing PostProcessEffectContext<any MTLCommandBuffer>) {
        let source = context.sourceColorTexture, target = context.targetColorTexture, depth = context.sourceDepthTexture
        if pipelines == nil, !gaveUp {
            do { pipelines = try Self.make(device: context.device, format: target.pixelFormat) } catch {
                gaveUp = true
                state.problem = error.localizedDescription
            }
        }
        if targets?.contact.width != max(source.width / 2, 1) || targets?.contact.height != max(source.height / 2, 1) {
            targets = Self.targets(device: context.device, width: source.width, height: source.height)
        }
        guard let pipelines, let targets else {
            if let blit = context.commandBuffer.makeBlitCommandEncoder() {
                blit.copy(from: source, to: target)
                blit.endEncoding()
            }
            return
        }
        var params = state.params
        params.setProjection(context.projection)
        let buffer = context.commandBuffer
        buffer.addCompletedHandler { [state] in state.addGraphicsTime($0.gpuEndTime - $0.gpuStartTime) }
        func pass(_ pipeline: any MTLRenderPipelineState, into texture: any MTLTexture, _ textures: [any MTLTexture]) {
            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = texture
            descriptor.colorAttachments[0].loadAction = .dontCare
            descriptor.colorAttachments[0].storeAction = .store
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&params, length: MemoryLayout<PictureShader.Params>.stride, index: 0)
            for (index, texture) in textures.enumerated() { encoder.setFragmentTexture(texture, index: index) }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
        pass(pipelines.contact, into: targets.contact, [depth])
        pass(pipelines.rays, into: targets.rays, [depth, source])
        pass(pipelines.finish, into: target, [depth, source, targets.contact, targets.rays])
    }

    private static func make(device: any MTLDevice, format: MTLPixelFormat) throws -> Pipelines {
        let library = try device.makeLibrary(source: PictureShader.source, options: nil)
        func pipeline(_ name: String, _ format: MTLPixelFormat) throws -> any MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "pictureCorner")
            descriptor.fragmentFunction = library.makeFunction(name: name)
            descriptor.colorAttachments[0].pixelFormat = format
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        return Pipelines(contact: try pipeline("pictureContact", .r8Unorm), rays: try pipeline("pictureRays", .r8Unorm), finish: try pipeline("pictureFinish", format))
    }

    private static func targets(device: any MTLDevice, width: Int, height: Int) -> Targets? {
        func texture(_ share: Int) -> (any MTLTexture)? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: max(width / share, 1), height: max(height / share, 1), mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            return device.makeTexture(descriptor: descriptor)
        }
        guard let contact = texture(2), let rays = texture(4) else { return nil }
        return Targets(contact: contact, rays: rays)
    }
}
