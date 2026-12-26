// swift-tools-version: 6.0
// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import PackageDescription

// Pure-Swift core: no UIKit/SwiftUI, so `swift test` runs on a Mac without a simulator.
let package = Package(
    name: "ErgoLabKit",
    platforms: [.iOS("27.0"), .macOS("14.0")],
    products: [
        .library(name: "ErgoLabKit", targets: ["ErgoLabKit"])
    ],
    targets: [
        .target(name: "ErgoLabKit"),
        .testTarget(name: "ErgoLabKitTests", dependencies: ["ErgoLabKit"]),
        // The DIRCON frame codec of the BikeTracer tool (one file, Foundation only), built here so that `swift test` covers it.
        .target(name: "DirconProtocol", path: "Tools/BikeTracer/Sources", exclude: ["BikeTracerApp.swift", "ContentView.swift", "DirconModel.swift", "DirconView.swift",
                                                     "FTMSDecode.swift", "Report.swift", "TracerModel.swift"],
              sources: ["DirconProtocol.swift"]),
        .testTarget(name: "DirconProtocolTests", dependencies: ["DirconProtocol"])
    ]
)
