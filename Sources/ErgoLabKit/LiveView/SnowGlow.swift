// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Light that goes into the snow and comes out again (subsurface scattering). (Neutral: gives back the colour as it is.)
enum SnowGlow {
    static func colour(_ b: inout ReflectionGraph.Builder, _ colour: String, normal: String?, at place: SurfaceFinish.Place) -> String { colour }
}
