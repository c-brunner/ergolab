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

    /// What is on when the app starts: all twelve (decision of the owner, 31 Dec 2026). Together they cost 1.4 to 2.7 ms of graphics time a frame more than contact
    /// shadows, rays and grading alone; the dearest are soft shadows (2 to 3 ms), the light of the sky (1 to 2), the land in the water (main thread) and motion blur (1).
    public static let standard = Set(allCases)
}
