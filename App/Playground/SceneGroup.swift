// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import SwiftUI
import simd
import ErgoLabKit

/// A group of features of the live view that lives in a file of its own: `SkyGroup`, `AnimalGroup`, `VillageGroup`, `RoadGroup`, `LandGroup`.
/// The scene calls it; it reads and draws through the `SceneStage` (at the end of `PlaygroundScene.swift`).
@MainActor
protocol SceneGroup: AnyObject {
    init(stage: SceneStage)
    /// Every frame, after the camera and everything else has moved.
    func step(_ dt: Double)
    /// Takes away everything that is drawn and every mesh and material that was made: settings, weather, hour or course have changed.
    func clear()
    /// The rider was put somewhere else on the course.
    func jumped()
    /// One line for the report: what is there, how many, what went wrong.
    var report: String { get }
    /// What can be looked at now, for pictures while testing.
    var sights: [SceneSight] { get }
}

/// Something of a group that is drawn now: a name in small letters, its middle, and from how far it looks well (m).
struct SceneSight { var name: String, place: SIMD3<Float>, away: Float }
