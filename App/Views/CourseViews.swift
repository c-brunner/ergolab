// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import SwiftData
import Charts
import MapKit
import UniformTypeIdentifiers
import ErgoLabKit

// MARK: - Library

/// The Course Library tab: the rider's courses for the chosen sport, a button to draw a new one and GPX import.
struct CourseLibraryView: View {
    @AppStorage(SettingsKey.sport) private var sportRaw = Sport.cycling.rawValue
    private var sport: Sport { Sport(rawValue: sportRaw) ?? .cycling }

    @Environment(\.modelContext) private var context
    @Environment(CloudSync.self) private var cloud
    @Environment(ProfileStore.self) private var store
    @Query(sort: \CustomCourse.createdAt, order: .reverse) private var allCourses: [CustomCourse]
    private var courses: [CustomCourse] { allCourses.filter { $0.sport == sport } }
    /// The built-in courses of this sport that the rider has not added yet (matched by title).
    private var suggestions: [BuiltInCourse] {
        let have = Set(allCourses.map(\.title))
        return BuiltInCourses.courses(for: sport).filter { !have.contains($0.title) }
    }

    @State private var creating = false
    @State private var importing = false
    @State private var importingBusy = false
    @State private var notice: String?
    @State private var addingBuiltIn: String?
    @State private var showsElevationSettings = false
    @State private var pendingRebuild: [CustomCourse] = []
    @State private var confirmsRebuild = false
    @State private var rebuilding: String?

    /// The built-in course that a saved course was made from (matched by title and sport).
    private func builtIn(for course: CustomCourse) -> BuiltInCourse? {
        BuiltInCourses.all.first { $0.title == course.title && $0.sport == course.sport }
    }
    /// The saved classics of this sport: runs follow the trails now, so their route can be built again.
    private var rebuildable: [CustomCourse] { courses.filter { builtIn(for: $0) != nil } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Sport", selection: $sportRaw) {
                    ForEach(Sport.allCases, id: \.rawValue) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
                }
                .pickerStyle(.segmented).padding([.horizontal, .top])

