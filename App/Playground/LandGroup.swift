// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import SwiftUI
import simd
import ErgoLabKit

/// Things in the fields, at the edge of the woods and on the lakes.
@MainActor
final class LandGroup: SceneGroup {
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

    var report: String { "In the fields and on the lakes: nothing yet" }
    var sights: [SceneSight] { [] }
}

/// The switches of the group on the Playground screen.
struct LandGroupToggles: View {
    @Binding var settings: LandGroup.Settings
    var body: some View {
        EmptyView()
    }
}
