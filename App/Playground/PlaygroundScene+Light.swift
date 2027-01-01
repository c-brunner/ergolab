// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: sun, sky light, night, the lamp of the bike, what the picture effects need.
extension PlaygroundScene {
    /// Tells the picture effects where the sun is and how far one can see.
    func updatePicture(dt: Double) {
        guard model.pictureEffects, let environment else { return }
        var params = PictureShader.Params()
        let toSun = camera.orientation(relativeTo: nil).inverse.act(environment.sunDirection)
        let weather = model.settings.weather.precipitation
        let rays = PictureShader.Params.rays(sunElevation: environment.sunElevation, visibility: environment.sky.sunVisibility, towardSun: -toSun.z, isDry: weather == .none,
                                             mist: ValleyMist.strength(sunElevation: environment.sunElevation, sunAzimuth: environment.sunAzimuth, sky: environment.sky, precipitation: weather))
        params.sun = SIMD4(toSun, rays * Float(1 - tunnelDark))
        params.sunColour = SIMD4(simd_mix(SunLight.color(elevation: environment.sunElevation), SIMD3(repeating: 1), SIMD3(repeating: 0.05)), 0)
        if rays > 0, model.picture.contains(.rays), let sampler {
            var air = airAround.air(eye: SIMD3<Double>(camera.position(relativeTo: root)), sun: SIMD3<Double>(environment.sunDirection), dt: dt, tiles: tilesArrived) { sampler.height(east: $0, north: $1) }
            air.up = camera.orientation(relativeTo: nil).inverse.act(SIMD3(0, 1, 0))
            air.clouds = SunRays.clouds(environment.sky)
            params.setAir(air)
        }
        if model.picture.contains(.contact) {
            // The short shadows need the sun: a mountain in front of it takes them away (looked up now and then, and never at once).
            contactSun.check -= dt
            if contactSun.check <= 0, let sampler {
                contactSun.check = 0.4
                contactSun.wanted = SunGlare.open(eye: SIMD3<Double>(camera.position(relativeTo: root)), direction: SIMD3<Double>(environment.sunDirection),
                                                  heightAt: { sampler.height(east: $0, north: $1) }, isWood: { _, _ in false })
            }
            contactSun.open += (contactSun.wanted - contactSun.open) * Float(min(dt * 3, 1))
            params.contact.y = ContactShadows.sun(environment: environment, hasShadowMaps: shadowShare > 0, tunnelDark: tunnelDark, open: contactSun.open)
        } else { params.contact.x = 0 }
        params.rays.x = model.picture.contains(.rays) ? 1 : 0
        picture.features = model.picture.subtracting(probe?.off ?? [])
        // Fog covers the shadows of things further away.
        params.look.y = Float(160 - 110 * environment.sky.fog)
        let look = GradingLook.step(from: gradingLook, to: GradingLook(environment: environment, inTunnel: tunnelDark), dt: dt)
        gradingLook = look
        params.setGrading(look)
        if model.picture.contains(.blur), !UIAccessibility.isReduceMotionEnabled {
            params.before = cameraMovement.before
            let view = camera.orientation(relativeTo: nil), turn = rider.orientation.inverse * view, q = turn.real < 0 ? -turn.imag : turn.imag
            params.blur = SIMD4(cameraMovement.limit, q.x, q.y, q.z)
            // (Without the figure it is the handlebar or the arms, close around the camera.)
            params.rider = model.cameraMode.showsRider
                ? SIMD4(view.inverse.act(rider.position - camera.position(relativeTo: nil)), model.sport == .running ? 0.2 : 0.05) : SIMD4(0, 0, 0, -1.15)
        }
        picture.params = params
    }

    /// The light of the sun: dimmed to a tenth inside a tunnel, plus the flash of lightning.
    func currentSunIntensity(flash: Float) -> Float {
        guard shadowShare == 0 else { return Self.shadowSunLux * shadowShare }
        return sunBaseIntensity * Float(1 - 0.9 * tunnelDark) + 30_000 * flash
    }

