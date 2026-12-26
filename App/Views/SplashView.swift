// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI

/// The first screen of the app. It is laid out exactly like the system launch screen (same background,
/// same logo at the same size, centred), so the hand-over from the launch screen is invisible; only the
/// spinner appears, lower down so that the logo does not move.
struct SplashView: View {
    var body: some View {
        ZStack {
            Color("AppLaunchBackground")
            Image("AppLaunchLogo")                              // natural size, like UILaunchScreen
                .accessibilityHidden(true)
        }
        .overlay {
            // The caption sits below the logo, which stays where the system launch screen drew it.
            HStack(spacing: 14) {
                Image(systemName: "figure.outdoor.cycle")
                Image(systemName: "figure.run")
            }
            .font(.title2)
            .foregroundStyle(.white.opacity(0.85))
            .offset(y: 130)
            .accessibilityHidden(true)
        }
        .overlay(alignment: .bottom) {
            ProgressView()
                .controlSize(.large)
                .tint(.white)
                .padding(.bottom, 90)
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
    }
}
