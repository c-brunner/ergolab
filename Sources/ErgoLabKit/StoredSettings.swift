// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// A settings value that is kept as JSON in `UserDefaults` (or a file). One place for the rules every such type
/// follows: an empty or unreadable value gives the defaults, keys missing from older data keep their defaults (each
/// type's decoder uses `decodeIfPresent`), and values are pulled back into their allowed range (`normalized`).
public protocol StoredSettings: Codable {
    /// The defaults.
    init()
    /// The value with everything inside its allowed range; the default changes nothing.
    var normalized: Self { get }
}

public extension StoredSettings {
    var normalized: Self { self }

    /// Reads the saved value; `nil`, empty or unreadable data give the defaults.
    static func load(from data: Data?) -> Self {
        (data.flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()).normalized
    }

    /// Sorted keys: the same value always gives the same bytes, so "did it change?" can compare the data
    /// (the profile store, the sync and the file export all rely on that).
    func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)) ?? Data()
    }
}
