// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: glitter, ice and rings on the water.
extension PlaygroundScene {
    /// Glitter and foam as the sun and the weather want them, on the water that is there.
    func configureShine() {
        shineMaterial = nil
        if model.settings.waterShine, let environment, environment.season != .winter {
            guard let shineGraph else { return loadShineGraph() }
            do {
                var material = shineGraph
                let sky = environment.sky, colour = SunLight.color(elevation: environment.sunElevation), light = SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation))
                func set(_ input: WaterShineGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
                // After the sun the moon has its path on the water (they never shine together).
                let moonPath = model.settings.moonPath && model.settings.nightLights ? WaterShine.moonPath(elevation: environment.sunElevation, sky: sky, season: environment.season) : 0
                let shine = moonPath > 0.01 ? NightSky.moonColour * 0.62 * moonPath : colour
                try set(.sun, .simd3Float(moonPath > 0.01 ? NightSky.moonDirection(sunAzimuth: environment.sunAzimuth) : environment.sunDirection))
                try set(.sunColour, .color(CGColor(srgbRed: CGFloat(shine.x), green: CGFloat(shine.y), blue: CGFloat(shine.z), alpha: 1)))
                try set(.glitter, .float(moonPath > 0.01 ? 0.8 : WaterShine.glitter(elevation: environment.sunElevation, sky: sky, season: environment.season)))
                try set(.foam, .float(0.85))
                try set(.foamLight, .float(0.8 * light))
                try set(.fogLength, .float(sky.hasObjectHaze ? Float(sky.hazeLength) : 5000))
                material.writesDepth = false
                shineMaterial = material
            } catch { shineProblem = String(describing: error) }
        }
        for water in Array(waterEntities.values) + Array(streamEntities.values) { shine(on: water) }
    }

    /// Snow and cracks on frozen lakes; made once for a light. Not in fog (it would shine through it).
    func configureIce() {
        iceMaterials = nil
        guard model.settings.lakeIce, let environment, environment.season == .winter, !environment.sky.hasObjectHaze, !iceBuilding else { return }
        iceBuilding = true
        let started = generation
        Task {
            if icePixels == nil { icePixels = await Task.detached(priority: .utility) { (LakeIce.pixels(), LakeIce.rimPixels()) }.value }
            iceBuilding = false
            guard started == generation else { return configureIce() }
            let tint = CGFloat(SunLight.unlitFactor(elevation: environment.sunElevation))
            guard let icePixels, let ice = try? makeTexture(rgba: icePixels.0, width: LakeIce.size, height: LakeIce.size, mipmaps: true, alpha: true),
                  let rim = try? makeTexture(rgba: icePixels.1, width: LakeIce.rimSize, height: LakeIce.rimSize, mipmaps: true, alpha: true) else { return }
            iceMaterials = [ice, rim].map { texture in
                var material = seeThrough(texture)
                material.color.tint = UIColor(red: tint, green: tint, blue: tint, alpha: 1)
                material.color.texture?.sampler = Self.repeatSampler
                return material
            }
            for (k, lakes) in windowIce { if let water = waterEntities[k] { addIce(lakes, to: water) } }
        }
    }

    func addIce(_ layers: [MeshData], to water: ModelEntity) {
        guard let iceMaterials, water.findEntity(named: "ice") == nil else { return }
        for (n, mesh) in layers.enumerated() where !mesh.isEmpty {
            guard let resource = try? MeshResource.generate(from: [descriptor(mesh, name: "ice")]) else { continue }
            let layer = ModelEntity(mesh: resource, materials: [iceMaterials[n]])
            layer.name = "ice"
            layer.components.set(DynamicLightShadowComponent(castsShadow: false))
            water.addChild(layer)
        }
    }

    func shine(on water: ModelEntity) {
        guard let layer = water.findEntity(named: "shine") as? ModelEntity else { return }
        layer.isEnabled = shineMaterial != nil
        if let shineMaterial { layer.model?.materials = [shineMaterial] }
    }

    private func loadShineGraph() {
        guard !shineLoading, shineProblem == nil else { return }
        shineLoading = true
        Task {
            do { shineGraph = try await ShaderGraphMaterial(named: WaterShineGraph.materialPath, from: Data(WaterShineGraph.usda().utf8)) } catch { shineProblem = String(describing: error) }
            shineLoading = false
            if shineGraph != nil { configureShine() }
        }
    }

    // MARK: Rings on the lakes

    func configureRings(_ environment: LiveEnvironment) {
        rings.isEnabled = false
        rings.model = nil
        ringPlace = nil
        ringCount = 0
        ringKind = model.settings.waterRings ? WaterRings.kind(season: environment.season, precipitation: model.settings.weather.precipitation) : nil
        guard let ringKind, ringGraphs[ringKind] == nil, !ringsLoading, ringProblem == nil else { return }
        ringsLoading = true
        Task {
            do { ringGraphs[ringKind] = try await ShaderGraphMaterial(named: WaterRingGraph.materialPath, from: Data(WaterRingGraph.usda(ringKind).utf8)) } catch { ringProblem = String(describing: error) }
            ringsLoading = false
            // (The weather may have changed in the meantime.)
            if let environment = self.environment, ringProblem == nil { configureRings(environment) }
        }
    }

    /// Makes the mesh again after some way or when a lake was built.
    func updateRings() {
        rings.isEnabled = rings.model != nil && tunnelDark < 0.5
        guard let ringKind, var material = ringGraphs[ringKind], let environment, !ringsBuilding else { return }
        let here = rider.position
        if let ringPlace, Double(simd_distance(ringPlace, here)) < WaterRings.renew(ringKind) { return }
        ringPlace = here
        let lakes = ringLakes.keys.sorted().flatMap { ringLakes[$0] ?? [] }
        guard !lakes.isEmpty else {
            rings.model = nil
            ringCount = 0
            return
        }
        ringsBuilding = true
        let started = generation, serial = courseSerial, light = SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation))
        Task {
            let (mesh, count) = await Task.detached(priority: .utility) {
                let spots = WaterRings.spots(ringKind, lakes: lakes, around: SIMD2(Double(here.x), Double(-here.z)))
                return (WaterRings.mesh(spots), spots.count)
            }.value
            ringsBuilding = false
            guard started == generation, serial == courseSerial, ringKind == self.ringKind else { return }
            ringCount = count
            guard !mesh.isEmpty, let resource = try? await MeshResource(from: [descriptor(mesh, name: "rings")]), started == generation, serial == courseSerial, ringKind == self.ringKind else {
                if mesh.isEmpty { rings.model = nil }
                return
            }
            do { try material.setParameter(name: WaterRingGraph.Input.light.rawValue, value: .float(light)) } catch { ringProblem = String(describing: error) }
            material.writesDepth = false
            material.faceCulling = .none
            var made = ModelComponent(mesh: resource, materials: [material])
            made.boundsMargin = 6
            rings.model = made
            rings.components.set(DynamicLightShadowComponent(castsShadow: false))
        }
    }
}
