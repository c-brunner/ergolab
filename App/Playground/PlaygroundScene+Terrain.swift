// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: terrain tiles.
extension PlaygroundScene {
    /// Marks the finest terrain tiles inside a window as out of date and removes the road chunks there, so that they are built again with
    /// the new land cover.
    func invalidate(window k: Int) {
        guard let route, let frame else { return }
        let b = OSMWindows.bounds(route: route, index: k)
        func inside(_ east: Double, _ north: Double) -> Bool { east >= b.minEast && east <= b.maxEast && north >= b.minNorth && north <= b.maxNorth }
        for id in Set(terrainEntities.keys).union(meshing) where id.zoom == 14 {
            let g = TileMath.coordinate(pixelX: Double(id.x * 256 + 128), pixelY: Double(id.y * 256 + 128), zoom: id.zoom)
            let c = frame.local(latitude: g.latitude, longitude: g.longitude)
            if inside(c.x, c.y) { staleTerrain.insert(id) }
        }
        for (index, entities) in Array(chunks) {
            let p = route.point(at: (Double(index) + 0.5) * Self.chunkLength)
            if inside(p.x, p.y) {
                for entity in entities { entity.removeFromParent() }
                chunks[index] = nil
                chunkTriangles[index] = nil
            }
        }
    }

    private func isLoaded(_ id: TileID) -> Bool { if case .loaded? = tileStatus[id] { return true } else { return false } }

    private func isSettled(_ id: TileID) -> Bool {
        switch tileStatus[id] {
        case .loaded?, .failed?: return true
        default: return false
        }
    }

    func isReadyToMesh(_ id: TileID) -> Bool {
        isLoaded(id) && isSettled(id.east) && isSettled(id.south) && isSettled(id.southEast)
    }

    func startLoading(_ id: TileID) {
        tileStatus[id] = .loading
        let currentGeneration = generation
        Task {
            let tile = await TerrainTileLoader.shared.load(id)
            self.finishLoading(id, tile, currentGeneration)
        }
    }

    private func finishLoading(_ id: TileID, _ tile: HeightTile?, _ loadedGeneration: Int) {
        // The generation changes on a new course; heights stay valid, so a late tile is still kept.
        _ = loadedGeneration
        if let tile {
            sampler?.tiles[id] = tile
            tilesArrived += 1
            tileStatus[id] = .loaded
        } else {
            tileStatus[id] = .failed(Date())
        }
    }

    // MARK: Terrain tiles

