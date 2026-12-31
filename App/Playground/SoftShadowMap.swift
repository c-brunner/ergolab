// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Metal
import RealityKit
import Synchronization
import simd
import ErgoLabKit

/// The picture of `ShadowRules`: what stands still, seen from the sun. Draws it with Metal of its own into a texture that the materials read. That takes the graphics
/// chip a moment every few metres of the ride and nothing in the frames between.
@MainActor final class SoftShadowMap {
    private struct Thing: @unchecked Sendable { let points, corners: any MTLBuffer, pieces: [ShadowRules.Piece], isRigid: Bool }
    private struct Kept { weak var owner: Entity?; let thing: Thing }

    let texture: TextureResource
    private let target: LowLevelTexture
    private let device: any MTLDevice, queue: any MTLCommandQueue
    private var pipelines: (thing: any MTLRenderPipelineState, smaller: any MTLRenderPipelineState, nearest: any MTLDepthStencilState)?
    private var edges: (colour: any MTLTexture, depth: any MTLTexture)?
    private(set) var problem: String?
    private var kept: [ObjectIdentifier: Kept] = [:]
    private var serial = 0, frame: ShadowRules.Frame?
    private var drawnAt: SIMD3<Float>?, isStale = false, sinceDrawn = 0.0, sinceLooked = 0.0
    /// For the report: how often it was drawn, the time the graphics chip took for the last one (ms), triangles in it.
    private(set) var draws = 0, triangles = 0
    private let clock = GraphicsClock()
    var graphicsTime: Double { clock.time }

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        let descriptor = LowLevelTexture.Descriptor(textureType: .type2D, pixelFormat: .rgb10a2Unorm, width: ShadowRules.size, height: ShadowRules.size, depth: 1,
                                                    mipmapLevelCount: ShadowRules.levels, arrayLength: 1, textureUsage: [.shaderRead, .renderTarget, .pixelFormatView])
        guard let target = try? LowLevelTexture(descriptor: descriptor), let texture = try? TextureResource(from: target) else { return nil }
        (self.device, self.queue, self.target, self.texture) = (device, queue, target, texture)
        clear()
        Task { [weak self] in
            do {
                let library = try await device.makeLibrary(source: ShadowRules.source, options: nil)
                let one = MTLRenderPipelineDescriptor()
                one.vertexFunction = library.makeFunction(name: "shadowThing")
                one.fragmentFunction = library.makeFunction(name: "shadowMark")
                one.colorAttachments[0].pixelFormat = .rgb10a2Unorm
                one.depthAttachmentPixelFormat = .depth32Float
                one.rasterSampleCount = 4
                let thing = try await device.makeRenderPipelineState(descriptor: one)
                let two = MTLRenderPipelineDescriptor()
                two.vertexFunction = library.makeFunction(name: "shadowCorner")
                two.fragmentFunction = library.makeFunction(name: "shadowSmaller")
                two.colorAttachments[0].pixelFormat = .rgb10a2Unorm
                let smaller = try await device.makeRenderPipelineState(descriptor: two)
                let nearest = MTLDepthStencilDescriptor()
                nearest.depthCompareFunction = .less
                nearest.isDepthWriteEnabled = true
                guard let state = device.makeDepthStencilState(descriptor: nearest) else { return }
                self?.pipelines = (thing, smaller, state)
            } catch { self?.problem = String(describing: error) }
        }
    }

    /// Everything goes (the scene is built again), with another sun.
    func reset(sun: SIMD3<Float>) {
        serial += 1
        kept = [:]
        frame = .init(sun: sun)
        drawnAt = nil
        clear()
    }

    /// A thing that throws a shadow as long as its `owner` is in the scene (also while that is not shown). Its corners are copied on another thread.
    func add(_ mesh: MeshData, owner: Entity, isRigid: Bool) {
        let device = device, started = serial
        Task { [weak self, weak owner] in
            let made = await Task.detached(priority: .utility) { () -> Thing? in
                let (indices, pieces) = ShadowRules.pieces(mesh)
                guard !indices.isEmpty,
                      let points = device.makeBuffer(bytes: mesh.positions, length: mesh.positions.count * MemoryLayout<SIMD3<Float>>.stride, options: .storageModeShared),
                      let corners = device.makeBuffer(bytes: indices, length: indices.count * 4, options: .storageModeShared) else { return nil }
                return Thing(points: points, corners: corners, pieces: pieces, isRigid: isRigid)
            }.value
            guard let self, let owner, let made, started == self.serial else { return }
            self.kept[ObjectIdentifier(owner)] = Kept(owner: owner, thing: made)
            self.isStale = true
        }
    }

    /// Draws the picture again when the rider has gone on or something came or went (then at most twice a second).
    func update(rider: SIMD3<Float>, dt: Double) {
        sinceDrawn += dt
        guard let frame, let pipelines else { return }
        sinceLooked += dt
        if sinceLooked > 0.5 {
            sinceLooked = 0
            let count = kept.count
            kept = kept.filter { $0.value.owner?.parent != nil }
            if kept.count != count { isStale = true }
        }
        let moved = drawnAt.map { simd_distance($0, rider) } ?? .infinity
        guard moved > ShadowRules.step || (isStale && sinceDrawn > 0.5), let buffer = queue.makeCommandBuffer() else { return }
        draw(around: frame.place(rider), frame: frame, pipelines, buffer)
        buffer.addCompletedHandler { [clock] in clock.time = ($0.gpuEndTime - $0.gpuStartTime) * 1000 }
        buffer.commit()
        (drawnAt, isStale, sinceDrawn) = (rider, false, 0)
        draws += 1
    }

    /// Nothing anywhere.
    private func clear() {
        guard let buffer = queue.makeCommandBuffer() else { return }
        let whole = target.replace(using: buffer)
        for level in 0..<ShadowRules.levels { buffer.makeRenderCommandEncoder(descriptor: pass(whole, level: level))?.endEncoding() }
        buffer.commit()
    }

    private func pass(_ texture: any MTLTexture, level: Int) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].level = level
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.5, green: 0.5, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        return pass
    }

    private func draw(around centre: SIMD3<Float>, frame: ShadowRules.Frame, _ pipelines: (thing: any MTLRenderPipelineState, smaller: any MTLRenderPipelineState, nearest: any MTLDepthStencilState),
                      _ buffer: any MTLCommandBuffer) {
        if edges == nil {
            // (They live in the memory of the graphics chip only while it draws.)
            func many(_ format: MTLPixelFormat) -> (any MTLTexture)? {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: ShadowRules.size, height: ShadowRules.size, mipmapped: false)
                (descriptor.textureType, descriptor.sampleCount, descriptor.storageMode, descriptor.usage) = (.type2DMultisample, 4, .memoryless, .renderTarget)
                return device.makeTexture(descriptor: descriptor)
            }
            guard let colour = many(.rgb10a2Unorm), let depth = many(.depth32Float) else { return problem = "no memory" }
            edges = (colour, depth)
        }
        guard let edges else { return }
        let whole = target.replace(using: buffer), first = pass(edges.colour, level: 0)
        first.colorAttachments[0].storeAction = .multisampleResolve
        first.colorAttachments[0].resolveTexture = whole
        first.depthAttachment.texture = edges.depth
        first.depthAttachment.loadAction = .clear
        first.depthAttachment.clearDepth = 1
        first.depthAttachment.storeAction = .dontCare
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: first) else { return }
        encoder.setRenderPipelineState(pipelines.thing)
        encoder.setDepthStencilState(pipelines.nearest)
        encoder.setDepthClipMode(.clamp)
        triangles = 0
        for one in kept.values {
            let thing = one.thing
            var params = ShadowRules.Params(frame: frame, centre: centre, isRigid: thing.isRigid)
            encoder.setVertexBuffer(thing.points, offset: 0, index: 0)
            encoder.setVertexBytes(&params, length: MemoryLayout<ShadowRules.Params>.stride, index: 1)
            encoder.setFragmentBytes(&params, length: MemoryLayout<ShadowRules.Params>.stride, index: 1)
            for piece in thing.pieces {
                let box = frame.box(low: piece.low, high: piece.high)
                for n in ShadowRules.repeats(low: box.low, high: box.high, centre: centre) {
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: piece.indices.count, indexType: .uint32, indexBuffer: thing.corners, indexBufferOffset: piece.indices.lowerBound * 4,
                                                  instanceCount: 1, baseVertex: 0, baseInstance: n)
                    triangles += piece.indices.count / 3
                }
            }
        }
        encoder.endEncoding()
        for level in 1..<ShadowRules.levels {
            guard let larger = whole.makeTextureView(pixelFormat: .rgb10a2Unorm, textureType: .type2D, levels: level - 1..<level, slices: 0..<1),
                  let encoder = buffer.makeRenderCommandEncoder(descriptor: pass(whole, level: level)) else { return }
            encoder.setRenderPipelineState(pipelines.smaller)
            encoder.setFragmentTexture(larger, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
    }
}

/// The time of the last drawing, told by the graphics chip on a thread of its own.
private final class GraphicsClock: Sendable {
    private let value = Mutex(0.0)
    var time: Double {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}
