// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import SwiftData
import MapKit
import ErgoLabKit

/// Draws a course on the map. Tapping adds a point and the route to it follows trails, paths and streets: the paths of
/// OpenStreetMap (own router; running prefers trails, cycling cycleways and tracks) or Apple Maps directions (walking,
/// or cycling for a bike course), which keep to streets. Where no path is found, or no path exists, the section
/// can be drawn by hand or joined by a straight line. On save the height of every point is looked up online.
struct CourseBuilderView: View {
    let sport: Sport
    var existing: CustomCourse?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(CloudSync.self) private var cloud

    private enum Mode: String, CaseIterable { case tap = "Tap route", draw = "Draw by hand" }
    private struct Leg: Identifiable {
        let id = UUID()
        var coordinates: [CLLocationCoordinate2D]
    }

    @State private var title = ""
    @State private var start: CLLocationCoordinate2D?
    @State private var legs: [Leg] = []
    @State private var mode: Mode = .tap
    @State private var preference: RoutingPreference = .streets
    /// How the last leg was found ("Followed trails and paths" / "No trail found, used Apple Maps").
    @State private var note: String?
    @State private var camera: MapCameraPosition = .automatic
    @State private var drawing: [CLLocationCoordinate2D] = []
    @State private var busy = false
    @State private var unreachable: CLLocationCoordinate2D?
    @State private var saving = false
    @State private var saveError: String?
    @State private var showsSaveError = false
    @State private var loaded = false

