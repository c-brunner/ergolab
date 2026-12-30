// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import SwiftUI
import simd
import ErgoLabKit

/// Life around the houses.
@MainActor
final class VillageGroup: SceneGroup {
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

    var report: String { "Around the houses: nothing yet" }
    var sights: [SceneSight] { [] }
}

/// The switches of the group on the Playground screen.
struct VillageGroupToggles: View {
    @Binding var settings: VillageGroup.Settings
    var body: some View {
        EmptyView()
    }
}
