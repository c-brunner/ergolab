// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Metal
import RealityKit
import ErgoLabKit

/// What a running measurement (`PlaygroundScene.measureLoad`) changes and collects in the frames of the scene.
struct LoadProbe {
    /// Passes of the picture effects that are left out now.
    var off: Set<RenderFeature> = []
    /// How long the frames took (s).
    var frames: [Double] = []
}

/// Work without a purpose for the graphics chip. With little to do the chip lowers its clock, and a frame takes as long with a thing as without it; kept busy it
/// runs at full speed, and the difference of two times is the work.
final class Ballast: @unchecked Sendable {          // (used on the render thread only)
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    vertex float4 ballastCorner(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }
    fragment float4 ballastWork(float4 p [[position]], constant int &turns [[buffer(0)]]) {
        float x = p.x;
        for (int i = 0; i < turns; i++) { x = sin(x * 1.1 + p.y) + cos(x); }
        return float4(x);
    }
    """
    private var pipeline: (any MTLRenderPipelineState)?, texture: (any MTLTexture)?

    func draw(_ turns: Int, _ buffer: any MTLCommandBuffer, _ device: any MTLDevice) {
        guard turns > 0 else { return }
        if pipeline == nil {
            guard let library = try? device.makeLibrary(source: Self.source, options: nil) else { return }
            let descriptor = MTLRenderPipelineDescriptor(), size = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1024, height: 1024, mipmapped: false)
            descriptor.vertexFunction = library.makeFunction(name: "ballastCorner")
            descriptor.fragmentFunction = library.makeFunction(name: "ballastWork")
            descriptor.colorAttachments[0].pixelFormat = .rgba16Float
            size.usage = .renderTarget
            size.storageMode = .private
            pipeline = try? device.makeRenderPipelineState(descriptor: descriptor)
            texture = device.makeTexture(descriptor: size)
        }
        guard let pipeline, let texture else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        var turns = Int32(clamping: turns)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&turns, length: 4, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}

extension PlaygroundScene {
    /// Starts the measurement, or stops the one that runs. The ride stands still meanwhile, so that every turn sees the same picture.
    func toggleMeasure() {
        if let measuring { return measuring.cancel() }
        guard model.pictureEffects, isDrawing, model.courseMeters > 0 else { return }
        let wasPlaying = model.isPlaying
        model.isPlaying = false
        probe = LoadProbe()
        model.measureProgress = 0
        measuring = Task {
            model.loadReport = await measureLoad()
            picture.ballast = 0
            probe = nil
            landMirror?.pace = .normal
            model.isPlaying = wasPlaying
            model.measureProgress = nil
            measuring = nil
        }
    }

    private enum Stop: Error { case user, hot, noFrames, changed }

    /// What the parts of the picture cost the graphics chip here: each is left out in turns while `Ballast` keeps the chip busy. Then the land in the water, which
    /// a renderer of its own draws: what it does to the frames.
    private func measureLoad() async -> String {
        let settings = model.settings, title = model.courseTitle
        var lines: [String] = [], done = 0, noise = 0.0
        func pause(_ seconds: Double) async throws {
            try? await Task.sleep(for: .seconds(seconds))
            if Task.isCancelled { throw Stop.user }
            if model.settings != settings || model.courseTitle != title || !model.pictureEffects { throw Stop.changed }
            if PlaygroundDevice.thermalRank(PlaygroundDevice.thermalName(ProcessInfo.processInfo.thermalState)) > 1 { throw Stop.hot }
        }
        /// Milliseconds of a frame on the graphics chip. (The first moments still belong to the picture before.)
        func frame() async throws -> Double {
            try await pause(0.3)
            _ = picture.takeGraphicsTimes()
            try await pause(0.7)
            let times = picture.takeGraphicsTimes()
            guard times.frames > 3 else { throw Stop.noFrames }
            return times.sum / Double(times.frames) * 1000
        }
        do {
            // (What is still being built would fall into one of two turns.)
            for _ in 0..<40 where isBuilding { try await pause(0.5) }
            landMirror?.pace = .held
            let goal = 24.0
            var work = 50, now = 0.0
            for _ in 0..<16 {
                picture.ballast = work
                now = try await frame()
                guard let more = LoadComparison.moreWork(work, frame: now, goal: goal) else { break }
                work = more
            }
            guard now >= goal * 0.8 else { return "The graphics chip did not get busy enough (\(String(format: "%.1f", now)) ms)" }

            var cases: [(name: String, off: () -> Void, on: () -> Void)] = [("Nothing (the noise)", {}, {})]
            func passes(_ name: String, _ features: Set<RenderFeature>) {
                guard !features.isDisjoint(with: model.picture) else { return }
                cases.append((name, { self.probe?.off = features }, { self.probe?.off = [] }))
            }
            func things(_ name: String, _ entities: [Entity]) {
                let shown = entities.filter(\.isEnabled)
                guard !shown.isEmpty else { return }
                cases.append((name, { shown.forEach { $0.isEnabled = false } }, { shown.forEach { $0.isEnabled = true } }))
            }
            passes("Contact shadows", [.contact])
            passes("Sun rays", [.rays])
            passes("Motion blur", [.blur])
            if let shadow = sun.shadow { cases.append(("Shadows of the sun", { self.sun.shadow = nil }, { self.sun.shadow = shadow })) }
            things("Ground", [terrainRoot])
            things("Water", waterSurfaces)
            things("Plants, houses, road, things", [sceneryRoot])
            things("All of the land", [terrainRoot, sceneryRoot])
            let rounds = 3, steps = Double(cases.count * rounds + 8)
            for one in cases {
                var result = LoadComparison(one.name)
                for _ in 0..<rounds {
                    let with = try await frame()
                    one.off()
                    defer { one.on() }
                    result.add(with: with, without: try await frame())
                    done += 1
                    model.measureProgress = Double(done) / steps
                }
                if one.name == cases[0].name { noise = result.noise }
                lines.append(one.name == cases[0].name ? String(format: "%@: up to %.2f ms", one.name, result.noise) : result.line(noise: noise))
            }

            // Without the extra work: what counts here is whether the frames come in time.
            picture.ballast = 0
            if let mirror = landMirror, mirror.seesLake {
                var sums = [(frames: Int, seconds: Double, late: Int)](repeating: (0, 0, 0), count: 2)
                let before = mirror.total
                for turn in 0..<8 {
                    mirror.pace = turn % 2 == 0 ? .riding : .held
                    try await pause(0.4)
                    probe?.frames = []
                    try await pause(2.5)
                    let frames = probe?.frames ?? [], k = turn % 2
                    guard frames.count > 5 else { throw Stop.noFrames }
                    sums[k] = (sums[k].frames + frames.count, sums[k].seconds + frames.reduce(0, +), sums[k].late + frames.count { $0 > 0.025 })
                    done += 1
                    model.measureProgress = Double(done) / steps
                }
                let pictures = mirror.total.pictures - before.pictures, main = mirror.total.milliseconds - before.milliseconds
                func text(_ s: (frames: Int, seconds: Double, late: Int)) -> String { String(format: "%.1f FPS, %d late frames", Double(s.frames) / s.seconds, s.late) }
                lines.append("Land in the water, 10 s each: with it \(text(sums[0])); without it \(text(sums[1])); \(String(format: "%.1f", main / Double(max(pictures, 1)))) ms of the main thread for each of \(pictures) pictures")
            } else { lines.append("Land in the water: no lake in sight here") }
            lines.insert("Graphics chip kept busy (\(String(format: "%.0f", now)) ms a frame), ms a frame that a part costs" + (ProcessInfo.processInfo.isLowPowerModeEnabled ? ", in Low Power Mode" : ""), at: 0)
        } catch {
            let why = switch error as? Stop { case .hot: "the device is too warm"; case .noFrames: "no frames were drawn"; case .changed: "something was changed"; default: "stopped" }
            lines.append("Not finished: \(why)")
        }
        return lines.map { "  " + $0 }.joined(separator: "\n") + String(format: "\n  at km %.2f, thermal %@", distanceNow / 1000, PlaygroundDevice.thermalName(ProcessInfo.processInfo.thermalState))
    }
}