                List {
                    Section {
                        Label(sport == .running
                              ? "A course sets the treadmill incline from the route's climbs and descents."
                              : "A course changes your target power with the route's climbs and descents.",
                              systemImage: "info.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if courses.isEmpty {
                        ContentUnavailableView("No \(sport.title.lowercased()) courses yet", systemImage: "map",
                                               description: Text("Tap + to draw a route on the map or import a GPX file, or add one of the classics below."))
                    }
                    ForEach(courses, id: \.persistentModelID) { course in
                        NavigationLink(value: course) { CourseRow(course: course) }
                            .contextMenu {
                                if builtIn(for: course) != nil {
                                    Button("Rebuild route…", systemImage: "arrow.triangle.2.circlepath") { askRebuild([course]) }
                                }
                            }
                    }
                    .onDelete { offsets in
                        offsets.map { courses[$0] }.forEach(context.delete)
                        saveAndSync()
                    }
                    if !suggestions.isEmpty {
                        Section("Austria classics") {
                            ForEach(suggestions) { course in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(course.title).font(.headline)
                                        Text(course.region).font(.caption).foregroundStyle(.secondary)
                                        Text(course.summary).font(.footnote).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if addingBuiltIn == course.id {
                                        ProgressView()
                                    } else {
                                        Button("Add", systemImage: "plus.circle.fill") { Task { await add(course) } }
                                            .labelStyle(.iconOnly).font(.title2).buttonStyle(.borderless)
                                            .disabled(addingBuiltIn != nil)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Course Library")
            .navigationDestination(for: CustomCourse.self) { CourseDetailView(course: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Elevation settings", systemImage: "gearshape") { showsElevationSettings = true }
                }
                if !rebuildable.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Rebuild classics", systemImage: "arrow.triangle.2.circlepath") { askRebuild(rebuildable) }
                            .disabled(rebuilding != nil)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu("Add", systemImage: "plus") {
                        Button("Draw a route", systemImage: "scribble.variable") { creating = true }
                        Button("Import GPX file", systemImage: "square.and.arrow.down") { importing = true }
                    }
                }
            }
            .overlay {
                if let rebuilding {
                    ProgressView("Rebuilding \(rebuilding)…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .confirmationDialog(pendingRebuild.count == 1 ? "Rebuild \"\(pendingRebuild[0].title)\"?" : "Rebuild \(pendingRebuild.count) classics?",
                                isPresented: $confirmsRebuild, titleVisibility: .visible) {
                Button("Rebuild") { Task { await rebuild(pendingRebuild) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(sport == .running
                     ? "The route is laid out again between the waypoints on the trails and paths of OpenStreetMap (Apple Maps where there are none) and the heights are looked up again. Your settings for the course stay; anything you changed on the route is lost."
                     : "The route is laid out again between the waypoints with Apple Maps and the heights are looked up again. Your settings for the course stay; anything you changed on the route is lost.")
            }
            .overlay { if importingBusy { ProgressView("Importing…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
            .sheet(isPresented: $creating) { CourseBuilderView(sport: sport) }
            .sheet(isPresented: $showsElevationSettings) { ElevationSettingsView() }
            .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml, .xml]) { result in
                Task { await importGPX(result) }
            }
            .alert("Course", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("OK") { notice = nil }
            } message: { Text(notice ?? "") }
        }
    }

    private func askRebuild(_ list: [CustomCourse]) {
        pendingRebuild = list
        confirmsRebuild = true
    }

    /// Lays out the route of saved classics again with the current routing. A course that fails keeps its old route.
    private func rebuild(_ list: [CustomCourse]) async {
        var failed: [String] = []
        for course in list {
            guard let source = builtIn(for: course) else { continue }
            rebuilding = course.title
            do {
                let built = try await BuiltInCourseResolver.build(source)
                course.points = built.points
                course.legStarts = built.legStarts
                PlaygroundCourses.forget(id: source.id)
            } catch {
                failed.append("\(course.title): \(error.localizedDescription)")
            }
        }
        rebuilding = nil
        saveAndSync()
        notice = failed.isEmpty ? "\(list.count == 1 ? "The route was" : "\(list.count) routes were") rebuilt." : "Not rebuilt (the old route is kept):\n" + failed.joined(separator: "\n")
    }

    private func add(_ course: BuiltInCourse) async {
        addingBuiltIn = course.id
        defer { addingBuiltIn = nil }
        do {
            let built = try await BuiltInCourseResolver.build(course)
            context.insert(CustomCourse(title: course.title, sport: course.sport, points: built.points, legStarts: built.legStarts))
            saveAndSync()
        } catch {
            notice = error.localizedDescription
        }
    }

    private func importGPX(_ result: Result<URL, Error>) async {
        guard case .success(let url) = result else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let route = GpxDecoder.decode(data) else {
            notice = "That file has no route (a GPX track or route with at least two points is needed)."
            return
        }
        importingBusy = true
        defer { importingBusy = false }
        // Keep long recordings small: one point every 20 m is plenty for grades.
        var points = route.points.count > 1500 ? CourseMath.resample(route.points, spacing: 20) : route.points
        var message: String?
        if !points.allSatisfy({ $0.elevation != nil }) {
            do { points = try await CourseElevationService.addElevations(to: points.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }) }
            catch { message = "The file has no elevation and the lookup failed (\(error.localizedDescription)). The course was added as flat; open it to add elevation later." }
        }
        let name = route.name ?? url.deletingPathExtension().lastPathComponent
        context.insert(CustomCourse(title: name, sport: sport, points: points))
        saveAndSync()
        notice = message
    }

    /// Saves at once and brings the export folder and iCloud up to date (new and deleted courses must not wait for the next
    /// time the app opens).
    private func saveAndSync() {
        context.saveLogged()
        cloud.requestSync(force: true)
    }
}

private struct CourseRow: View {
    let course: CustomCourse

    var body: some View {
        HStack(spacing: 14) {
            CourseMapView(points: course.points, interactive: false)
                .frame(width: 110, height: 70)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(course.title).font(.headline)
                HStack(spacing: 10) {
                    Label(CourseFormat.distance(course.distanceMeters), systemImage: "arrow.left.and.right")
                    if course.hasElevation { Label(CourseFormat.height(course.ascentMeters), systemImage: "arrow.up.right") }
                    else { Label("flat", systemImage: "minus") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The route on a map, zoomed to fit, with start and end flags.
struct CourseMapView: View {
    let points: [GeoPoint]
    var interactive: Bool

    var body: some View {
        let coordinates = points.coordinates
        Map(initialPosition: coordinates.mapRect().map { .rect($0) } ?? .automatic,
            interactionModes: interactive ? .all : []) {
            if coordinates.count >= 2 { MapPolyline(coordinates: coordinates).stroke(.blue, lineWidth: 4) }
            if interactive, let first = coordinates.first { Marker("Start", systemImage: "flag.fill", coordinate: first).tint(.green) }
            if interactive, coordinates.count >= 2, let last = coordinates.last { Marker("End", systemImage: "flag.checkered", coordinate: last).tint(.red) }
        }
        .allowsHitTesting(interactive)
    }
}

// MARK: - Detail

/// A course: map, height profile, how it is run or ridden, and the usual workout screen with the plan and GO.
struct CourseDetailView: View {
    @Bindable var course: CustomCourse
    @Environment(\.modelContext) private var context
    @Environment(CloudSync.self) private var cloud
    @Environment(\.dismiss) private var dismiss
    @Environment(ProfileStore.self) private var store
    @State private var editing = false
    @State private var confirmDelete = false

    var body: some View {
        let profile = store.profile
        let workout = course.workout(profile: profile)
        // The segments of a course are listed one by one: no loop search over hundreds of them.
        WorkoutDetailView(workout: workout, ftp: profile.ftp, items: WorkoutItem.plain(workout.segments),
                          header: AnyView(CourseHeader(course: course, profile: profile)),
                          coursePoints: course.points)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu("More", systemImage: "ellipsis.circle") {
                        Button("Edit route", systemImage: "pencil") { editing = true }
                        Button("Delete course", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .sheet(isPresented: $editing) { CourseBuilderView(sport: course.sport, existing: course) }
            .confirmationDialog("Delete this course?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    context.delete(course)
                    context.saveLogged()
                    cloud.requestSync(force: true)
                    dismiss()
                }
            }
    }
}

private struct CourseHeader: View {
    @Bindable var course: CustomCourse
    let profile: UserProfile
    @Environment(\.modelContext) private var context
    @Environment(CloudSync.self) private var cloud
    @State private var syncTask: Task<Void, Never>?
    @State private var lookingUp = false
    @State private var lookupError: String?

    private var stats: CourseStats { CourseMath.stats(course.points) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            CourseMapView(points: course.points, interactive: true)
                .frame(height: 240)
                .clipShape(RoundedRectangle(cornerRadius: 14))

            HStack {
                stat("Distance", CourseFormat.distance(stats.distanceMeters))
                if stats.hasElevation {
                    stat("Climbing", CourseFormat.height(stats.ascentMeters))
                    stat("Descending", CourseFormat.height(stats.descentMeters))
                }
            }

            if stats.hasElevation {
                profileChart
                Text(String(format: "Steepest climb %.1f %%, steepest descent %.1f %%", stats.steepestClimbPercent, abs(stats.steepestDescentPercent)))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Label("This course has no elevation, so it is flat.", systemImage: "exclamationmark.triangle").font(.callout)
                    Button(lookingUp ? "Looking up…" : "Look up elevation") { Task { await lookUp() } }
                        .buttonStyle(.bordered).disabled(lookingUp)
                    if let lookupError { Text(lookupError).font(.caption).foregroundStyle(.red) }
                }
            }

            settings
            Divider()
        }
    }

    private var profileChart: some View {
        let data = CourseMath.profile(course.points)
        let low = data.map(\.elevation).min() ?? 0, high = data.map(\.elevation).max() ?? 1
        return Chart {
            ForEach(Array(data.enumerated()), id: \.offset) { _, point in
                AreaMark(x: .value("Distance", point.distance / 1000), yStart: .value("Base", low - 5), yEnd: .value("Height", point.elevation))
                    .foregroundStyle(Color.green.opacity(0.35))
                LineMark(x: .value("Distance", point.distance / 1000), y: .value("Height", point.elevation))
                    .foregroundStyle(Color.green)
            }
        }
        .chartYScale(domain: (low - 5)...(max(high, low + 20) + 5))
        .chartXAxisLabel("km")
        .chartYAxisLabel("m")
        .frame(height: 110)
    }

    @ViewBuilder private var settings: some View {
        let binding = Binding(get: { course.settings }, set: { course.settings = $0 })
        VStack(alignment: .leading, spacing: 8) {
            Text("How to \(course.sport == .running ? "run" : "ride") it").font(.headline)
                .onChange(of: course.settings) { scheduleSync() }
            if course.sport == .running {
                let kmh = RunMath.speedKmh(percent: binding.wrappedValue.runPercentThreshold, threshold: profile.thresholdSpeedKmh)
                Stepper(value: binding.runPercentThreshold, in: 50...130, step: 5) {
                    Text("Speed \(Int(binding.wrappedValue.runPercentThreshold)) % of threshold · \(String(format: "%.1f", kmh)) km/h"
                         + (RunMath.pace(speedKmh: kmh).map { " · \($0) /km" } ?? ""))
                }
                Text("The belt keeps this speed; the incline follows the route.").font(.caption).foregroundStyle(.secondary)
            } else {
                Stepper(value: binding.bikeFlatPercentFTP, in: 40...100, step: 5) {
                    Text("Effort on the flat \(Int(binding.wrappedValue.bikeFlatPercentFTP)) % FTP · \(Int((binding.wrappedValue.bikeFlatPercentFTP / 100 * Double(profile.ftp)).rounded())) W")
                }
                Stepper(value: binding.bikeFlatSpeedKmh, in: 15...45, step: 1) {
                    Text("Speed on the flat \(Int(binding.wrappedValue.bikeFlatSpeedKmh)) km/h")
                }
                Text("Climbs raise the target power, descents lower it (between 30 and 110 % of FTP), using your weight of \(Int(profile.weightKg)) kg. Climbs also take longer.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack { Text(title).font(.caption).foregroundStyle(.secondary); Text(value).font(.title3.bold()) }.frame(maxWidth: .infinity)
    }

    private func lookUp() async {
        lookingUp = true
        lookupError = nil
        defer { lookingUp = false }
        do {
            course.points = try await CourseElevationService.addElevations(to: course.points)
            context.saveLogged()
            cloud.requestSync(force: true)
        } catch { lookupError = error.localizedDescription }
    }

    /// A changed setting is saved and synced a few seconds after the last tap on a stepper.
    private func scheduleSync() {
        syncTask?.cancel()
        syncTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            context.saveLogged()
            cloud.requestSync(force: true)
        }
    }
}
