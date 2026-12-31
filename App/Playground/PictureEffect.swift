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

    private let running = Mutex<Set<RenderFeature>>([])
    /// Which of the passes run.
    var features: Set<RenderFeature> {
        get { running.withLock { $0 } }
        set { running.withLock { $0 = newValue } }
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

/// Runs the passes of `PictureShader` on the finished picture: contact shadows (half size), sun rays (quarter size), both put on the picture, then the blur and the
/// colours. The passes are compiled on another thread, each by itself: until they are there, and where one cannot be made, the picture goes on without them.
struct PictureEffect: PostProcessEffect {
    private struct Targets: @unchecked Sendable { let contact, rays, raysSoft: any MTLTexture, whole: [any MTLTexture] }

    let state: PictureState
    private let kitchen = Kitchen()
    private var targets: Targets?

    init(state: PictureState) { self.state = state }

    nonisolated mutating func postProcess(context: borrowing PostProcessEffectContext<any MTLCommandBuffer>) {
        let source = context.sourceColorTexture, target = context.targetColorTexture, depth = context.sourceDepthTexture
        kitchen.start(device: context.device, format: target.pixelFormat, state: state)
        let pipelines = kitchen.pipelines, features = state.features
        guard let finish = pipelines[.finish] else { return Self.copy(source, to: target, context.commandBuffer) }
        if targets?.whole.first?.width != target.width || targets?.whole.first?.height != target.height {
            targets = Self.targets(device: context.device, width: target.width, height: target.height, format: target.pixelFormat)
        }
        guard let targets else { return Self.copy(source, to: target, context.commandBuffer) }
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
        if features.contains(.contact), let contact = pipelines[.contact] { pass(contact, into: targets.contact, [depth]) } else { params.contact.x = 0 }
        if features.contains(.rays), params.sun.w > 0, let rays = pipelines[.rays], let soft = pipelines[.raysSoft] {
            pass(rays, into: targets.rays, [depth])
            pass(soft, into: targets.raysSoft, [targets.rays])
        } else { params.rays.x = 0 }
        // The last pass of all draws into the picture itself.
        var after: [(any MTLRenderPipelineState, needsDepth: Bool)] = []
        if features.contains(.blur), MotionBlur.isBuilt, params.blur.x > 0, let blur = pipelines[.blur] { after.append((blur, true)) }
        if features.contains(.grading), let grade = pipelines[.grade] { after.append((grade, false)) }
        var picture = after.isEmpty ? target : targets.whole[0]
        pass(finish, into: picture, [depth, source, targets.contact, targets.raysSoft])
        for (n, one) in after.enumerated() {
            let next = n == after.count - 1 ? target : targets.whole[(n + 1) % 2]
            pass(one.0, into: next, one.needsDepth ? [depth, picture] : [picture])
            picture = next
        }
    }

    private static func copy(_ source: any MTLTexture, to target: any MTLTexture, _ buffer: any MTLCommandBuffer) {
        guard let blit = buffer.makeBlitCommandEncoder() else { return }
        blit.copy(from: source, to: target)
        blit.endEncoding()
    }

    /// Makes the pipelines once, on another thread.
    private final class Kitchen: Sendable {
        private struct Made: @unchecked Sendable { var isStarted = false, pipelines: [PictureShader.Pass: any MTLRenderPipelineState] = [:] }
        private let made = Mutex(Made())

        var pipelines: [PictureShader.Pass: any MTLRenderPipelineState] { made.withLock { Made(pipelines: $0.pipelines) }.pipelines }

        func start(device: any MTLDevice, format: MTLPixelFormat, state: PictureState) {
            guard made.withLock({ let isNew = !$0.isStarted; $0.isStarted = true; return isNew }) else { return }
            Task.detached(priority: .userInitiated) { [self] in
                for pass in PictureShader.Pass.allCases {
                    do {
                        let library = try await device.makeLibrary(source: PictureShader.source(of: pass), options: nil)
                        let descriptor = MTLRenderPipelineDescriptor()
                        descriptor.vertexFunction = library.makeFunction(name: "pictureCorner")
                        descriptor.fragmentFunction = library.makeFunction(name: pass.rawValue)
                        descriptor.colorAttachments[0].pixelFormat = pass == .contact ? .rgba8Unorm : pass == .rays || pass == .raysSoft ? .rgba16Float : format
                        let one = Made(pipelines: [pass: try await device.makeRenderPipelineState(descriptor: descriptor)])
                        made.withLock { $0.pipelines.merge(one.pipelines) { $1 } }
                    } catch { state.problem = "\(pass.rawValue): \(error.localizedDescription)" }
                }
            }
        }
    }

    private static func targets(device: any MTLDevice, width: Int, height: Int, format: MTLPixelFormat) -> Targets? {
        func texture(_ share: Int, _ format: MTLPixelFormat) -> (any MTLTexture)? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(width / share, 1), height: max(height / share, 1), mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            return device.makeTexture(descriptor: descriptor)
        }
        guard let contact = texture(2, .rgba8Unorm), let rays = texture(4, .rgba16Float), let raysSoft = texture(4, .rgba16Float), let first = texture(1, format), let second = texture(1, format) else { return nil }
        return Targets(contact: contact, rays: rays, raysSoft: raysSoft, whole: [first, second])
    }
}
