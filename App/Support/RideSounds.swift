// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import AVFoundation
import ErgoLabKit

/// The tones of a workout: a tick for each second of the count-in, a rising chord at "GO" and a chime when the workout
/// ends by itself. They are synthesised (`ToneSynth`), play over the rider's music (`mixWithOthers`) and can be switched
/// off in Me > Sounds. Failing to play never affects the workout.
@MainActor
final class RideSounds {
    static let shared = RideSounds()
    static let enabledKey = "rideSounds"

    enum Sound { case tick, go, finish }

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var buffers: [Sound: AVAudioPCMBuffer] = [:]
    private var shutdownTask: Task<Void, Never>?
    /// The audio session is switched on away from the main thread, so the engine is ready a moment after `prepare()`.
    private var preparing: Task<Void, Never>?

    private var isEnabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    /// Gets the audio ready (at the start of the count-in) so the first tick is not late.
    func prepare() {
        shutdownTask?.cancel()
        guard isEnabled, engine == nil, preparing == nil else { return }
        preparing = Task { [weak self] in
            let active = await AudioSessionControl.activate()
            self?.buildEngine(sessionActive: active)
        }
    }

    private func buildEngine(sessionActive: Bool) {
        preparing = nil
        guard sessionActive, engine == nil else { return }
        do {
            let format = AVAudioFormat(standardFormatWithSampleRate: ToneSynth.sampleRate, channels: 1)!
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)
            try engine.connectNode(player, to: engine.mainMixerNode, format: format)
            for (sound, notes) in [(Sound.tick, ToneSynth.tick), (.go, ToneSynth.go), (.finish, ToneSynth.finish)] {
                let samples = ToneSynth.samples(for: notes)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { continue }
                buffer.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
                buffers[sound] = buffer
            }
            try engine.start()
            try player.playAudio()
            self.engine = engine
            self.player = player
        } catch {
            engine = nil
            player = nil
        }
    }

    func play(_ sound: Sound) {
        guard isEnabled else { return }
        guard engine != nil else {
            prepare()
            // Plays as soon as the engine is ready (a tick is a fraction of a second late at worst).
            Task { [weak self] in
                await self?.preparing?.value
                self?.schedule(sound)
            }
            return
        }
        schedule(sound)
    }

    private func schedule(_ sound: Sound) {
        guard let player, let buffer = buffers[sound] else { return }
        player.scheduleBuffer(buffer, at: nil, options: .interrupts)
    }

    /// Lets go of the audio a few seconds later (so a closing chime is heard to the end).
    func shutdown(after seconds: Double = 3) {
        shutdownTask?.cancel()
        shutdownTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.player?.stop()
            self.engine?.stop()
            self.engine = nil
            self.player = nil
            self.buffers = [:]
            AudioSessionControl.deactivate()
        }
    }
}
