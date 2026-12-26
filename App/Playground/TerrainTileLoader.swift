// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import ImageIO
import CoreGraphics
import ErgoLabKit

/// Loads elevation tiles (AWS "Terrarium" PNGs) from the disk cache or the network, and counts what it fetched.
actor TerrainTileLoader {
    static let shared = TerrainTileLoader()

    private(set) var bytesDownloaded = 0
    private(set) var tilesDownloaded = 0
    private(set) var cacheHits = 0
    private(set) var failures = 0
    private(set) var lastFailure: String?
    private let directory: URL

    init() {
        directory = LiveDataCache.folder("terrain")
        Task.detached(priority: .utility) { LiveDataCache.trim() }
    }

    struct Stats: Sendable {
        var bytesDownloaded: Int
        var tilesDownloaded: Int
        var cacheHits: Int
        var failures: Int
        var lastFailure: String?
    }

    func stats() -> Stats {
        Stats(bytesDownloaded: bytesDownloaded, tilesDownloaded: tilesDownloaded, cacheHits: cacheHits, failures: failures, lastFailure: lastFailure)
    }

    func clearCache() {
        LiveDataCache.clear()
    }

    /// From the disk cache or the network; `nil` when the tile cannot be had (the caller tries again later).
    func load(_ id: TileID) async -> HeightTile? {
        let file = directory.appendingPathComponent("\(id.zoom)-\(id.x)-\(id.y).png")
        if let data = try? Data(contentsOf: file), let tile = Self.decode(data, id: id) {
            LiveDataCache.touch(file)
            cacheHits += 1
            return tile
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: TileMath.terrariumURL(id))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let tile = Self.decode(data, id: id) else {
                failures += 1
                lastFailure = "Tile \(id.path): HTTP \(status)"
                return nil
            }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            bytesDownloaded += data.count
            LiveDataCache.noteWrite(bytes: data.count)
            tilesDownloaded += 1
            return tile
        } catch {
            failures += 1
            lastFailure = "Tile \(id.path): \(error.localizedDescription)"
            return nil
        }
    }

    /// Puts a tile into the disk cache without reading it (the download of a whole course in advance): `true` when the file is there now.
    func prefetch(_ id: TileID) async -> Bool {
        let file = directory.appendingPathComponent("\(id.zoom)-\(id.x)-\(id.y).png")
        if let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int, size > 100 {
            LiveDataCache.touch(file)
            return true
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: TileMath.terrariumURL(id))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, data.count > 100 else {
                failures += 1
                lastFailure = "Tile \(id.path): HTTP \(status)"
                return false
            }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            bytesDownloaded += data.count
            LiveDataCache.noteWrite(bytes: data.count)
            tilesDownloaded += 1
            return true
        } catch {
            failures += 1
            lastFailure = "Tile \(id.path): \(error.localizedDescription)"
            return false
        }
    }

    /// Reads the PNG into RGBA bytes and converts them to heights.
    nonisolated static func decode(_ data: Data, id: TileID) -> HeightTile? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == 256, image.height == 256 else { return nil }
        var rgba = [UInt8](repeating: 0, count: 256 * 256 * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 1024,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 256, height: 256))
            return true
        }
        return drawn ? HeightTile(id: id, rgba: rgba) : nil
    }
}

enum PlaygroundCourses {
    /// Runs are routed on trails and paths since December 2026, so their old routes (Apple Maps only) in the cache are not used any more.
    static func routeFileName(id: String, sport: Sport) -> String { sport == .running ? "route-\(id)-trails.json" : "route-\(id).json" }

    /// Drops the kept route of a built-in course (it is routed again the next time).
    static func forget(id: String) {
        for sport in Sport.allCases { try? FileManager.default.removeItem(at: LiveDataCache.root.appendingPathComponent(routeFileName(id: id, sport: sport))) }
    }

    /// The route of a built-in course (Apple Maps directions between its waypoints, no height lookup), kept in the caches
    /// folder so that it is routed only once.
    static func builtIn(id: String) async throws -> (title: String, points: [GeoPoint]) {
        guard let course = BuiltInCourses.all.first(where: { $0.id == id }) else {
            throw BuiltInCourseResolver.Failure(errorDescription: "Unknown built-in course.")
        }
        let folder = LiveDataCache.root
        let file = folder.appendingPathComponent(routeFileName(id: id, sport: course.sport))
        if let data = try? Data(contentsOf: file), let points = try? JSONDecoder().decode([GeoPoint].self, from: data), points.count > 1 {
            return (course.title, points)
        }
        let built = try await BuiltInCourseResolver.build(course, withElevation: false)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(built.points) { try? data.write(to: file, options: .atomic) }
        return (course.title, built.points)
    }
}
