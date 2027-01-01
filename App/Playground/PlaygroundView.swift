// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import SwiftData
import RealityKit
import UIKit
import ErgoLabKit

/// A test bench for the 3D live view (see Plans/live-view-plan.md, phase 0). It rides a course on its own, so the real
/// live workout is not touched. Use a Release build on an iPhone for measurements.
struct PlaygroundView: View {
    @Query(sort: \CustomCourse.title) private var courses: [CustomCourse]
    @State private var model: PlaygroundModel
    @State private var scene: PlaygroundScene
    @State private var showsControls = true
    @State private var draftHour = 12.0
    @State private var loadingCourse = false
    @State private var copied = false
    /// The size limit of the disk cache for map data and elevation tiles (GB) and what it holds now.
    @AppStorage(LiveDataCache.limitKey) private var cacheLimitGigabytes = CachePolicy.defaultGigabytes
    @State private var cacheBytes = 0
    @State private var showsCourseList = false
    /// A map of the course beside the live view, to compare the generated scenery with the real map.
    @State private var showsMap = true
    /// Compact height = an iPhone held sideways: the status box and the controls stand side by side so the controls get the full height.
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// What the screen's idle timer was when the live view opened, so that leaving it restores the setting (a ride screen may have switched it off).
    @State private var idleTimerWasDisabled = false

    init() {
        let model = PlaygroundModel()
        _model = State(initialValue: model)
        _scene = State(initialValue: PlaygroundScene(model: model))
    }

    /// The effects read the depth of the picture, which RealityKit has only without its own edge smoothing; they smooth the edges themselves.
    private func applyEffects(_ content: inout RealityViewCameraContent) {
        // (RealityKit stops the app when it gets an effect before the new view has drawn anything: `viewsReady` calls again when it has.)
        guard model.viewsReady > 0, scene.isDrawing, model.pictureEffects != scene.pictureEffectsShown else { return }
        scene.pictureEffectsShown = model.pictureEffects
        content.renderingEffects.antialiasing = model.pictureEffects ? .none : .multisample4X
        content.renderingEffects.customPostProcessing = model.pictureEffects ? .effect(PictureEffect(state: scene.picture)) : .none
    }

