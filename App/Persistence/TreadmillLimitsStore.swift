// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import ErgoLabKit

/// The treadmill limits live in UserDefaults on this device (they belong to the machine, not to the profile).
extension TreadmillLimits {
    static var current: TreadmillLimits {
        load(from: UserDefaults.standard.data(forKey: storageKey))
    }

    static func save(_ limits: TreadmillLimits) {
        UserDefaults.standard.set(limits.encoded(), forKey: storageKey)
    }
}
