// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// The coarse terrain levels (zoom 12 and 10) lie under the finer ones. Their grids are 100 m and 800 m wide, so between two vertices the
/// coarse surface can lie far above the real ground (a valley floor between two slopes), and there it covers the fine terrain with big flat,
/// pale (hazed) facets. Near the route the coarse vertices therefore take the lowest height of their surroundings.
public enum CoarseTerrain {
    /// How much a coarse vertex at `distanceToRoute` metres from the route takes the lowest height around it (1 = fully, 0 = not at all):
    /// fully where the finer levels cover the ground, fading out beyond, and not at all far away (the skyline keeps its peaks).
    /// The distances follow from how far the finer level reaches from the rider (3 x 3 tiles: up to 4.7 km at zoom 14, 19 km at zoom 12);
    /// measured on the Grossglockner elevation data, shorter ones (6 to 10 km at zoom 10) leave 8 % of the zoom 12 ground covered.
    public static func weight(zoom: Int, distanceToRoute: Double) -> Double {
        let (full, none): (Double, Double)
        switch zoom {
        case 12: (full, none) = (3500, 5500)
        case 10: (full, none) = (12_000, 18_000)
        default: return 0
        }
        if distanceToRoute <= full { return 1 }
        if distanceToRoute >= none { return 0 }
        let t = (distanceToRoute - full) / (none - full)
        return 1 - t * t * (3 - 2 * t)
    }

    /// The lowest height in the square of `radius` height pixels around a vertex (every `stride` pixels), so that the surface through such
    /// vertices does not rise above the terrain inside the cells beside the vertex.
    public static func lowest(gx: Int, gy: Int, radius: Int, stride: Int, sample: (Int, Int) -> Float) -> Float {
        var lowest = sample(gx, gy)
        let step = max(stride, 1)
        var y = gy - radius
        while y <= gy + radius {
            var x = gx - radius
            while x <= gx + radius {
                lowest = min(lowest, sample(x, y))
                x += step
            }
            y += step
        }
        return lowest
    }
}
