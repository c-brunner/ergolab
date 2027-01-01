// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Observation
import UIKit
import ErgoLabKit

/// What the Playground screen shows and changes. The scene reads the settings and writes the measurements, at a few Hz.
@MainActor
@Observable
final class PlaygroundModel {
    struct Settings: Equatable {
        var season: LiveSeasonSetting = .auto
        var time: TimeOfDayChoice = .goldenHour
        var weather: WeatherChoice = .partlyCloudy
        var customHour: Double = 12
        var surface: RoadSurface = .asphalt
        /// Pixels between terrain vertices near the rider: 2 = about 13 m, 1 = about 6.5 m (four times the triangles). The fine grid is the default;
        /// the screen's switch turns it off for slower phones.
        var nearStep = 1
        /// Plants per area, 0.1 ... 1.
        var plantDensity = 1.0
        /// Tufts of real blades beside the way near the rider, moving in the wind (`GrassMesh`).
        var denseGrass = true
        /// Leaves, needles and bark on the plants, and trees that move in the wind (`PlantDetail`).
        var treeDetail = true
        /// Clouds drawn for every pixel (`CloudGraph`) instead of a picture of them.
        var cloudDetail = true
        /// Chippings and cracks on roads, rings of the rain on wet ones (`RoadDetail`).
        var roadDetail = true
        /// The glitter of the sun on lakes and rivers and foam along lake shores (`WaterShine`).
        var waterShine = true
        /// Leaves that fall from the trees in autumn (`FallingLeaves`).
        var fallingLeaves = true
        /// Birds that circle over the valley (`BirdFlight`), and mist in the valleys on fine mornings (`ValleyMist`).
        var birds = true, valleyMist = true
        /// Shadows of clouds that drift over the land (`CloudShade`), a rainbow when it rains and the sun shines (`Rainbow`), aircraft with trails
        /// (`HighFlight`) and balloons on calm mornings and evenings (`HotAirBalloons`).
        var cloudShadows = true, rainbow = true, aircraft = true, balloons = true
        /// Reeds along lake shores (`ReedBelt`), boats on lakes (`LakeBoats`), cows and sheep that graze and walk (`HerdLife`).
        var reeds = true, boats = true, movingHerds = true
        /// Butterflies by day and fireflies by night in summer (`MeadowInsects`). (Trees in blossom, `Blossom`, belong to the season.)
        var insects = true
        /// High mountains glow with the sun on the horizon (`AlpineGlow`), shooting stars (`ShootingStars`), the breath of the rider in the cold
        /// (`ColdBreath`), the wake of the boats (`BoatWake`). (Petals in spring belong to `fallingLeaves`.)
        var alpineGlow = true, shootingStars = true, coldBreath = true, boatWakes = true
        /// Cars that come towards the rider (`RoadTraffic`), trains on the railways of the map with the barriers of their crossings (`RailTraffic`).
        var cars = true, trains = true
        /// Hikers on paths and trails (`TrailWalkers`), marmots and chamois above the tree line (`AlpineAnimals`).
        var hikers = true, alpineAnimals = true
        /// Cyclists that come towards the rider (`RoadCyclist`), spray behind cars in rain, snow that drifts over the road (`SnowDrift`), leaves that the wheels throw up (`LeafWhirl`).
        var cyclists = true, carSpray = true, snowDrift = true, leafWhirl = true
        /// The sun blinds when the rider looks towards it (`SunGlare`), paragliders over the slopes (`Paragliders`), reeds that move in the wind.
        var sunGlare = true, paragliders = true, reedsSway = true
        /// Swans and ducks near the shore (`WaterBirds`), roe deer at the edge of the wood at dusk and dawn (`RoeDeer`).
        var waterBirds = true, deer = true
        var motorcycles = true, tractors = true
        var spectators = true, finishFlags = true
        var moonPath = true, lakeIce = true
        /// Rings of the rain and of fish on the lakes (`WaterRings`).
        var waterRings = true
        /// Wheels of cars, motorcycles and tractors that turn (`RoadTraffic.wheel`, `RoadVehicles.mesh(of:)`).
        var turningWheels = true
        /// Bats at dusk (`Bats`), seeds that drift over the meadows and moths around the lamps (`Floaters`).
        var bats = true, seeds = true, moths = true
        /// The ring around the sun and the moon (`SkyHalo`), red lamps on masts (`WarningLights`), light around lamps in fog (`FogGlow`).
        var skyHalo = true, warningLights = true, fogGlow = true
        /// Crystals that glint on snow (`SnowGlints`), icicles under the eaves (`Icicles`), snow that slides off conifers (`SnowSlides`).
        var snowGlints = true, icicles = true, snowSlides = true
        /// Water in the fountains and sprinklers on fields (`WaterJets`).
        var fountains = true, sprinklers = true
        /// Laundry beside houses and scarecrows on fields (`YardLife`).
        var laundry = true, scarecrows = true
        /// Dogs of the hikers (`TrailDog`), herons at the lakes (`Herons`).
        var dogs = true, herons = true
        /// The switches of the groups of features that have files of their own (`SceneGroup`).
        var skyGroup = SkyGroup.Settings()
        var animalGroup = AnimalGroup.Settings()
        var villageGroup = VillageGroup.Settings()
        var roadGroup = RoadGroup.Settings()
        var landGroup = LandGroup.Settings()
        var aircraftLights = true, burnerFlames = true, carBeams = true
        /// Snow that stays on the ground, roofs and plants while it snows (`SettlingSnow`).
        var settlingSnow = true
        /// Smoke from chimneys when it is cold (`ChimneySmoke`).
        var chimneySmoke = true
        /// Stars, a moon, the light of street lamps and of the bike after sunset (`NightSky`, `LampLight`, `BikeLight`).
        var nightLights = true
        /// Grain, stones and rock layers on the ground near the rider (`GroundDetail`).
        var groundDetail = true
        /// Test: trees, houses and the rider cast shadows on the ground and the road (`PlaygroundScene.groundMaterial`).
        var sunShadows = false
        /// Test: the sky is mirrored in lakes, rivers and the wet road (`ReflectionGraph`).
        var reflections = false
        /// Test, only together with `sunShadows`: houses, plants and map objects take their light from the sun and the sky (PBR).
        var litSurfaces = false
        /// Those of the twelve render features that belong to the scene (the ones of the picture: `PlaygroundModel.picture`).
        var render = RenderFeature.standard.filter { !$0.isPicture }
        /// Soft shadows and the light of the sky need the sun with shadows.
        var hasShadows: Bool { sunShadows || render.contains(.softshadows) || render.contains(.skylight) }
        /// Test: RealityKit leaves out what is hidden behind other things.
        var occlusionCulling = false
        /// Texture orientation switch for testing (RealityKit's texture origin is to be confirmed on the device).
        var flipV = true
    }

