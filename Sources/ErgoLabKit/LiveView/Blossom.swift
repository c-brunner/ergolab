// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// Trees in blossom in spring: single broadleaf trees in the valleys, white or pink. The map does not know which trees are fruit trees, so they are
/// picked by the seed of the tree, the same ones near and far.
public enum Blossom {
    /// The two palette colours of the crown (`ObjectPalette.Index`); `nil`: green.
    static func colours(season: LiveSeason, birch: Bool, altitude: Double, treeline: Double, inForest: Bool, seed: UInt64) -> (Int, Int)? {
        guard season == .spring, !birch, altitude < treeline * 0.65 else { return nil }
        var random = DeterministicRandom(seed: seed &+ 90_017)
        guard random.unit() < (inForest ? 0.12 : 0.5) else { return nil }
        return random.unit() < 0.68 ? (ObjectPalette.Index.blossomWhite, ObjectPalette.Index.blossomCream) : (ObjectPalette.Index.blossomPink, ObjectPalette.Index.blossomRose)
    }
}
