// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// The twelve techniques of the renderer that can be switched one by one ("Render features" on the Playground screen).
public enum RenderFeature: String, CaseIterable, Sendable, Identifiable {
    case noise, normals, roughness, contact, skylight, softshadows, mirror, particles, snowglow, rays, blur, grading

    public var id: String { rawValue }

    /// Works on the finished picture (`PictureShader`): only with the picture effects, and without building the scene again.
    public var isPicture: Bool { [.contact, .rays, .blur, .grading].contains(self) }

    public var title: String {
        switch self {
        case .noise: "Procedural noise (mud, ground)"
        case .normals: "Normal maps (surface relief)"
        case .roughness: "Roughness (dull and shiny)"
        case .contact: "Contact shadows"
        case .skylight: "Light of the sky (HDR)"
        case .softshadows: "Soft shadows"
        case .mirror: "Reflections in water"
        case .particles: "Particles (splashes, debris)"
        case .snowglow: "Light inside the snow"
        case .rays: "Rays of the sun"
        case .blur: "Motion blur"
        case .grading: "Colour grading"
        }
    }

    /// What is on when the app starts: what costs about 1 ms of graphics time together (those of the picture only once the picture effects are on). The rest costs more:
    /// soft shadows 2 to 3 ms, the light of the sky 1 to 2, the land in the water some milliseconds of the main thread, motion blur 1.
    public static let standard: Set<RenderFeature> = [.noise, .normals, .roughness, .particles, .snowglow, .contact, .rays, .grading]
}