    var body: some View {
        ZStack {
            RealityView { content in
                content.camera = .virtual
                scene.pictureEffectsShown = false          // (a new view starts without them)
                scene.framesDrawn = 0
                scene.install()
                content.add(scene.root)
                scene.subscription = content.subscribe(to: SceneEvents.Update.self) { event in
                    let seconds = event.deltaTime
                    MainActor.assumeIsolated { scene.step(deltaTime: seconds) }
                }
            } update: { content in
                applyEffects(&content)
            }
            .ignoresSafeArea()

            if model.flash > 0.01 {
                Color(red: 0.88, green: 0.92, blue: 1).opacity(model.flash * 0.5)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            if verticalSizeClass == .compact {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 8) {
                        statusBox
                        if showsMap { mapView.frame(width: 260, height: 150) }
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 8) {
                        toggleButton
                        if showsControls { controls(maxHeight: nil) }
                    }
                    .frame(width: showsControls ? 360 : nil)
                }
                .padding(8)
            } else {
                VStack(spacing: 0) {
                    HStack(alignment: .top) {
                        statusBox
                        Spacer()
                        toggleButton
                    }
                    Spacer()
                    if showsMap {
                        HStack { mapView.frame(width: 200, height: 160); Spacer() }
                    }
                    if showsControls { controls(maxHeight: 330) }
                }
                .padding(8)
            }
        }
        .background(Color.black)
        .task {
            if model.courseMeters == 0 { await loadBuiltIn("at.bike.grossglockner") }
        }
        .onAppear {
            scene.resume()
            // The phone must not dim or lock while the live view runs: it is watched, not touched.
            idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            scene.measuring?.cancel()
            scene.pause()
            UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
        }
    }

    // MARK: Overlay

    /// The same map as in the workout screen (route, ridden part, rider), following the rider and turning with the direction of travel.
    @ViewBuilder private var mapView: some View {
        if let track = model.courseTrack {
            CourseRideMap(track: track, distanceMeters: model.distance, sport: model.sport == .running ? .running : .cycling, headingUp: true)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.5), lineWidth: 1))
        }
    }

    private var statusBox: some View {
        VStack(alignment: .leading, spacing: 2) {
                Text(model.courseTitle).font(.footnote.weight(.semibold))
                Text(String(format: "%.2f / %.1f km  ·  %@", model.distance / 1000, model.courseMeters / 1000, model.status)).font(.caption2)
                Text(String(format: "%.0f fps (avg %.0f, low %.0f)  ·  %.0f MB (peak %.0f)", model.fps, model.averageFPS, model.lowFPS,
                            model.memoryMB, model.peakMemoryMB)).font(.caption2.monospacedDigit())
                Text("thermal \(model.thermal) (worst \(model.worstThermal))  ·  \(model.triangles / 1000)k triangles").font(.caption2.monospacedDigit())
                Text(String(format: "tiles %d (+%d loading)  ·  %.1f MB downloaded  ·  waited %.0f s", model.tilesLoaded, model.tilesLoading,
                            model.downloadedMB, model.waitingSeconds)).font(.caption2.monospacedDigit())
                Text("© OpenStreetMap contributors (ODbL) · terrain: Mapzen / USGS / Copernicus, see Me > Credits").font(.caption2)
                Text(String(format: "OpenStreetMap %d of %d windows, %d of %d detail pieces  ·  %.1f MB", model.osmLoaded, model.osmTotal, model.osmDetailLoaded, model.osmDetailTotal, model.osmMB)).font(.caption2.monospacedDigit())
                let complete = model.prefetchTilesTotal > 0 && model.prefetchTilesDone >= model.prefetchTilesTotal && model.prefetchMapDone >= model.prefetchMapTotal
                Text(complete ? "Whole course is in the cache"
                     : String(format: "Course into the cache: tiles %d of %d, map %d of %d", model.prefetchTilesDone, model.prefetchTilesTotal,
                              model.prefetchMapDone, model.prefetchMapTotal)).font(.caption2.monospacedDigit())
                if let error = model.errorText { Text(error).font(.caption2).foregroundStyle(.red) }
                #if DEBUG
                Text("Debug build: slow. Use a Release build for measuring.").font(.caption2).foregroundStyle(.yellow)
                #endif
            }
        .padding(8)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        .foregroundStyle(.white)
    }

    private var toggleButton: some View {
        Button { withAnimation { showsControls.toggle() } } label: {
            Image(systemName: showsControls ? "chevron.down.circle.fill" : "slider.horizontal.3").font(.title2)
        }
        .padding(8)
        .background(.black.opacity(0.45), in: Circle())
        .foregroundStyle(.white)
    }

    // MARK: Controls

    private func refreshCacheSize(trim: Bool) async {
        cacheBytes = await Task.detached(priority: .utility) { () -> Int in
            if trim { LiveDataCache.trim() }
            return LiveDataCache.totalBytes()
        }.value
    }

    private func controls(maxHeight: CGFloat?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button { showsCourseList = true } label: {
                        Label(loadingCourse ? "Loading…" : "Course", systemImage: "map")
                    }
                    .sheet(isPresented: $showsCourseList) { courseList }
                    .disabled(loadingCourse)
                    Spacer()
                    Button(model.isPlaying ? "Pause" : "Ride", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
                        model.isPlaying.toggle()
                    }
                    .buttonStyle(.borderedProminent)
                }

                Picker("Sport", selection: Binding(get: { model.sport }, set: { sport in
                    model.sport = sport
                    model.speedKmh = sport.defaultSpeed
                    model.cadence = sport.defaultCadence
                })) {
                    ForEach(LiveSport.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack {
                    Text("Speed").font(.caption)
                    Slider(value: $model.speedKmh, in: model.sport.speedRange, step: 1)
                    Text("\(Int(model.speedKmh)) km/h").font(.caption.monospacedDigit()).frame(width: 64, alignment: .trailing)
                }
                HStack {
                    Text(model.sport == .cycling ? "Cadence" : "Steps").font(.caption)
                    Slider(value: $model.cadence, in: model.sport.cadenceRange, step: 1)
                    Text("\(Int(model.cadence)) \(model.sport.cadenceUnit)").font(.caption.monospacedDigit()).frame(width: 84, alignment: .trailing)
                }
                Picker("Camera", selection: $model.cameraMode) {
                    ForEach(CameraMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack {
                    Text("Position").font(.caption)
                    Slider(value: Binding(get: { model.distance }, set: { model.scrubTo = $0; model.distance = $0 }),
                           in: 0...max(model.courseMeters, 1))
                    Text(String(format: "%.1f km", model.distance / 1000)).font(.caption.monospacedDigit()).frame(width: 64, alignment: .trailing)
                }

                HStack {
                    Picker("Season", selection: $model.settings.season) {
                        ForEach(LiveSeasonSetting.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Road (if not mapped)", selection: $model.settings.surface) {
                        ForEach(RoadSurface.allCases) { Text($0.title).tag($0) }
                    }
                }
                Picker("Weather", selection: $model.settings.weather) {
                    ForEach(WeatherChoice.allCases) { Text($0.title).tag($0) }
                }
                Picker("Time of day", selection: $model.settings.time) {
                    ForEach(TimeOfDayChoice.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if model.settings.time == .custom {
                    HStack {
                        Text("Solar hour").font(.caption)
                        Slider(value: $draftHour, in: 4...22, step: 0.25, onEditingChanged: { editing in
                            if !editing { model.settings.customHour = draftHour }
                        })
                        Text(String(format: "%.2f", draftHour)).font(.caption.monospacedDigit()).frame(width: 48, alignment: .trailing)
                    }
                }

                Toggle("Fine terrain grid near the road (about 6 m)", isOn: Binding(
                    get: { model.settings.nearStep == 1 }, set: { model.settings.nearStep = $0 ? 1 : 2 }))
                Toggle("Ride sounds (tyres, steps, wind)", isOn: $model.rideSounds)
                Toggle("Sun shadows (test)", isOn: $model.settings.sunShadows)
                Toggle("Lit surfaces, with sun shadows (test)", isOn: $model.settings.litSurfaces).disabled(!model.settings.sunShadows)
                Toggle("Skip hidden things (test)", isOn: $model.settings.occlusionCulling)
                Toggle("Sky in water and wet roads (test)", isOn: $model.settings.reflections)
                Toggle("Picture effects (test)", isOn: $model.pictureEffects)
                DisclosureGroup("Render features (test)") {
                    ForEach(RenderFeature.allCases) { feature in
                        Toggle(feature.title, isOn: Binding(get: { model.has(feature) }, set: { model.set(feature, $0) }))
                    }
                }
                Toggle("Map beside the view", isOn: $showsMap)
                HStack {
                    Text("Plants").font(.caption)
                    Slider(value: $model.settings.plantDensity, in: 0.1...1)
                    Text("\(Int(model.settings.plantDensity * 100)) %").font(.caption.monospacedDigit()).frame(width: 48, alignment: .trailing)
                }
                Toggle("Ground detail (grain, stones, rock layers)", isOn: $model.settings.groundDetail)
                Toggle("Leaves, needles and wind in the trees", isOn: $model.settings.treeDetail)
                Toggle("Sharp clouds", isOn: $model.settings.cloudDetail)
                Toggle("Road from close by (grain, cracks, rain rings)", isOn: $model.settings.roadDetail)
                Toggle("Dense grass beside the way", isOn: $model.settings.denseGrass)
                Toggle("Sun glitter and foam on water", isOn: $model.settings.waterShine)
                Toggle("Falling leaves in autumn, petals in spring", isOn: $model.settings.fallingLeaves)
                Toggle("Birds over the valley", isOn: $model.settings.birds)
                Toggle("Mist in the valleys in the morning", isOn: $model.settings.valleyMist)
                Toggle("Shadows of clouds on the land", isOn: $model.settings.cloudShadows)
                Toggle("Rainbow (weather: Sun and showers)", isOn: $model.settings.rainbow)
                Toggle("Aircraft with condensation trails", isOn: $model.settings.aircraft)
                Toggle("Balloons in the morning and evening", isOn: $model.settings.balloons)
                Toggle("Reeds along lake shores", isOn: $model.settings.reeds)
                Toggle("Boats on lakes", isOn: $model.settings.boats)
                Toggle("Cows and sheep move", isOn: $model.settings.movingHerds)
                Toggle("Butterflies and fireflies in summer", isOn: $model.settings.insects)
                Toggle("Bats at dusk", isOn: $model.settings.bats)
                Toggle("Seeds over the meadows", isOn: $model.settings.seeds)
                Toggle("Moths around the lamps in summer", isOn: $model.settings.moths)
                Toggle("Mountains glow at sunrise and sunset", isOn: $model.settings.alpineGlow)
                Toggle("Shooting stars", isOn: $model.settings.shootingStars)
                Toggle("Breath in the cold", isOn: $model.settings.coldBreath)
                Toggle("Wake behind the boats", isOn: $model.settings.boatWakes)
                Toggle("Oncoming cars", isOn: $model.settings.cars)
                Toggle("Trains and barriers", isOn: $model.settings.trains)
                Toggle("Hikers on paths and trails", isOn: $model.settings.hikers)
                Toggle("Dogs of the hikers", isOn: $model.settings.dogs)
                Toggle("Herons at the lakes", isOn: $model.settings.herons)
                Toggle("Marmots and chamois above the tree line", isOn: $model.settings.alpineAnimals)
                Toggle("Oncoming cyclists", isOn: $model.settings.cyclists)
                Toggle("Spray and snow behind cars", isOn: $model.settings.carSpray)
                Toggle("Turning wheels of cars, motorcycles, tractors", isOn: $model.settings.turningWheels)
                Toggle("Snow glints in the sun", isOn: $model.settings.snowGlints)
                Toggle("Icicles on houses in winter", isOn: $model.settings.icicles)
                Toggle("Snow slides off trees", isOn: $model.settings.snowSlides)
                Toggle("Snow drifts over the road", isOn: $model.settings.snowDrift)
                Toggle("Wheels throw up autumn leaves", isOn: $model.settings.leafWhirl)
                Toggle("Swans and ducks", isOn: $model.settings.waterBirds)
                Toggle("Rings of rain and fish on lakes", isOn: $model.settings.waterRings)
                Toggle("Water in the fountains", isOn: $model.settings.fountains)
                Toggle("Sprinklers on fields in summer", isOn: $model.settings.sprinklers)
                Toggle("Laundry beside houses", isOn: $model.settings.laundry)
                Toggle("Scarecrows on fields", isOn: $model.settings.scarecrows)
                Group {
                    SkyGroupToggles(settings: $model.settings.skyGroup)
                    AnimalGroupToggles(settings: $model.settings.animalGroup)
                    VillageGroupToggles(settings: $model.settings.villageGroup)
                    RoadGroupToggles(settings: $model.settings.roadGroup)
                    LandGroupToggles(settings: $model.settings.landGroup)
                }
                Toggle("People at the finish", isOn: $model.settings.spectators)
                Toggle("Flags at the finish", isOn: $model.settings.finishFlags)
                Toggle("Motorcycles", isOn: $model.settings.motorcycles)
                Toggle("Tractors", isOn: $model.settings.tractors)
                Toggle("Lights of aircraft at night", isOn: $model.settings.aircraftLights)
                Toggle("Burner flames of balloons", isOn: $model.settings.burnerFlames)
                Toggle("Light of cars on the road", isOn: $model.settings.carBeams)
                Toggle("Red warning lights on masts", isOn: $model.settings.warningLights)
                Toggle("Glow around lamps in fog", isOn: $model.settings.fogGlow)
                Toggle("Ring around the sun and the moon", isOn: $model.settings.skyHalo)
                Toggle("Path of the moon on water", isOn: $model.settings.moonPath)
                Toggle("Snow and cracks on frozen lakes", isOn: $model.settings.lakeIce)
                Toggle("Roe deer at dusk and dawn", isOn: $model.settings.deer)
                Toggle("The sun blinds", isOn: $model.settings.sunGlare)
                Toggle("Paragliders", isOn: $model.settings.paragliders)
                Toggle("Reeds move in the wind", isOn: $model.settings.reedsSway)
                Toggle("Snow settles while it snows", isOn: $model.settings.settlingSnow)
                Toggle("Smoke from chimneys when it is cold", isOn: $model.settings.chimneySmoke)
                Toggle("Stars, moon, lamps and bike light at night", isOn: $model.settings.nightLights)
                Toggle("Flip texture rows (test, if the ground colours do not match the shapes)", isOn: $model.settings.flipV)

                // What the parts of the picture cost on this device (about a minute and a half, the ride stands still; the result is in the report).
                Button(model.measureProgress.map { "Stop measuring (\(Int($0 * 100)) %)" } ?? "Measure the load of the graphics chip", systemImage: "gauge.with.needle") { scene.toggleMeasure() }
                    .font(.footnote)
                    .disabled(!model.pictureEffects)
                if !model.loadReport.isEmpty, model.measureProgress == nil {
                    Text(model.loadReport).font(.caption2.monospacedDigit()).textSelection(.enabled)
                }
                HStack {
                    Button(copied ? "Copied" : "Copy report", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = model.report
                        copied = true
                        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
                    }
                    Spacer()
                    Button("Clear tile and map cache", systemImage: "trash", role: .destructive) {
                        Task {
                            await scene.clearCache()
                            await refreshCacheSize(trim: false)
                        }
                    }
                }
                .font(.footnote)
                // Map data and elevation tiles stay on the device, so a course that has been ridden needs no network again.
                HStack {
                    Text("Cache limit").font(.caption)
                    Slider(value: $cacheLimitGigabytes, in: CachePolicy.gigabyteRange, step: 0.25) { editing in
                        if !editing { Task { await refreshCacheSize(trim: true) } }
                    }
                    Text(String(format: "%.2f GB", cacheLimitGigabytes)).font(.caption.monospacedDigit()).frame(width: 64, alignment: .trailing)
                }
                Text("In the cache: \(ByteCountFormatter.string(fromByteCount: Int64(cacheBytes), countStyle: .file)) of \(String(format: "%.2f", cacheLimitGigabytes)) GB. The least recently used files go first when it is full.")
                    .font(.caption2).foregroundStyle(.white.opacity(0.7))
            }
            .font(.footnote)
            .padding(12)
        }
        .task { await refreshCacheSize(trim: false) }
        .frame(maxHeight: maxHeight ?? .infinity)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
        .foregroundStyle(.white)
        .tint(.orange)
    }

    // MARK: Courses

    /// A real list in a sheet instead of a pop-up menu: a long menu does not scroll reliably on an iPhone held sideways.
    private var courseList: some View {
        NavigationStack {
            List {
                Section("Built-in") {
                    ForEach(BuiltInCourses.all) { course in
                        Button {
                            showsCourseList = false
                            Task { await loadBuiltIn(course.id, sport: course.sport) }
                        } label: {
                            Label(course.title, systemImage: course.sport == .running ? "figure.run" : "figure.outdoor.cycle")
                        }
                    }
                }
                if !courses.isEmpty {
                    Section("My courses") {
                        ForEach(courses) { course in
                            Button {
                                showsCourseList = false
                                load(title: course.title, points: course.points)
                            } label: {
                                Label(course.title, systemImage: "map")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Courses")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showsCourseList = false } } }
        }
        .presentationDetents([.large])
    }

    private func load(title: String, points: [GeoPoint]) {
        scene.setCourse(title: title, points: points)
    }

    private func loadBuiltIn(_ id: String, sport: Sport = .cycling) async {
        let liveSport: LiveSport = sport == .running ? .running : .cycling
        if model.sport != liveSport {
            model.sport = liveSport
            model.speedKmh = liveSport.defaultSpeed
            model.cadence = liveSport.defaultCadence
        }
        loadingCourse = true
        defer { loadingCourse = false }
        model.status = "Routing the course…"
        do {
            let course = try await PlaygroundCourses.builtIn(id: id)
            load(title: course.title, points: course.points)
        } catch {
            model.status = "Could not load the course"
            model.errorText = error.localizedDescription
        }
    }
}
