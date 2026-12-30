// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import SwiftUI
import simd
import ErgoLabKit

/// What appears in the sky now and then.
@MainActor
final class SkyGroup: SceneGroup {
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

    var report: String { "More in the sky: nothing yet" }
    var sights: [SceneSight] { [] }
}

/// The switches of the group on the Playground screen.
struct SkyGroupToggles: View {
    @Binding var settings: SkyGroup.Settings
    var body: some View {
        EmptyView()
    }
}
