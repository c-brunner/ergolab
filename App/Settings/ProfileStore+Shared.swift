// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import ErgoLabKit

extension ProfileStore {
    /// The app's one store, on the standard defaults.
    @MainActor static let shared = ProfileStore(key: SettingsKey.profile)
}
