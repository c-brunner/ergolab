// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI

@main
struct BikeTracerApp: App {
    @StateObject private var model = TracerModel()
    @StateObject private var dircon = DirconModel()

    var body: some Scene {
        WindowGroup("Bike Tracer") {
            ContentView()
                .environmentObject(model)
                .environmentObject(dircon)
                .onAppear { dircon.tracer = model }
                .frame(minWidth: 1000, minHeight: 640)
        }
    }
}
