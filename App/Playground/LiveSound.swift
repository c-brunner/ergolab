// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import AVFoundation
import ErgoLabKit

/// All sound of the live view, synthesised in the Kit: thunder (`Thunderstorm.thunder`), rain (`RainSound`) and the ride itself (`RideSound`:
/// tyres, footsteps, wind). One class owns the audio engine, because whoever lets go of the audio session silences everybody else. Follows the
/// workout sound switch (Me > Sounds), plays over the rider's music and never reports an error.
///
/// The scene says what is wanted (`setRain`, `ride`) and calls `update` every frame; that starts and stops the engine and moves the volumes.
@MainActor
final class LiveSound {
    /// A player that repeats one buffer, with a volume that glides and a pitch that follows the speed.
    @MainActor
    private final class Loop {
        let player = AVAudioPlayerNode()
        let pitch = AVAudioUnitVarispeed()
        var ground: GroundContact?
        var volume: Float = 0
        var target: Float = 0
        var isRunning = false

        func start(_ buffer: AVAudioPCMBuffer) {
            player.stop()
            player.volume = volume
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            isRunning = (try? player.playAudio()) != nil
        }

        /// Moves the volume to its target in about a third of a second; a silent loop is stopped.
        func glide(_ dt: Double) {
            volume += (target - volume) * Float(1 - exp(-dt / 0.12))
            if target == 0, volume < 0.002 {
                volume = 0
                if isRunning { player.stop(); isRunning = false }
            }
            player.volume = volume
        }
    }

    /// The nodes of a running engine.
    private struct Rig {
        let engine = AVAudioEngine()
        let thunder = AVAudioPlayerNode()
        let rain = Loop(), wind = Loop()
        /// Two loops for the tyres: a change of the ground fades from one to the other.
        let tyres = [Loop(), Loop()]
        /// One player for each foot, so that a step never cuts off the one before; a little to the left and to the right.
        let feet = [AVAudioPlayerNode(), AVAudioPlayerNode()]
        var loops: [Loop] { [rain, wind] + tyres }
    }

    private enum Clip: Hashable { case rain, wind, tyres(GroundContact), step(GroundContact, Int) }

    private static let format = AVAudioFormat(standardFormatWithSampleRate: ToneSynth.sampleRate, channels: 1)!
    private var rig: Rig?
    private var activeTyres = 0
    private var clips: [Clip: AVAudioPCMBuffer] = [:]
    private var clipsInWork: Set<Clip> = []
    /// The audio session is switched on away from the main thread, so the engine is ready a moment after the first sound is asked for.
    private var isPreparing = false
    private var retryAfter = Date.distantPast
    private var generation = 0

    private var wantsRain = false
    private var mix: RideSoundMix?
    /// Thunder that waits for the engine, and until when it is heard.
    private var waitingThunder: [Float]?
    private var thunderUntil = Date.distantPast
    private var lastWanted = Date.distantPast
    private(set) var stepsPlayed = 0

    private var isEnabled: Bool { UserDefaults.standard.object(forKey: RideSounds.enabledKey) as? Bool ?? true }

    /// For the report.
    var state: String { rig != nil ? "playing" : (isPreparing ? "starting" : (isEnabled ? "silent" : "switched off")) }

    // MARK: What is wanted

    /// Starts (or stops) the steady sound of rain, until `setRain(false)` or `stop()`.
    func setRain(_ on: Bool) { wantsRain = on }

    /// How the ride sounds now; `nil` while nothing moves.
    func ride(_ mix: RideSoundMix?) { self.mix = mix }

    /// Plays one roll of thunder (mono samples at `ToneSynth.sampleRate`); a roll that is still going on is not cut off.
    func play(_ samples: [Float]) {
        guard isEnabled, !samples.isEmpty else { return }
        thunderUntil = Date().addingTimeInterval(Double(samples.count) / ToneSynth.sampleRate + 1)
        waitingThunder = samples
    }

    /// One foot lands. A step whose sound is not made yet is left out.
    func step(_ foot: Footfall.Foot, count: Int, ground: GroundContact, volume: Float) {
        guard let rig, rig.engine.isRunning else { return }
        // (No two steps in a row alike, and no pattern that is easy to hear.)
        let variant = (count &* 5 &+ count / RideSound.stepVariants) % RideSound.stepVariants
        guard let clip = clip(.step(ground, abs(variant))) else { return }
        let player = rig.feet[foot == .left ? 0 : 1]
        player.volume = volume
        player.scheduleBuffer(clip, at: nil, options: .interrupts)
        stepsPlayed += 1
    }

    // MARK: Every frame

