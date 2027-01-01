// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: the measurements and the report.
extension PlaygroundScene {
    // MARK: Measurements

    func publishMetrics() {
        let thermalState = ProcessInfo.processInfo.thermalState
        let thermal = PlaygroundDevice.thermalName(thermalState)
        let thermalRank = PlaygroundDevice.thermalRank(thermal)
        worstThermal = max(worstThermal, thermalRank)
        let memory = PlaygroundDevice.memoryMB()
        peakMemory = max(peakMemory, memory)
        let terrainTotal = terrainTriangles.values.reduce(0, +)
        let waterTotal = chunkTriangles.filter { $0.key < 0 }.values.reduce(0, +)
        let sceneryTotal = chunkTriangles.filter { $0.key >= 0 }.values.reduce(0, +)
        let grassTotal = grassPieces.values.reduce(0) { $0 + $1.triangles }
        let triangles = terrainTotal + sceneryTotal + waterTotal + grassTotal
        trianglesText = "terrain \(terrainTotal / 1000)k, road and plants \(sceneryTotal / 1000)k, water and buildings \(waterTotal / 1000)k, grass \(grassTotal / 1000)k"
        var loading = 0, loaded = 0
        for status in tileStatus.values {
            switch status {
            case .loading: loading += 1
            case .loaded: loaded += 1
            case .failed: break
            }
        }
        model.fps = recorder.currentFPS
        model.averageFPS = recorder.averageFPS
        model.lowFPS = recorder.lowFPS
        model.memoryMB = memory
        model.peakMemoryMB = peakMemory
        model.thermal = thermal
        model.worstThermal = ["nominal", "fair", "serious", "critical"][worstThermal]
        model.triangles = triangles
        model.tilesLoaded = loaded
        model.tilesLoading = loading
        model.waitingSeconds = waiting
        if let route {
            model.osmTotal = OSMWindows.count(route: route)
            model.osmLoaded = osmStatus.values.filter { if case .loaded = $0 { return true } else { return false } }.count
            model.osmDetailTotal = OSMDetails.count(route: route)
            model.prefetchMapTotal = osmPrefetchItems.count
            model.osmDetailLoaded = osmDetailStatus.values.filter { if case .loaded = $0 { return true } else { return false } }.count
        }
        model.distance = distance
        model.elapsed = recorder.seconds
        if let route {
            if osmBlocksMeshing { model.status = "Loading land cover (OpenStreetMap)…" }
            else if waitingNow { model.status = "Waiting for the road ahead: " + waitReason(route: route) }
            else if distance >= route.totalMeters { model.status = "End of the course" }
            else if terrainEntities.isEmpty { model.status = "Loading terrain…" }
            else { model.status = model.isPlaying ? "Riding" : "Paused" }
        }
        let ringsBuilt = Dictionary(grouping: terrainEntities.keys, by: \.zoom).mapValues(\.count)
        Task {
            let stats = await TerrainTileLoader.shared.stats()
            self.model.downloadedMB = Double(stats.bytesDownloaded) / 1_048_576
            self.model.cacheHits = stats.cacheHits
            let osm = await OverpassLoader.shared.stats()
            self.model.osmMB = Double(osm.bytesDownloaded) / 1_048_576
            // The newest problem of the two downloaders; the line goes away when the latest request worked.
            let tileProblem = stats.lastFailure.map { "\($0) (\(stats.failures) failed)" }
            let osmProblem = osm.lastFailure.map { "\($0) (\(osm.failures) failed)" }
            let current = self.model.errorText ?? ""
            if current.isEmpty || current.hasPrefix("OSM ") || current.hasPrefix("Tile ") { self.model.errorText = tileProblem ?? osmProblem }
            self.model.report = self.makeReport(stats: stats, ringsBuilt: ringsBuilt)
        }
    }

    /// Why the road ahead is not there yet, in a few words for the status line and the report.
    private func waitReason(route: LocalRoute) -> String {
        let k = Int(min(distance + 60, route.totalMeters) / Self.chunkLength)
        var parts: [String] = []
        if chunkBuilding.contains(k) { parts.append("chunk \(k) is being built") }
        else if !chunkBuilding.isEmpty { parts.append("chunk \(chunkBuilding.sorted().first ?? 0) is being built, chunk \(k) is next") }
        else if let retry = chunkRetryAfter[k], retry > Date() { parts.append("chunk \(k): terrain heights under the road are missing, trying again") }
        else if sampler == nil { parts.append("no terrain sampler yet") }
        else if chunks[k] != nil { parts.append("fine terrain under the road is not drawn yet, \(meshing.count) tiles being built") }
        else { parts.append("chunk \(k) is not started yet") }
        parts.append("\(pendingApply.count) jobs queued")
        if slowestJobMs > 250 { parts.append("slowest job \(slowestJobLabel) \(Int(slowestJobMs)) ms") }
        return parts.joined(separator: ", ")
    }

