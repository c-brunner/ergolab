// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import AVFoundation
import ErgoLabKit

/// Plays the synthesised thunder of the Playground's thunderstorm (`Thunderstorm.thunder`). Follows the workout sound switch
/// (Me > Sounds), plays over the rider's music and never reports an error.
@MainActor
final class ThunderSound {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var rainPlayer: AVAudioPlayerNode?
    private var rainWanted = false
    /// Whether rain has been asked for and not stopped since.
    var isRainOn: Bool { rainWanted }
    private var releaseTask: Task<Void, Never>?
    /// The audio session is switched on away from the main thread, so the engine is ready a moment after the first sound is asked for.
    private var preparing: Task<Void, Never>?
    private var generation = 0

    private var isEnabled: Bool { UserDefaults.standard.object(forKey: RideSounds.enabledKey) as? Bool ?? true }

    /// Runs `work` when the engine is ready (at once if it is).
    private func whenReady(_ work: @escaping @MainActor () -> Void) {
        if engine != nil {
            work()
            return
        }
        if preparing == nil {
            let started = generation
            preparing = Task { [weak self] in
                let active = await AudioSessionControl.activate()
                self?.buildEngine(sessionActive: active, started: started)
            }
        }
        Task { [weak self] in
            await self?.preparing?.value
            if self?.engine != nil { work() }
        }
    }

    private func buildEngine(sessionActive: Bool, started: Int) {
        preparing = nil
        guard sessionActive, started == generation, engine == nil else { return }
        do {
            let format = AVAudioFormat(standardFormatWithSampleRate: ToneSynth.sampleRate, channels: 1)!
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            let rainPlayer = AVAudioPlayerNode()
            engine.attach(player)
            engine.attach(rainPlayer)
            try engine.connectNode(player, to: engine.mainMixerNode, format: format)
            try engine.connectNode(rainPlayer, to: engine.mainMixerNode, format: format)
            try engine.start()
            try player.playAudio()
            try rainPlayer.playAudio()
            self.engine = engine
            self.player = player
            self.rainPlayer = rainPlayer
        } catch {
            engine = nil
            player = nil
            rainPlayer = nil
        }
    }

    /// Plays one roll of thunder (mono samples at `ToneSynth.sampleRate`); a roll that is still going on is not cut off.
    func play(_ samples: [Float]) {
        guard isEnabled, !samples.isEmpty else { return }
        whenReady { [self] in
            guard let player, let format = AVAudioFormat(standardFormatWithSampleRate: ToneSynth.sampleRate, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            player.scheduleBuffer(buffer, at: nil, options: [])
            releaseLater(after: Double(samples.count) / ToneSynth.sampleRate + 1)
        }
    }

    /// Starts (or stops) the steady sound of rain, played as a loop until `setRain(false)` or `stop()`.
    func setRain(_ on: Bool) {
        rainWanted = on
        guard on else {
            rainPlayer?.stop()
            return
        }
        guard isEnabled else { return }
        whenReady { [self] in
            // The rain may have been switched off while the audio was getting ready.
            guard rainWanted, let rainPlayer, let format = AVAudioFormat(standardFormatWithSampleRate: ToneSynth.sampleRate, channels: 1) else { return }
            let samples = RainSound.loop()
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            rainPlayer.stop()
            rainPlayer.scheduleBuffer(buffer, at: nil, options: .loops)
            try? rainPlayer.playAudio()
        }
    }

    /// Lets go of the audio when nothing has been played for a while.
    private func releaseLater(after seconds: Double) {
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds + 20))
            guard !Task.isCancelled, let self, !self.rainWanted else { return }
            self.stop()
        }
    }

    func stop() {
        releaseTask?.cancel()
        generation += 1
        rainWanted = false
        player?.stop()
        rainPlayer?.stop()
        engine?.stop()
        rainPlayer = nil
        player = nil
        engine = nil
        AudioSessionControl.deactivate()
    }
}
