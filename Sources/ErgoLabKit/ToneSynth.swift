// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// The sounds of the ride screen, made from sine waves so the app needs no sound files. Pure maths (unit tested);
/// the app plays the samples (`RideSounds`).
public enum ToneSynth {
    public static let sampleRate = 44_100.0

    /// One note: a frequency (Hz) held for `seconds`, starting `offset` seconds into the sound.
    public struct Note: Equatable, Sendable {
        public var frequency: Double
        public var offset: Double
        public var seconds: Double
        public var volume: Double
        public init(_ frequency: Double, at offset: Double = 0, for seconds: Double, volume: Double = 1) {
            self.frequency = frequency; self.offset = offset; self.seconds = seconds; self.volume = volume
        }
    }

    /// A short, clean tick for each second of the count-in.
    public static let tick = [Note(880, for: 0.12, volume: 0.8)]
    /// The "GO" sound: a rising major chord, C5 E5 G5 and a long C6.
    public static let go = [Note(523.25, at: 0, for: 0.14), Note(659.25, at: 0.11, for: 0.14),
                            Note(783.99, at: 0.22, for: 0.14), Note(1046.5, at: 0.33, for: 0.5)]
    /// The end of the workout: a falling then rising chime, G5 E5 C5 and a high C6 with a lower C5 beneath.
    public static let finish = [Note(783.99, at: 0, for: 0.2), Note(659.25, at: 0.18, for: 0.2),
                                Note(523.25, at: 0.36, for: 0.2), Note(1046.5, at: 0.6, for: 0.7),
                                Note(523.25, at: 0.6, for: 0.7, volume: 0.6)]

    /// Mono samples in -1...1. Each note has a short attack and a smooth decay, so there are no clicks. Overlapping
    /// notes are added and the sound is scaled down only when it would exceed full scale.
    public static func samples(for notes: [Note], sampleRate: Double = sampleRate) -> [Float] {
        let length = Int(((notes.map { $0.offset + $0.seconds }.max() ?? 0) * sampleRate).rounded(.up))
        var out = [Double](repeating: 0, count: length)
        for note in notes {
            let start = Int(note.offset * sampleRate)
            let count = Int(note.seconds * sampleRate)
            let attack = min(0.005 * sampleRate, Double(count) / 2)
            for i in 0..<count where start + i < length {
                let t = Double(i)
                let envelope = min(1, t / max(attack, 1)) * pow(1 - t / Double(count), 1.5)
                out[start + i] += sin(2 * .pi * note.frequency * t / sampleRate) * envelope * note.volume
            }
        }
        let peak = out.map { abs($0) }.max() ?? 0
        let scale = peak > 0.9 ? 0.9 / peak : 1
        return out.map { Float($0 * scale) }
    }
}
