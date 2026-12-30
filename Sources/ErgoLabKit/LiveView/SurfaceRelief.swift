// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// The fine relief of the ground and the road, as normals. (Neutral: none.)
enum SurfaceRelief {
    /// A unit vector (`float3`, world axes) relative to level ground, or `nil`.
    static func normal(_ b: inout ReflectionGraph.Builder, at place: SurfaceFinish.Place) -> String? { nil }
}