    private var end: CLLocationCoordinate2D? { legs.last?.coordinates.last ?? start }
    private var routeCoordinates: [CLLocationCoordinate2D] { legs.flatMap(\.coordinates) }
    private var meters: Double { CourseMath.totalDistance(routeCoordinates.map(GeoPoint.init)) }
    private var canSave: Bool { !legs.isEmpty && !title.trimmingCharacters(in: .whitespaces).isEmpty && !saving }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).padding([.horizontal, .top])
                Picker("Routing", selection: $preference) {
                    ForEach(RoutingPreference.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).padding([.horizontal, .top], 8)
                .onChange(of: preference) { _, new in new.store(for: sport) }
                TextField("Course name", text: $title).textFieldStyle(.roundedBorder).padding([.horizontal, .top], 12)
                map
                    // An inset, not an overlay: the map then keeps the Apple Maps logo and "Legal" link above the banner.
                    .safeAreaInset(edge: .bottom, spacing: 0) { banner }
                    .padding(.top, 12)
            }
            .navigationTitle(existing == nil ? "New course" : "Edit course")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Undo", systemImage: "arrow.uturn.backward") { undo() }
                        .disabled(legs.isEmpty && start == nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else { Button("Save") { Task { await save(withoutElevation: false) } }.disabled(!canSave) }
                }
            }
            .alert("Elevation not available", isPresented: $showsSaveError) {
                Button("Save without elevation") { Task { await save(withoutElevation: true) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(saveError ?? "The lookup failed.") Without elevation the course is flat. You can add it later from the course screen.")
            }
        }
        .onAppear(perform: loadExisting)
    }

    // MARK: Map

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera, interactionModes: mode == .draw ? [] : .all) {
                ForEach(legs) { MapPolyline(coordinates: $0.coordinates).stroke(.blue, lineWidth: 5) }
                if drawing.count >= 2 { MapPolyline(coordinates: drawing).stroke(.orange, lineWidth: 5) }
                if let first = legs.first?.coordinates.first ?? start { Marker("Start", systemImage: "flag.fill", coordinate: first).tint(.green) }
                if !legs.isEmpty, let last = end { Marker("End", systemImage: "flag.checkered", coordinate: last).tint(.red) }
            }
            .onTapGesture { location in
                guard mode == .tap, !busy, let coordinate = proxy.convert(location, from: .local) else { return }
                Task { await add(coordinate) }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard mode == .draw, let coordinate = proxy.convert(value.location, from: .local) else { return }
                    if drawing.isEmpty, let end { drawing = [end] }                 // continue from the end of the route
                    if let last = drawing.last {
                        if CourseMath.distance(GeoPoint(last), GeoPoint(coordinate)) >= 8 { drawing.append(coordinate) }
                    } else { drawing = [coordinate] }
                }
                .onEnded { _ in finishDrawing() },
                     including: mode == .draw ? .all : .none)
        }
    }

    @ViewBuilder private var banner: some View {
        VStack(spacing: 8) {
            if let unreachable {
                Text("No path found to that point.").font(.subheadline.weight(.semibold))
                HStack {
                    Button("Straight line") { addLeg([end ?? unreachable, unreachable]); self.unreachable = nil }
                    Button("Draw by hand") { mode = .draw; self.unreachable = nil }
                    Button("Dismiss", role: .cancel) { self.unreachable = nil }
                }
                .buttonStyle(.bordered)
            } else {
                Text(hint).font(.footnote).foregroundStyle(.secondary)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            if !legs.isEmpty { Text(CourseFormat.distance(meters)).font(.headline).monospacedDigit() }
            if busy { ProgressView() }
        }
        .padding(12).frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }

    private var hint: String {
        if mode == .draw { return end == nil ? "Draw the first section with your finger." : "Draw the next section; it continues from the end of the route." }
        if end == nil { return "Tap the start of the course." }
        return preference == .trails ? "Tap the next point; the route follows trails and paths." : "Tap the next point; the route follows streets and paths."
    }

    // MARK: Editing

    private func add(_ coordinate: CLLocationCoordinate2D) async {
        guard let from = end else { start = coordinate; return }
        busy = true
        defer { busy = false }
        if let leg = await CourseRouting.routeLeg(from: from, to: coordinate, sport: sport, preference: preference) {
            addLeg(leg.coordinates)
            note = preference == .trails ? (leg.usedTrails ? "Followed trails and paths (OpenStreetMap)." : "No trail found there, used Apple Maps.") : nil
        } else {
            unreachable = coordinate
        }
    }

    private func addLeg(_ coordinates: [CLLocationCoordinate2D]) {
        guard coordinates.count >= 2 else { return }
        legs.append(Leg(coordinates: coordinates))
    }

    private func finishDrawing() {
        defer { drawing = [] }
        guard drawing.count >= 2 else { return }
        addLeg(drawing)
    }

    private func undo() {
        if !legs.isEmpty { legs.removeLast() } else { start = nil }
    }

    // MARK: Loading and saving

    private func loadExisting() {
        guard !loaded else { return }
        loaded = true
        preference = RoutingPreference.stored(for: sport)
        guard let existing else { return }
        title = existing.title
        let points = existing.points
        let starts = existing.legStarts.filter { $0 > 0 && $0 < points.count }
        let bounds = [0] + starts + [points.count]
        legs = zip(bounds, bounds.dropFirst()).compactMap { from, to in
            // Each leg also holds the last point of the one before, so the legs join up.
            let slice = Array(points[max(from - (from > 0 ? 1 : 0), 0)..<to]).coordinates
            return slice.count >= 2 ? Leg(coordinates: slice) : nil
        }
        if let rect = points.coordinates.mapRect() { camera = .rect(rect) }
    }

    private func save(withoutElevation: Bool) async {
        saving = true
        defer { saving = false }
        // Join the legs into one route and remember where each one starts.
        var points: [GeoPoint] = []
        var starts: [Int] = []
        for leg in legs {
            let legPoints = leg.coordinates.map(GeoPoint.init)
            if points.isEmpty { points = legPoints } else { starts.append(points.count); points += legPoints.dropFirst() }
        }
        if !withoutElevation {
            do { points = try await CourseElevationService.addElevations(to: points) }
            catch { saveError = error.localizedDescription; showsSaveError = true; return }
        }
        let name = title.trimmingCharacters(in: .whitespaces)
        if let existing {
            existing.title = name
            existing.points = points
            existing.legStarts = starts
        } else {
            context.insert(CustomCourse(title: name, sport: sport, points: points, legStarts: starts))
        }
        context.saveLogged()
        cloud.requestSync(force: true)
        dismiss()
    }
}