    func update(_ dt: Double) {
        let now = Date()
        let enabled = isEnabled
        if enabled, wantsRain || mix != nil || thunderUntil > now { lastWanted = now }
        // The engine stops by itself when the output changes (headphones) or a call comes in: it is built again.
        if let rig, !rig.engine.isRunning {
            tearDown()
            retryAfter = now.addingTimeInterval(1)
        }
        guard let rig else {
            if lastWanted == now, !isPreparing, now > retryAfter { prepare() }
            return
        }
        // The audio is let go when nothing has been heard for a while.
        if now.timeIntervalSince(lastWanted) > 20 || !enabled {
            tearDown()
            AudioSessionControl.deactivate()
            return
        }

        if let samples = waitingThunder {
            waitingThunder = nil
            if let buffer = Self.buffer(samples) { rig.thunder.scheduleBuffer(buffer, at: nil, options: []) }
        }
        run(rig.rain, .rain, wantsRain ? 1 : 0)
        run(rig.wind, .wind, mix?.wind ?? 0)
        // The tyres: the loop of a new ground takes over when it is ready.
        if let mix, mix.rolling > 0, rig.tyres[activeTyres].ground != mix.ground, clip(.tyres(mix.ground)) != nil {
            activeTyres = 1 - activeTyres
            let loop = rig.tyres[activeTyres]
            loop.player.stop()
            loop.isRunning = false
            loop.ground = mix.ground
        }
        for (index, loop) in rig.tyres.enumerated() {
            guard let ground = loop.ground else { continue }
            run(loop, .tyres(ground), index == activeTyres ? mix?.rolling ?? 0 : 0)
            if let mix { loop.pitch.rate = mix.rate }
        }
        for loop in rig.loops { loop.glide(dt) }
        // The steps of this ground, before the first one is needed.
        if let mix, mix.step > 0 { for variant in 0..<RideSound.stepVariants { _ = clip(.step(mix.ground, variant)) } }
    }

    private func run(_ loop: Loop, _ kind: Clip, _ volume: Float) {
        loop.target = volume
        guard volume > 0, !loop.isRunning, let clip = clip(kind) else { return }
        loop.start(clip)
    }

    /// The sound of a clip, or `nil` while it is being made (away from the main thread).
    private func clip(_ kind: Clip) -> AVAudioPCMBuffer? {
        if let buffer = clips[kind] { return buffer }
        guard clipsInWork.insert(kind).inserted else { return nil }
        Task.detached(priority: .utility) {
            let samples: [Float] = switch kind {
            case .rain: RainSound.loop()
            case .wind: RideSound.wind()
            case .tyres(let ground): RideSound.rolling(ground)
            case .step(let ground, let variant): RideSound.footstep(ground, variant: variant)
            }
            await self.keep(kind, samples)
        }
        return nil
    }

    private func keep(_ kind: Clip, _ samples: [Float]) {
        clipsInWork.remove(kind)
        clips[kind] = Self.buffer(samples)
    }

    private static func buffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        return buffer
    }

    // MARK: The engine

    private func prepare() {
        isPreparing = true
        let started = generation
        Task { [weak self] in
            let active = await AudioSessionControl.activate()
            guard let self else { return }
            self.isPreparing = false
            guard started == self.generation else {
                // `stop()` came in between, and its "off" may have been overtaken by our "on".
                if active, self.rig == nil { AudioSessionControl.deactivate() }
                return
            }
            if !active || !self.build() { self.retryAfter = Date().addingTimeInterval(5) }
        }
    }

    private func build() -> Bool {
        let rig = Rig()
        let engine = rig.engine, mixer = engine.mainMixerNode
        do {
            for player in [rig.thunder] + rig.feet {
                engine.attach(player)
                try engine.connectNode(player, to: mixer, format: Self.format)
            }
            for loop in rig.loops {
                engine.attach(loop.player)
                engine.attach(loop.pitch)
                try engine.connectNode(loop.player, to: loop.pitch, format: Self.format)
                try engine.connectNode(loop.pitch, to: mixer, format: Self.format)
            }
            rig.feet[0].pan = -0.2
            rig.feet[1].pan = 0.2
            try engine.start()
            for player in [rig.thunder] + rig.feet { try player.playAudio() }
            self.rig = rig
            return true
        } catch {
            engine.stop()
            return false
        }
    }

    private func tearDown() {
        guard let rig else { return }
        for player in [rig.thunder] + rig.feet + rig.loops.map(\.player) { player.stop() }
        rig.engine.stop()
        self.rig = nil
        activeTyres = 0
    }

    /// Silence at once, and the audio is let go (the live view was left).
    func stop() {
        generation += 1
        wantsRain = false
        mix = nil
        waitingThunder = nil
        thunderUntil = .distantPast
        guard rig != nil else { return }
        tearDown()
        AudioSessionControl.deactivate()
    }
}