    var settings = Settings()
    var speedKmh = 30.0
    /// Pedalling rate of the figure (revolutions per minute). A slider here; the real app would use the sensor.
    var cadence = 85.0
    var cameraMode: CameraMode = .chase
    /// Which figure is shown: a cyclist or a runner. (Not part of `Settings`: changing it does not rebuild the scenery.)
    var sport: LiveSport = .cycling
    var isPlaying = true
    /// Tyres, footsteps and wind (the workout sound switch in Me > Sounds turns them off too).
    var rideSounds = true
    /// Contact shadows, sun rays, motion blur, grading and own edge smoothing on the finished picture (`PictureEffect`); on from the start like all render features.
    var pictureEffects = true
    /// Counts the views that have begun to draw (`PlaygroundView.applyEffects`).
    var viewsReady = 0
    /// Which of the render features on the finished picture run (only with `pictureEffects`; nothing is built again when they change).
    var picture = RenderFeature.standard.filter(\.isPicture)

    func has(_ feature: RenderFeature) -> Bool { feature.isPicture ? pictureEffects && picture.contains(feature) : settings.render.contains(feature) }
    func set(_ feature: RenderFeature, _ isOn: Bool) {
        if feature.isPicture {
            // (The first one starts the effects with it alone, not with all that were on before.)
            if isOn, !pictureEffects { (picture, pictureEffects) = ([], true) }
            if isOn { picture.insert(feature) } else { picture.remove(feature) }
        } else if isOn { settings.render.insert(feature) } else { settings.render.remove(feature) }
    }
    /// Brightness of the lightning flash right now (0 ... 1); the screen draws a white veil with it.
    var flash = 0.0
    var courseTitle = "No course"
    var courseMeters = 0.0
    /// The course as a track for the map beside the live view (set with the course).
    var courseTrack: CourseTrack?
    /// Distance of the rider, updated a few times per second.
    var distance = 0.0
    /// Set by the position slider; the scene takes it over and clears it.
    var scrubTo: Double?

