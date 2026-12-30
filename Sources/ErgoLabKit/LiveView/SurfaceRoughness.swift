// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// How dull (1) or shiny (0) the ground and the road are. (Neutral: no shine.)
enum SurfaceRoughness {
    static func value(_ b: inout ReflectionGraph.Builder, at place: SurfaceFinish.Place) -> String? { nil }
}
