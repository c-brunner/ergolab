// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import simd
import ErgoLabKit

/// Splashes, debris and other small things that fly (`RenderFeature.particles`). (Nothing yet.)
@MainActor
final class ParticleGroup: SceneGroup {
    private let stage: SceneStage
    init(stage: SceneStage) { self.stage = stage }

    private var isOn: Bool { stage.settings.render.contains(.particles) }

    func step(_ dt: Double) {}
    func clear() {}
    func jumped() {}
    var report: String { "Particles: \(isOn ? "none yet" : "off")" }
    var sights: [SceneSight] { [] }
}
