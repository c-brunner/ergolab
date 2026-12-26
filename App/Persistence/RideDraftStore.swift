// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import ErgoLabKit

/// Keeps one draft file in Application Support. All disk access goes through one serial queue, so a
/// pending autosave can never overwrite the file after `clear()` (which would make a finished ride
/// look like a crashed one).
enum RideDraftStore {
    private static let queue = DispatchQueue(label: "ergolab.ride-draft", qos: .utility)

    private static var url: URL {
        URL.applicationSupportDirectory.appending(path: "ride-draft.json")
    }

    static func save(_ draft: RideDraft) {
        let target = url
        queue.async {
            guard let data = draft.encoded() else { return }
            try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            data.writeLogged(to: target)
        }
    }

    static func load() -> RideDraft? {
        let target = url
        return queue.sync {
            guard let data = try? Data(contentsOf: target) else { return nil }
            return RideDraft.decode(data)
        }
    }

    static func clear() {
        let target = url
        queue.async { Log.attempt { try FileManager.default.removeItem(at: target) } }
    }
}