    // Measurements
    var fps = 0.0
    var averageFPS = 0.0
    var lowFPS = 0.0
    var memoryMB = 0.0
    var peakMemoryMB = 0.0
    var thermal = "nominal"
    var worstThermal = "nominal"
    var triangles = 0
    var tilesLoaded = 0
    var tilesLoading = 0
    var downloadedMB = 0.0
    var cacheHits = 0
    var waitingSeconds = 0.0
    var osmLoaded = 0
    var osmTotal = 0
    var osmDetailLoaded = 0
    var osmDetailTotal = 0
    var osmMB = 0.0
    /// Progress of the download of the whole course into the cache in advance (see `PlaygroundScene.startTerrainPrefetch`).
    var prefetchTilesDone = 0
    var prefetchTilesTotal = 0
    var prefetchMapDone = 0
    var prefetchMapTotal = 0
    var status = "Choose a course"
    var errorText: String?
    var elapsed = 0.0
    var report = ""
    /// What the last measurement found (`PlaygroundScene.toggleMeasure`), and how far a running one is (0 ... 1).
    var loadReport = ""
    var measureProgress: Double?
}

enum PlaygroundDevice {
    static var machine: String {
        var info = utsname()
        uname(&info)
        return withUnsafePointer(to: &info.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }

    static var buildKind: String {
        #if DEBUG
        return "DEBUG build (slow: measure with a Release build)"
        #else
        return "Release build"
        #endif
    }

    /// Memory the app uses, in megabytes (the footprint that iOS counts against the app).
    static func memoryMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(task_self_trap(), task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    static func thermalRank(_ name: String) -> Int { ["nominal": 0, "fair": 1, "serious": 2, "critical": 3][name] ?? 0 }
}

/// Collects frame times while the ride runs and turns them into the numbers of the success criteria.
struct FrameRecorder {
    private(set) var frameTimes: [Double] = []
    private(set) var seconds = 0.0
    private var windowSeconds = 0.0
    private var windowFrames = 0
    private(set) var worstWindowFPS = Double.infinity
    private(set) var currentFPS = 0.0

    mutating func reset() { self = FrameRecorder() }

    mutating func add(_ dt: Double) {
        guard dt > 0, dt < 1 else { return }
        if frameTimes.count >= 20_000 { frameTimes.removeFirst(2_000) }
        frameTimes.append(dt)
        seconds += dt
        windowSeconds += dt
        windowFrames += 1
        if windowSeconds >= 1 {
            currentFPS = Double(windowFrames) / windowSeconds
            if seconds > 5 { worstWindowFPS = min(worstWindowFPS, currentFPS) }      // ignore the loading burst at the start
            windowSeconds = 0
            windowFrames = 0
        }
    }

    /// Frames that came late (over 25 ms, over 50 ms) and what the main thread had done just before, by its kind.
    private(set) var late = (short: 0, long: 0, longest: 0.0), causes: [String: (count: Int, longest: Double)] = [:]

    /// `work`: what ran on the main thread since the frame before, with its milliseconds. (Not in the first seconds: everything is built then.)
    mutating func note(_ dt: Double, after work: [(kind: String, milliseconds: Double)]) {
        guard dt > 0.025, dt < 5, seconds > 5 else { return }
        late = (late.short + 1, late.long + (dt > 0.05 ? 1 : 0), max(late.longest, dt * 1000))
        let cause = work.filter { $0.milliseconds > 3 }.max { $0.milliseconds < $1.milliseconds }?.kind ?? "nothing of ours"
        causes[cause] = ((causes[cause]?.count ?? 0) + 1, max(causes[cause]?.longest ?? 0, dt * 1000))
    }

    var averageFPS: Double { frameTimes.isEmpty ? 0 : Double(frameTimes.count) / frameTimes.reduce(0, +) }

    /// The frame rate of the slowest 1 % of the frames.
    var lowFPS: Double {
        guard frameTimes.count >= 20 else { return 0 }
        let sorted = frameTimes.sorted()
        return 1 / sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))]
    }
}