    private func makeReport(stats: TerrainTileLoader.Stats, ringsBuilt: [Int: Int]) -> String {
        func f(_ value: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", value) }
        let settings = model.settings
        let env = environment
        let tilesText = ringsBuilt.sorted { $0.key > $1.key }.map { entry in "z\(entry.key): \(entry.value)" }.joined(separator: ", ")
        let lateCauses = recorder.causes.sorted { $0.value.count > $1.value.count }.map { "; after \($0.key) \($0.value.count), longest \(f($0.value.longest, 0))" }.joined()
        let jobText = jobTimes.sorted { $0.value.longest > $1.value.longest }.map { "\($0.key) \($0.value.count), \(f($0.value.sum / Double($0.value.count))), \(f($0.value.longest))" }.joined(separator: "; ")
        let worstSecond = recorder.worstWindowFPS.isFinite ? f(recorder.worstWindowFPS) : "-"
        let seasonText = env?.season.title ?? "-"
        let sunText = f(env?.sunElevation ?? 0, 0)
        return """
        ErgoLab live view spike
        Device: \(PlaygroundDevice.machine), iOS \(UIDevice.current.systemVersion), \(PlaygroundDevice.buildKind)
        Course: \(model.courseTitle), \(f(model.courseMeters / 1000, 1)) km, at \(f(distance / 1000, 2)) km
        Season: \(seasonText) (setting \(settings.season.title)), sun \(sunText) deg, time \(settings.time.title), weather \(settings.weather.title)
        Surface here: \(surfaces.surface(at: distance).title), \(f(surfaces.width(at: distance), 1)) m (not mapped: \(settings.surface.title)), near grid step \(settings.nearStep), plants \(f(settings.plantDensity * 100, 0)) %, sun shadows \(shadowShare > 0 ? "on" : "off")
        Sound here: \(rideText)
        Sky in water: \(hasMirror ? (mirrorProblem ?? (mirror == nil ? "loading" : landMirror?.report ?? "on")) : "off")
        Soft shadows: \(!softShadows ? softProblem ?? "off" : softMap?.problem ?? "drawn \(softMap?.draws ?? 0) times, \(f(softMap?.graphicsTime ?? 0, 2)) ms, \((softMap?.triangles ?? 0) / 1000)k triangles")
        Ground detail: \(settings.groundDetail ? (groundProblem ?? (groundMaterials == nil ? "loading" : "on")) : "off")
        Road: \(settings.roadDetail ? (roadProblem ?? (roadGraphs == nil ? "loading" : "chippings and cracks")) : "plain")
        Clouds: \(settings.cloudDetail ? (cloudProblem ?? (cloudGraph == nil ? "loading" : "drawn")) : "picture")
        Trees: \(settings.treeDetail ? (plantProblem ?? (plantGraphs == nil ? "loading" : "leaves and wind")) : "plain")
        Falling leaves: \(settings.fallingLeaves ? (leafProblem ?? (leafTiles.isEmpty ? "none now" : "\(leafTiles.filter(\.isEnabled).count) of \(leafTiles.count) tiles with \(leafKinds.contains(.leaves) ? "leaves" : "petals")")) : "off")
        On the water: \(settings.waterShine ? (shineProblem ?? (environment?.season == .winter ? "none in winter, \(iceMaterials == nil ? "plain ice" : "snow and cracks on the ice")" : shineMaterial == nil ? "loading" : "glitter and foam")) : "off"); \(lakeLevels.count) lakes with one level for all windows
        Birds: \(settings.birds ? "\(flights.values.map(\.count).reduce(0, +)) near" : "off"); mist in the valleys \(settings.valleyMist ? (mistProblem ?? (mist.isEnabled ? "on" : "none now")) : "off")
        At the lakes: reeds \(settings.reeds ? "\(reeds == nil ? 0 : reedTriangles) triangles" : "off"), boats \(settings.boats ? "\(boats.values.joined().filter(\.entity.isEnabled).count)" : "off"); animals \(settings.movingHerds ? "\(beasts.values.map(\.count).reduce(0, +)) moving" : "stand still")
        Small fliers: bats \(settings.bats ? "\(bats.values.joined().count)" : "off"), seeds \(settings.seeds ? (floaterProblem ?? "\(seedCount)") : "off"), moths \(settings.moths ? (mothsFly ? "at \(detailLamps.values.count { $0.findEntity(named: "moths") != nil }) pieces with lamps" : "none now") : "off")
        Rings on the lakes: \(settings.waterRings ? (ringProblem ?? (ringKind == nil ? "none now" : "\(ringCount) places of \(ringKind == .rain ? "the rain" : "fish")")) : "off")
        In the meadow: \(settings.insects ? (insectProblem ?? (insectKind == nil ? "nothing flies now" : "\(insectCount) \(insectKind == .butterflies ? "butterflies" : "fireflies")")) : "off")
        Shadows of clouds: \(settings.cloudShadows ? (farProblem ?? (cloudShadeAmount == 0 ? "none now" : farGraph == nil ? "loading" : "on")) : "off"); rainbow \(settings.rainbow ? (rainbow.isEnabled ? "on" : "none now") : "off")
        In the air: aircraft \(settings.aircraft ? "\(aircraft.filter(\.isEnabled).count) in sight, \(aircraftLights.count(where: { $0.entity.isEnabled })) with lights" : "off"), balloons \(settings.balloons ? "\(balloons.values.map(\.list.count).reduce(0, +)) near, \(balloons.values.flatMap(\.list).count(where: { $0.flame?.isEnabled == true })) burn" : "off"); light of \(carBeams.count) cars on the road
        At the finish: \(settings.spectators ? "\(crowd.count) people" : "people off"), flags \(settings.finishFlags ? (crowd.flags == nil ? "not yet" : "wave") : "off")
        On the way: wheels of cars \(settings.turningWheels ? "turn" : "stand still"), cyclists \(settings.cyclists ? "\(traffic.cars.count(where: \.isBike))" : "off"), motorcycles \(settings.motorcycles ? "\(traffic.cars.count { $0.kind == .motorcycle })" : "off"), tractors \(settings.tractors ? "\(traffic.cars.count { $0.kind == .tractor })" : "off"), spray \(carSpray.puffs.count(where: \.isAlive)), snow \(drift.streaks.count(where: \.isAlive)), leaves \(whirl.leaves.count(where: \.isAlive)), cars \(settings.cars ? "\(traffic.cars.count(where: { !$0.isBike }))\(carStretch == nil ? " (none on this way)" : "")" : "off"); trains \(settings.trains ? "\(railPaths.count) tracks, \(train == nil ? "none now" : "one under way"), \(gates.count) barriers\(gates.contains { $0.state != .open } ? ", closed" : "")" : "off")
        On the trail: hikers \(settings.hikers ? "\(walkers.groups.map(\.count).reduce(0, +))" : "off"), dogs \(settings.dogs ? "\(dogs.count)" : "off"), herons at the lakes \(settings.herons ? "\(herons.values.count { !$0.isGone })" : "off"); above the trees \(settings.alpineAnimals ? "\(alpine.values.joined().count(where: { $0.animal.kind == .marmot })) marmots, \(alpine.values.joined().count(where: { $0.animal.kind == .chamois })) chamois" : "off"); deer \(settings.deer ? "\(alpine.values.joined().count(where: { $0.animal.kind == .doe || $0.animal.kind == .buck }))" : "off"), swans and ducks \(settings.waterBirds ? "\(waterBirds.values.joined().count)" : "off")
        In the sun: glare \(settings.sunGlare ? (glare.isEnabled ? "step \(glareStep) of 24" : "none now") : "off"); paragliders \(settings.paragliders ? "\(gliders.values.joined().count)" : "off")
        Shooting stars: \(settings.shootingStars ? (meteorsFall ? "now and then" : "none now") : "off"); breath in the cold \(settings.coldBreath ? "\(breath.puffs.count(where: \.isAlive)) puffs" : "off"); glow on the mountains \(settings.alpineGlow ? "on" : "off")
        Snow on the ground: \(!settings.settlingSnow ? "off" : snowSettles ? "step \(snowStep) of \(SettlingSnow.steps)" : "none now")
        Chimneys: \(settings.chimneySmoke ? (smokeProblem ?? (smokeAmount == 0 ? "no smoke now" : smokeMaterial == nil ? "loading" : "smoke in \(detailSmoke.count) pieces")) : "no smoke")
        In the snow: glints \(settings.snowGlints ? (glintProblem ?? (glintsShine ? "\(glintCount), light \(glintStep) of 12" : "none now")) : "off"), icicles \(settings.icicles ? (environment?.season == .winter ? "\(detailExtras.values.map(\.icicles).reduce(0, +))" : "none now") : "off"), trees with snow \(settings.snowSlides ? "\(snowTrees.values.map(\.count).reduce(0, +)), \(slides.count) slides" : "off")
        Water that flies: \(movingProblem.map { $0 + ", " } ?? "")fountains \(settings.fountains ? "\(detailExtras.values.map(\.fountains).reduce(0, +))" : "off"), sprinklers \(settings.sprinklers ? "\(yards.values.map(\.sprinklers).reduce(0, +))" : "off"); in the yards and fields: laundry \(settings.laundry ? "\(yards.values.map(\.lines).reduce(0, +)) lines" : "off"), scarecrows \(settings.scarecrows ? "\(yards.values.map(\.scarecrows).reduce(0, +))" : "off")
        Lights: ring around the sun or moon \(settings.skyHalo ? (halo.isEnabled ? "on" : "none now") : "off"), warning lights \(settings.warningLights ? "\(detailBeacons.values.map(\.children.count).reduce(0, +))" : "off"), lamps in fog \(settings.fogGlow ? (veilProblem ?? (veilMaterial == nil ? "none now" : "glow")) : "off")
        Night: \(settings.nightLights ? "\(stars.model == nil ? "no stars" : "stars"), \(moon.model == nil ? "no moon" : "moon"), lamps \(lampMaterial == nil ? "off" : "on in \(detailLamps.count) pieces"), bike light \(bikeBeam.isEnabled ? "on" : "off")" : "off")
        \(groups.map(\.report).joined(separator: "\n"))
        Dense grass: \(settings.denseGrass ? (grassProblem.map { "stands still, \($0)" } ?? "on") : "off"), \(grassPieces.count) pieces, slowest built in \(f(grassMilliseconds, 0)) ms
        Picture effects: \(model.pictureEffects ? (picture.problem ?? "on, graphics chip \(f(picture.graphicsTime)) ms a frame (it slows down when there is little to do: no measure of the work)") : "off"); hidden things \(settings.occlusionCulling ? "skipped" : "drawn"), lit surfaces \(skyLightProblem ?? (surfacesLit ? "on, light of the sky made in \(f(skyLightMilliseconds, 0)) ms" : "off"))
        Measured load\(model.loadReport.isEmpty ? ": not yet (button Measure)" : ":\n" + model.loadReport)
        Processor for the scene: \(stepText)
        Riding time: \(f(recorder.seconds / 60, 1)) min at \(f(model.speedKmh, 0)) km/h
        FPS: average \(f(recorder.averageFPS)), 1 % low \(f(recorder.lowFPS)), worst second \(worstSecond)
        Late frames: \(recorder.late.short) over 25 ms, \(recorder.late.long) over 50 ms, longest \(f(recorder.late.longest, 0)) ms\(lateCauses)
        Jobs on the main thread (number, mean, longest ms): \(jobText)
        Memory: now \(f(model.memoryMB, 0)) MB, peak \(f(peakMemory, 0)) MB
        Thermal: now \(model.thermal), worst \(model.worstThermal)
        Triangles: \(model.triangles) (\(trianglesText)), terrain tiles built \(tilesText)
        Data: downloaded \(f(Double(stats.bytesDownloaded) / 1_048_576, 1)) MB in \(stats.tilesDownloaded) tiles, \(stats.cacheHits) from cache, \(stats.failures) failed
        Course in the cache: elevation tiles \(model.prefetchTilesDone) of \(model.prefetchTilesTotal), map answers \(model.prefetchMapDone) of \(model.prefetchMapTotal)
        Map (OpenStreetMap): other roads (\(osmFarStatus.values.filter { if case .loaded = $0 { return true } else { return false } }.count) windows read), \(model.osmLoaded) of \(model.osmTotal) windows and \(model.osmDetailLoaded) of \(model.osmDetailTotal) detail pieces loaded, \(f(model.osmMB, 1)) MB downloaded
        Waiting for terrain: \(f(waiting)) s
        Road chunks: \(chunks.count) built, \(chunkBuilding.count) building, \(chunkFailures) failed tries; main-thread jobs: \(jobsRun) run, \(pendingApply.count) queued, slowest \(slowestJobLabel) \(Int(slowestJobMs)) ms
        """
    }
}
