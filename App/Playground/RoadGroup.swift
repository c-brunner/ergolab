// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import SwiftUI
import simd
import ErgoLabKit

/// What belongs to the road.
@MainActor
final class RoadGroup: SceneGroup {
    /// Switches (part of `PlaygroundModel.Settings`: a change builds the scene again).
    struct Settings: Equatable {
    }

    private let stage: SceneStage
    init(stage: SceneStage) { self.stage = stage }

    func step(_ dt: Double) {
    }

    func clear() {
    }

    func jumped() {
    }

    var report: String { "At the road: nothing yet" }
    var sights: [SceneSight] { [] }
}

/// The switches of the group on the Playground screen.
struct RoadGroupToggles: View {
    @Binding var settings: RoadGroup.Settings
    var body: some View {
        EmptyView()
    }
}