    func startMeshing(_ id: TileID) {
        guard let sampler, let frame, let environment, let ring = Self.rings[id.zoom], let tile = sampler.tiles[id] else { return }
        meshing.insert(id)
        staleTerrain.remove(id)
        let snapshot = sampler
        let flip = model.settings.flipV
        let step = sampler.steps[id.zoom] ?? 2
        let started = generation
        // Where the tile's height pixels lie on the ground (local metres), for the land cover lookup.
        func local(_ x: Int, _ y: Int) -> SIMD2<Double> {
            let g = TileMath.coordinate(pixelX: Double(x), pixelY: Double(y), zoom: id.zoom)
            return frame.local(latitude: g.latitude, longitude: g.longitude)
        }
        let pixelOrigin = local(id.x * 256, id.y * 256)
        let pixelEast = (local(id.x * 256 + 256, id.y * 256) - pixelOrigin) / 256
        let pixelSouth = (local(id.x * 256, id.y * 256 + 256) - pixelOrigin) / 256
        let land = landCover
        // The finest terrain is lowered a little along the route so that its triangles do not cover the road.
        let routeForHeights = route
        let way = surfaces
        let zoom = id.zoom
        let alpineGlow = model.settings.alpineGlow
        Task.detached(priority: .userInitiated) {
            func raw(_ gx: Int, _ gy: Int) -> Float {
                if let h = snapshot.pixelHeight(zoom: zoom, gx: gx, gy: gy) { return h }
                let x = min(max(gx - id.x * 256, 0), 255), y = min(max(gy - id.y * 256, 0), 255)
                return tile.heights[y * 256 + x]
            }
            func drawn(_ gx: Int, _ gy: Int) -> Float {
                let height = raw(gx, gy)
                guard zoom == 14 else { return height }
                let position = pixelOrigin + pixelEast * Double(gx - id.x * 256) + pixelSouth * Double(gy - id.y * 256)
                let bed = land.map { WaterMesh.bed(at: position, east: pixelEast, south: pixelSouth, $0) } ?? 0
                return height - Float(max(bed, routeForHeights.map { way.trench(route: $0, east: position.x, north: position.y) } ?? 0))
            }
            let mesh: TerrainTileMesh
            var tunnels: [TunnelCut.Key] = []
            /// Without the ground inside the tunnels of the ride's road.
            func open(_ ground: MeshData) -> MeshData {
                guard let routeForHeights, let land, !land.tunnels.isEmpty else { return ground }
                func height(_ east: Double, _ north: Double) -> Double? { snapshot.nearHeight(east: east, north: north) }
                let cut = TunnelCut(route: routeForHeights, surfaces: way,
                                    levels: RoadLevels.make(route: routeForHeights, landCover: land, from: 0, to: routeForHeights.totalMeters, heightAt: height), heightAt: height)
                tunnels = cut.keys
                return cut.apply(to: ground)
            }
            if zoom < 14 {
                mesh = .coarse(CoarseMesh(tile: id, step: step, frame: frame, skirt: ring.skirt, flipV: flip, heightAt: drawn))
            } else if let detail = snapshot.detail {
                mesh = .fine(open(TerrainMesh.build(tile: id, detail: detail, frame: frame, skirt: ring.skirt, flipV: flip, heightAt: drawn)))
            } else {
                mesh = .fine(open(TerrainMesh.build(tile: id, step: step, frame: frame, baseHeight: 0, skirt: ring.skirt, flipV: flip, heightAt: drawn)))
            }
            let centre = TileMath.coordinate(pixelX: Double(id.x * 256 + 128), pixelY: Double(id.y * 256 + 128), zoom: id.zoom)
            let merc = TileMath.mercatorMetersPerPixel(zoom: id.zoom)
            var bake = GroundBakeSettings(environment: environment, metersPerPixel: TileMath.metersPerPixel(latitude: centre.latitude, zoom: id.zoom),
                                          noiseOriginX: Double(id.x * 256) * merc, noiseOriginY: Double(id.y * 256) * merc, noiseStep: merc,
                                          haze: ring.haze, stride: ring.textureStride, landCover: land, pixelOrigin: pixelOrigin,
                                          pixelEast: pixelEast, pixelSouth: pixelSouth)
            bake.alpineGlow = alpineGlow
            bake.sharpShores = zoom == 14
            if zoom == 12, let routeForHeights {
                bake.hazeAt = { CoarseTerrain.middleHaze(full: ring.haze, distanceToRoute: routeForHeights.farDistance(east: $0.x, north: $0.y)) }
                bake.seenFrom = { max(routeForHeights.farDistance(east: $0.x, north: $0.y), 1400) }
            }
            var detail = 1
            if zoom == 12, let routeForHeights {
                // The part of the tile that is nearest to the route decides.
                let places = (0...4).flatMap { row in (0...4).map { pixelOrigin + pixelEast * Double($0 * 64) + pixelSouth * Double(row * 64) } }
                detail = CoarseTerrain.textureDetail(distanceToRoute: places.map { routeForHeights.farDistance(east: $0.x, north: $0.y) }.min() ?? 0)
            }
            var mask: [UInt8]? = zoom == 14 ? [] : nil
            let pixels = GroundBaker.bakeRefined(heights: tile.heights, size: 256, factor: detail, settings: bake, mask: &mask)
            await self.finishMeshing(id, mesh, pixels, mask, size: 256 * detail / ring.textureStride, tunnels, started)
        }
    }

    /// Without this the last pixels of a tile mix with those of its opposite side (a bright or dark line along the border).
    static let repeatSampler: MaterialParameters.Texture.Sampler = {
        let d = MTLSamplerDescriptor()
        d.minFilter = .linear
        d.magFilter = .linear
        d.mipFilter = .linear
        d.maxAnisotropy = 8
        d.sAddressMode = .repeat
        d.tAddressMode = .repeat
        return .init(d)
    }()
    static let edgeSampler: MaterialParameters.Texture.Sampler = {
        let descriptor = MTLSamplerDescriptor()
        descriptor.minFilter = .linear
        descriptor.magFilter = .linear
        descriptor.mipFilter = .linear
        descriptor.maxAnisotropy = 8
        descriptor.sAddressMode = .clampToEdge
        descriptor.tAddressMode = .clampToEdge
        return MaterialParameters.Texture.Sampler(descriptor)
    }()

