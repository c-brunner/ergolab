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

    /// Milliseconds the graphics chip takes for a frame (mean of the last 120), for the report; 0 = not known yet. Only the effects can measure it. It says little about
    /// the work: the chip lowers its clock until a frame just fits. To compare two pictures it has to be kept busy (`Plans/engine-review.md`).
    var graphicsTime: Double { graphics.withLock { $0.average } }

    func addGraphicsTime(_ seconds: Double) {
        measured.withLock { $0 = ($0.sum + seconds, $0.frames + 1) }
        graphics.withLock {
            $0.sum += seconds
            $0.frames += 1
            if $0.frames == 120 { $0 = (0, 0, $0.sum / 120 * 1000) }
        }
    }

    private let measured = Mutex<(sum: Double, frames: Int)>((0, 0)), work = Mutex(0)
    /// Seconds on the graphics chip and frames since the last call (`PlaygroundScene.measureLoad`).
    func takeGraphicsTimes() -> (sum: Double, frames: Int) { measured.withLock { times in defer { times = (0, 0) }; return times } }
    /// Extra work for the chip while it is measured (`Ballast`), 0 otherwise.
    var ballast: Int {
        get { work.withLock { $0 } }
        set { work.withLock { $0 = newValue } }
    }

    /// Why the effects do not run (for the report).
    var problem: String? {
        get { failure.withLock { $0 } }
        set { failure.withLock { $0 = newValue } }
    }
}

/// Runs the passes of `PictureShader` on the finished picture: the distances and with them the contact shadows (half size), sun rays (quarter size), both put on the picture, then the blur. The last
/// of them grades the colours too. The passes are compiled on another thread, each by itself: until they are there, and where one cannot be made, the picture goes on without them.
struct PictureEffect: PostProcessEffect {
    private struct Targets: @unchecked Sendable { let distances, contact, rays, raysSoft: any MTLTexture, whole: any MTLTexture }

    let state: PictureState
    private let kitchen = Kitchen(), ballast = Ballast()
    private var targets: Targets?

    init(state: PictureState) { self.state = state }

    nonisolated mutating func postProcess(context: borrowing PostProcessEffectContext<any MTLCommandBuffer>) {
        let source = context.sourceColorTexture, target = context.targetColorTexture, depth = context.sourceDepthTexture
        kitchen.start(device: context.device, format: target.pixelFormat, state: state)
        let pipelines = kitchen.pipelines, features = state.features
        let grades = features.contains(.grading), isBlurred = features.contains(.blur) && MotionBlur.isBuilt && state.params.blur.x > 0
        // (A pass that is not there yet does without the colours.)
        guard let finish = pipelines[.finish] else { return Self.copy(source, to: target, context.commandBuffer) }
        if targets?.whole.width != target.width || targets?.whole.height != target.height {
            targets = Self.targets(device: context.device, width: target.width, height: target.height, format: target.pixelFormat)
        }
        guard let targets else { return Self.copy(source, to: target, context.commandBuffer) }
        var params = state.params
        params.setProjection(context.projection)
        let buffer = context.commandBuffer
        buffer.addCompletedHandler { [state] in state.addGraphicsTime($0.gpuEndTime - $0.gpuStartTime) }
        ballast.draw(state.ballast, buffer, context.device)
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
        let hasRays = features.contains(.rays) && params.sun.w > 0, distances = features.contains(.contact) || hasRays ? pipelines[.distances] : nil
        if let distances { pass(distances, into: targets.distances, [depth]) }
        if features.contains(.contact), distances != nil, let contact = pipelines[.contact] {
            pass(contact, into: targets.contact, [depth, targets.distances])
        } else { params.contact.x = 0 }
        if hasRays, distances != nil, let rays = pipelines[.rays], let soft = pipelines[.raysSoft] {
            pass(rays, into: targets.rays, [depth, targets.distances])
            pass(soft, into: targets.raysSoft, [targets.rays])
        } else { params.rays.x = 0 }
        // The last pass of all draws into the picture itself.
        let blur = isBlurred ? (grades ? pipelines[.blurGraded] : nil) ?? pipelines[.blur] : nil
        let first = blur == nil && grades ? pipelines[.finishGraded] ?? finish : finish
        pass(first, into: blur == nil ? target : targets.whole, [depth, source, targets.contact, targets.raysSoft, targets.distances])
        if let blur { pass(blur, into: target, [depth, targets.whole]) }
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

        /// What a pass draws into; `nil` = the picture.
        private static func format(of pass: PictureShader.Pass) -> MTLPixelFormat? {
            switch pass {
            case .distances: .r16Unorm
            case .contact: .rg8Unorm
            case .rays, .raysSoft: .rgba16Float
            case .finish, .finishGraded, .blur, .blurGraded: nil
            }
        }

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
                        descriptor.colorAttachments[0].pixelFormat = Self.format(of: pass) ?? format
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
        guard let distances = texture(2, .r16Unorm), let contact = texture(2, .rg8Unorm), let rays = texture(4, .rgba16Float), let raysSoft = texture(4, .rgba16Float), let whole = texture(1, format) else { return nil }
        return Targets(distances: distances, contact: contact, rays: rays, raysSoft: raysSoft, whole: whole)
    }
}