    /// Stars and moon, and the material of the lamp light, for the time of day.
    func configureNight(_ environment: LiveEnvironment) {
        let isClear = !environment.sky.hasObjectHaze && model.settings.nightLights
        func show(_ entity: ModelEntity, _ share: Float, _ mesh: @autoclosure () -> MeshData, _ pixels: @autoclosure () -> [UInt8], _ width: Int, _ height: Int, _ name: String) {
            entity.model = nil
            guard isClear, share > 0.01, let resource = try? MeshResource.generate(from: [descriptor(mesh(), name: name)]),
                  let texture = try? makeTexture(rgba: pixels(), width: width, height: height, mipmaps: false) else { return }
            var material = UnlitMaterial()
            material.color = .init(tint: .white, texture: .init(texture))
            material.faceCulling = .none
            entity.model = ModelComponent(mesh: resource, materials: [material])
        }
        let sun = environment.sunElevation
        show(stars, NightSky.stars(sunElevation: sun), NightSky.starMesh(radius: 119_700), NightSky.starPixels(environment: environment), NightSky.brightnesses, NightSky.heights, "stars")
        show(moon, NightSky.moon(sunElevation: sun), NightSky.moonMesh(direction: NightSky.moonDirection(sunAzimuth: environment.sunAzimuth), radius: 119_500),
             NightSky.moonPixels(environment: environment), NightSky.moonSize, NightSky.moonSize, "moon")
        lampMaterial = nil
        veilMaterial = nil
        veilShare = 0
        let light = NightSky.lamps(sunElevation: sun)
        guard model.settings.nightLights, light > 0.01,
              let texture = try? makeTexture(rgba: LampLight.pixels(strength: light), width: LampLight.size * 2, height: LampLight.size, mipmaps: true, alpha: true) else { return }
        let c = LampLight.colour
        var material = UnlitMaterial()
        material.color = .init(tint: UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1), texture: .init(texture))
        material.blending = .transparent(opacity: .init(floatLiteral: 1))
        material.faceCulling = .none
        material.writesDepth = false          // (or the clear corners of one shine cut a piece out of the next)
        lampMaterial = material
        veilShare = model.settings.fogGlow ? FogGlow.strength(sunElevation: sun, sky: environment.sky) : 0
        loadVeil()
    }

    // MARK: The light of the bike

    func configureBikeLight() {
        beamMaterial = nil
        beamStart = nil
        tailLight.model = nil
        guard model.settings.nightLights,
              let beam = try? makeTexture(rgba: BikeLight.pixels(), width: BikeLight.columns, height: BikeLight.rows, mipmaps: true, alpha: true),
              let glow = try? makeTexture(rgba: LampLight.pixels(strength: 1), width: LampLight.size * 2, height: LampLight.size, mipmaps: true, alpha: true) else { return }
        func material(_ colour: SIMD3<Float>, _ texture: TextureResource) -> UnlitMaterial {
            var material = UnlitMaterial()
            material.color = .init(tint: UIColor(red: CGFloat(colour.x), green: CGFloat(colour.y), blue: CGFloat(colour.z), alpha: 1), texture: .init(texture, sampler: Self.edgeSampler))
            material.blending = .transparent(opacity: .init(floatLiteral: 1))
            material.faceCulling = .none
            material.writesDepth = false
            return material
        }
        beamMaterial = material(BikeLight.colour, beam)
        if let mesh = try? MeshResource.generate(from: [descriptor(BikeLight.tailMesh(), name: "tail light")]) {
            tailLight.model = ModelComponent(mesh: mesh, materials: [material(BikeLight.tail, glow)])
        }
    }

    /// On after sunset and in tunnels. The surface under the beam stays where it is for some metres, the picture on it moves with the bike.
    func updateBikeLight(route: LocalRoute, sport: LiveSport) {
        let light = environment.map { NightSky.lamps(sunElevation: $0.sunElevation) } ?? 0
        let isOn = beamMaterial != nil && sport == .cycling && (light > 0.3 || tunnelDark > 0.5)
        tailLight.isEnabled = isOn
        guard isOn, var material = beamMaterial, let sampler else { bikeBeam.isEnabled = false; beamStart = nil; return }
        let front = distance + BikeLight.start
        // (Also when better heights have arrived: on the coarse ones it can lie under the road.)
        if beamTiles != tilesArrived || beamStart.map({ front < $0 || front > $0 + BikeLight.spare }) ?? true {
            beamTiles = tilesArrived
            let mesh = BikeLight.mesh(from: front, route: route, surfaces: surfaces, levels: roadLevels) { sampler.height(east: $0, north: $1) }
            guard !mesh.isEmpty, let resource = try? MeshResource.generate(from: [descriptor(mesh, name: "beam")]) else { bikeBeam.isEnabled = false; return }
            bikeBeam.model = ModelComponent(mesh: resource, materials: [material])
            beamStart = front
        }
        guard let beamStart else { return }
        bikeBeam.isEnabled = true
        // (The offset counts from the top of the picture, the coordinates of the mesh from its bottom.)
        material.textureCoordinateTransform = .init(offset: SIMD2(0, Float((front - beamStart) / BikeLight.reach)))
        bikeBeam.model?.materials = [material]
    }

    /// The disc lies between the sky and the clouds, so clouds and mountains cover it.
    private func updateSunDisc(_ environment: LiveEnvironment) {
        let sky = environment.sky
        sunDisc.isEnabled = environment.sunElevation > -1 && sky.sunVisibility > 0.3 && !sky.hasObjectHaze
        guard sunDisc.isEnabled else { return }
        let distance: Float = 119_500, colour = SunLight.color(elevation: environment.sunElevation)
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: .black)
        material.emissiveColor = .init(color: UIColor(red: CGFloat(colour.x), green: CGFloat(colour.y), blue: CGFloat(colour.z), alpha: 1))
        material.emissiveIntensity = Self.sunDiscBrightness
        sunDisc.model = ModelComponent(mesh: .generateSphere(radius: distance * 0.0105), materials: [material])
        sunDisc.position = environment.sunDirection * distance
        sunDisc.components.set(DynamicLightShadowComponent(castsShadow: false))
    }

    func updateSun(_ environment: LiveEnvironment) {
        updateSunDisc(environment)
        let direction = environment.sunDirection
        guard shadowShare == 0 else {
            sun.light.color = .white
            sun.light.intensity = Self.shadowSunLux * shadowShare
            // Four shadow maps, the nearest ones small: the shadow of the rider shows the bike, and wires throw lines instead of dots. A larger
            // depth bias makes the shadow of the rider vanish, a smaller one leaves stripes on roofs under a low sun.
            var shadow = DirectionalLightComponent.Shadow(shadowProjection: .automatic(maximumDistance: Self.shadowReach), depthBias: 3)
            shadow.cascades = .fixed(4, bias: -0.5)
            if softShadows {
                shadow.shadowProjection = .automatic(maximumDistance: ShadowRules.nearReach)
                shadow.cascades = .fixed(2, bias: -0.5)          // (with one, the wheels are gone from the shadow of the rider)
            }
            sun.shadow = shadow
            sun.look(at: .zero, from: direction * 100, relativeTo: nil)
            return
        }
        sun.shadow = nil
        let colour = SunLight.color(elevation: environment.sunElevation)
        sun.light.color = UIColor(red: CGFloat(colour.x), green: CGFloat(colour.y), blue: CGFloat(colour.z), alpha: 1)
        sunBaseIntensity = Float(3500 * SunLight.strength(elevation: environment.sunElevation) * environment.sky.sunVisibility + 150)
        sun.light.intensity = currentSunIntensity(flash: lastFlash)
        let target = rider.position
        sun.look(at: target, from: target + direction * 100, relativeTo: nil)
    }

    /// Makes the picture of the surroundings (`SkyLightMap`) when the scene is new or the land around has another colour (snow above the snow line).
    func updateSkyLight(dt: Double) {
        guard surfacesLit, let environment else { return }
        if skyLightMade?.generation != generation { skyLightNext = nil }
        if var next = skyLightNext {
            next.clock += dt
            if let skyLightMap, next.clock < 4 {
                skyLight.components.set(ImageBasedLightComponent(source: .blend(skyLightMap, next.map, Float(next.clock / 4))))
                skyLightNext = next
            } else {
                skyLight.components.set(ImageBasedLightComponent(source: .single(next.map)))
                (skyLightMap, skyLightNext) = (next.map, nil)
            }
            return
        }
        guard !skyLightBuilding else { return }
        let ground = SkyLightMap.ground(altitude: lastGround, environment: environment), isNew = skyLightMade?.generation != generation
        if !isNew, let made = skyLightMade, simd_distance(made.ground, ground) < 0.12 { return }
        skyLightBuilding = true
        let started = generation, share = shadowShare
        Task {
            do {
                let began = ContinuousClock.now
                let image = try await Task.detached(priority: .userInitiated) { try Self.halfFloatImage(SkyLightMap(environment: environment, ground: ground, share: share)) }.value
                // (Nothing shows this picture itself: no sky is kept of it.)
                let map = try await EnvironmentResource(equirectangular: image, options: .init(skyboxMode: .discard))
                skyLightMilliseconds = (ContinuousClock.now - began) / .milliseconds(1)
                if started == generation {
                    skyLightMade = (started, ground)
                    if isNew || skyLightMap == nil {
                        skyLight.components.set(ImageBasedLightComponent(source: .single(map)))
                        skyLightMap = map
                    } else { skyLightNext = (map, 0) }
                }
            } catch {
                // (Without it all shade would be black: back to the surfaces with their own glow.)
                skyLightProblem = String(describing: error)
                rebuildAll()
            }
            skyLightBuilding = false
        }
    }

    /// Linear light in half floats, as `EnvironmentResource` takes it.
    nonisolated private static func halfFloatImage(_ map: SkyLightMap) throws -> CGImage {
        let info = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        guard let provider = CGDataProvider(data: map.pixels.withUnsafeBytes { Data($0) } as CFData), let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
              let image = CGImage(width: map.width, height: map.height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: map.width * 8, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw TextureFailure() }
        return image
    }
}
