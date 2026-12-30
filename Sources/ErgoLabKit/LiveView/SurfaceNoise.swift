// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Procedural noise on the ground and the road: patches, mud, moist places. (Neutral: gives back the colour as it is.)
enum SurfaceNoise {
    static func colour(_ b: inout ReflectionGraph.Builder, _ colour: String, at place: SurfaceFinish.Place) -> String { colour }
}
