// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import AVFoundation

/// Switches the audio session on and off away from the main thread: `setActive` can block for a moment, which the system reports as a
/// "hang risk" when it happens on the main thread. One serial queue keeps "on" and "off" in order.
enum AudioSessionControl {
    private static let queue = DispatchQueue(label: "ergolab.audio-session", qos: .userInitiated)

    /// Plays over the rider's music (`mixWithOthers`). Returns whether the session is on.
    static func activate() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                let session = AVAudioSession.sharedInstance()
                do {
                    try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                    try session.setActive(true)
                    continuation.resume(returning: true)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
    }

    static func deactivate() {
        queue.async { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
}