    private func finishMeshing(_ id: TileID, _ built: TerrainTileMesh, _ pixels: [UInt8], _ mask: [UInt8]?, size: Int, _ tunnels: [TunnelCut.Key], _ started: Int) async {
        // What takes long is made on other threads; the new tile then takes the place of the old one in one frame, together with its neighbours.
        var ready: (cover: CoarseTerrain.Cover?, triangles: Int, mesh: MeshResource?, ground: TextureResource, mask: TextureResource?)?
        if started == generation, wantedMeshed.contains(id) {
            do {
                let cover: CoarseTerrain.Cover?, mesh: MeshData
                switch built {
                case .fine(let fine): (cover, mesh) = (nil, fine)
                case .coarse(let coarse):
                    let now = CoarseTerrain.Cover(of: id) { terrainEntities[$0] != nil }, snapshot = sampler
                    (cover, mesh) = (now, await Task.detached(priority: .utility) { coarse.cut(cover: now) { snapshot?.pixelHeight(zoom: id.zoom + 2, gx: $0, gy: $1) } }.value)
                }
                let hasMask = id.zoom == 14 && model.settings.groundDetail, alpha = softShadows
                let resource = await shaper.make([.init(mesh: mesh, name: "terrain", facesSun: id.zoom == 14)])["terrain"]
                let ground = try await loadTexture(rgba: pixels, width: size, height: size, mipmaps: true)
                var maskTexture: TextureResource?
                if hasMask, let mask { maskTexture = try await loadTexture(rgba: mask, width: size, height: size, mipmaps: true, alpha: alpha, isData: true) }
                ready = (cover, mesh.triangleCount, resource, ground, maskTexture)
            } catch { model.errorText = "Terrain tile \(id.path): \(error.localizedDescription)" }
        }
        enqueue("terrain \(id.path)") { [self] in
            meshing.remove(id)
            guard started == generation, wantedMeshed.contains(id), var ready else { return }
            do {
                if case .coarse(let coarse) = built {
                    let cover = CoarseTerrain.Cover(of: id) { terrainEntities[$0] != nil }
                    if cover != ready.cover {          // (a finer tile came or went meanwhile)
                        let mesh = cut(coarse, id, cover)
                        ready.triangles = mesh.triangleCount
                        ready.mesh = mesh.isEmpty ? nil : try MeshResource.generate(from: [descriptor(mesh, name: "terrain \(id.path)")])
                    }
                    coarseTiles[id] = (coarse, cover)
                }
                let texture = ready.ground
                let surface = MaterialParameters.Texture(texture, sampler: Self.edgeSampler)
                let material: any Material
                if id.zoom == 14 {
                    if let mask = ready.mask { groundTextures[id] = (texture, mask) }
                    material = detailedGround(id) ?? groundMaterial(tint: 1, texture: surface)
                } else {
                    var coarse = UnlitMaterial()
                    coarse.color = .init(tint: .white, texture: surface)
                    coarseMaterials[id] = coarse
                    material = coarseGround(id) ?? coarse
                }
                let entity = ModelEntity()
                if let mesh = ready.mesh { entity.model = ModelComponent(mesh: mesh, materials: [material]) }
                if id.zoom == 14 { receiveShadows(entity) }
                terrainEntities[id]?.removeFromParent()                 // the tile with the old land cover
                terrainRoot.addChild(entity)
                terrainEntities[id] = entity
                terrainTriangles[id] = ready.triangles
                if id.zoom == 14 {
                    terrainTunnels[id] = tunnels
                    renewTunnelGround()
                    groundPictures[id] = GroundPicture(size: size, pixels: pixels)
                    groundSerial += 1
                    if let route, let frame {
                        for k in Array(grassPieces.keys) where route.tiles(from: Double(k) * GrassMesh.length - 20, to: Double(k + 1) * GrassMesh.length + 20, frame: frame,
                                                                           zoom: 14, sampleEvery: 20).contains(id) { grassPieces[k]?.isStale = true }
                    }
                }
                cutCoarseTiles()
            } catch {
                model.errorText = "Terrain tile \(id.path): \(error.localizedDescription)"
            }
        }
    }

    func cut(_ coarse: CoarseMesh, _ id: TileID, _ cover: CoarseTerrain.Cover) -> MeshData {
        coarse.cut(cover: cover) { [sampler] in sampler?.pixelHeight(zoom: id.zoom + 2, gx: $0, gy: $1) }
    }

    /// Cuts the coarse tiles whose finer tiles have changed, in the same frame in which those came or went.
    func cutCoarseTiles() {
        for (id, tile) in Array(coarseTiles) {
            let cover = CoarseTerrain.Cover(of: id) { terrainEntities[$0] != nil }
            guard cover != tile.cover, let entity = terrainEntities[id] else { continue }
            let mesh = cut(tile.mesh, id, cover)
            if mesh.isEmpty {
                entity.model = nil
            } else if let material: any Material = coarseGround(id) ?? coarseMaterials[id], let resource = try? MeshResource.generate(from: [descriptor(mesh, name: "terrain \(id.path)")]) {
                entity.model = ModelComponent(mesh: resource, materials: [material])
            } else { continue }
            coarseTiles[id] = (tile.mesh, cover)
            terrainTriangles[id] = mesh.triangleCount
        }
    }

    func removeTerrain(_ id: TileID) {
        terrainEntities[id]?.removeFromParent()
        terrainEntities[id] = nil
        terrainTriangles[id] = nil
        coarseTiles[id] = nil
        coarseMaterials[id] = nil
        groundPictures[id] = nil
        groundTextures[id] = nil
        staleTerrain.remove(id)
        terrainTunnels[id] = nil
    }
}
