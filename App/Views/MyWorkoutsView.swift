// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import UniformTypeIdentifiers
import SwiftData
import ErgoLabKit

struct MyWorkoutsCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("My workouts").font(.title.weight(.semibold))
            Text("Build your own intervals.").font(.callout)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        .background(LinearGradient(colors: [Color(red: 0.45, green: 0.30, blue: 0.85), Color(red: 0.65, green: 0.45, blue: 0.95)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

struct MyWorkoutsView: View {
    /// Cycling and running keep separate lists: only the workouts of this sport are shown, and new ones are made for it.
    let sport: Sport
    @Environment(\.modelContext) private var context
    @Environment(CloudSync.self) private var cloud
    @Query(sort: \CustomWorkout.createdAt, order: .reverse) private var allItems: [CustomWorkout]
    private var items: [CustomWorkout] { allItems.filter { $0.sport == sport } }
    @Environment(ProfileStore.self) private var store

    private struct EditTarget: Identifiable { let id = UUID(); let item: CustomWorkout }
    @State private var editing: EditTarget?
    @State private var creating = false
    @State private var importing = false
    @State private var importError: String?
    @State private var importNotice: String?
    @State private var importingRide = false
    @State private var rideToImport: ImportedRide?

    var body: some View {
        let profile = store.profile
        let ftp = profile.ftp
        List {
            if items.isEmpty {
                ContentUnavailableView("No \(sport.title.lowercased()) workouts yet", systemImage: "slider.horizontal.3",
                                       description: Text("Tap + to build your first one."))
            }
            ForEach(items, id: \.persistentModelID) { item in
                let w = item.workout
                NavigationLink {
                    CustomWorkoutDetail(item: item, ftp: ftp)
                } label: {
                    HStack(spacing: 14) {
                        WorkoutProfileView(workout: w, showsIncline: w.showsIncline).frame(width: 110, height: 52)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(item.title).font(.headline)
                                FavoriteMark(isFavorite: profile.isFavorite(w.id))
                            }
                            Label(formatDuration(w.totalDuration), systemImage: w.sport.symbol).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        BoltRating(level: w.difficulty)
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button("Delete", role: .destructive) { delete(item) }
                }
                .swipeActions(edge: .leading) {
                    Favorites.swipeButton(w.id, store: store)
                    Button("Edit", systemImage: "pencil") { editing = EditTarget(item: item) }.tint(.blue)
                }
                .contextMenu {
                    Button(profile.isFavorite(w.id) ? "Remove from favourites" : "Add to favourites",
                           systemImage: profile.isFavorite(w.id) ? "star.slash" : "star") {
                        Favorites.toggle(w.id, in: store)
                    }
                    Button("Edit", systemImage: "pencil") { editing = EditTarget(item: item) }
                    Button("Duplicate", systemImage: "plus.square.on.square") { duplicate(item) }
                    Button("Delete", systemImage: "trash", role: .destructive) { delete(item) }
                }
            }
        }
        .navigationTitle(sport == .running ? "My running workouts" : "My cycling workouts")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { creating = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New workout")
            }
            if sport == .cycling {                                   // .zwo workout files are power workouts
                ToolbarItem(placement: .secondaryAction) {
                    Button("Import workout file (.zwo)", systemImage: "square.and.arrow.down") { importing = true }
                }
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("Import activity file (FIT, TCX)…", systemImage: "figure.outdoor.cycle") { importingRide = true }
            }
        }
        .fileImporter(isPresented: $importingRide, allowedContentTypes: [.item]) { result in importRide(result) }
        .sheet(item: $rideToImport) { RideImportView(ride: $0, ftp: ftp, thresholdSpeedKmh: store.profile.thresholdSpeedKmh) { title, segments, sport in
            context.insert(CustomWorkout(title: title, segments: segments, items: loopedItems(segments), sport: sport))
            context.saveLogged()
            cloud.requestSync(force: true)
            if sport != self.sport {
                importNotice = "It is a \(sport.title.lowercased()) workout, so you find it under My \(sport.title.lowercased()) workouts. Switch the sport at the top of Workouts or Home to see it."
            }
        } }
        .alert("Workout added", isPresented: Binding(get: { importNotice != nil }, set: { if !$0 { importNotice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(importNotice ?? "") }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [UTType(filenameExtension: "zwo") ?? .xml, .xml],
                      allowsMultipleSelection: true) { result in importWorkouts(result) }
        .alert("Import failed", isPresented: Binding(get: { importError != nil },
                                                     set: { if !$0 { importError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(importError ?? "") }
        .sheet(isPresented: $creating) { WorkoutBuilderView(sport: sport) }
        .sheet(item: $editing) { WorkoutBuilderView(existing: $0.item) }
    }

    /// Deleting is passed on to iCloud and the other devices by the next sync, which starts right away.
    private func delete(_ item: CustomWorkout) {
        if store.profile.isFavorite(item.workout.id) {
            store.update { $0.setFavorite(item.workout.id, false) }
        }
        context.delete(item)
        context.saveLogged()
        cloud.requestSync(force: true)
    }

    private func duplicate(_ item: CustomWorkout) {
        context.insert(CustomWorkout(title: item.title + " copy", segments: item.segments, items: item.items, sport: item.sport))
        context.saveLogged()
        cloud.requestSync(force: true)
    }

    /// FIT, TCX, or a .zip / .gz of one, as exported by other training apps and sports watches.
    private func importRide(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try ArchiveReader.activityData(from: try Data(contentsOf: url))
            let activity = data.dropFirst(8).starts(with: Array(".FIT".utf8))
                ? try FitDecoder.decode(data) : try TcxDecoder.decode(data)
            if activity.isRun {
                guard activity.hasSpeed else { throw RideImportError.noSpeed }
            } else {
                guard activity.hasPower else { throw RideImportError.noPower }
            }
            let name = url.deletingPathExtension().deletingPathExtension().lastPathComponent
            rideToImport = ImportedRide(activity: activity, suggestedTitle: name)
        } catch {
            importError = error.localizedDescription
        }
    }

    /// Repeated parts of an imported workout become loops, so they are easy to edit; `nil` when there are none.
    private func loopedItems(_ segments: [Segment]) -> [WorkoutItem]? {
        let items = WorkoutItem.compress(segments)
        return items.contains { $0.isLoop } ? items : nil
    }

    private func importWorkouts(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else {
            if case .failure(let e) = result { importError = e.localizedDescription }
            return
        }
        var problems: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let r = try ZwoImporter.parse(try Data(contentsOf: url))
                let issues = WorkoutValidation.issues(title: r.title, segments: r.segments)
                if let first = issues.first { problems.append("\(url.lastPathComponent): \(first)"); continue }
                context.insert(CustomWorkout(title: r.title, segments: r.segments, items: loopedItems(r.segments)))
            } catch {
                problems.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        context.saveLogged()
        cloud.requestSync(force: true)
        if !problems.isEmpty { importError = problems.joined(separator: "\n") }
    }
}

/// Detail screen of one of the rider's own workouts, with an Edit button. The workout is read from the
/// model on every redraw, so changes made in the editor show up here as soon as they are saved.
struct CustomWorkoutDetail: View {
    let item: CustomWorkout
    let ftp: Int
    @State private var editing = false

    var body: some View {
        WorkoutDetailView(workout: item.workout, ftp: ftp, items: item.items)
            .toolbar {
                ToolbarItem(placement: .primaryAction) { Button("Edit") { editing = true } }
                ToolbarItem(placement: .primaryAction) { FavoriteButton(workoutID: item.workout.id) }
            }
            .sheet(isPresented: $editing) { WorkoutBuilderView(existing: item) }
    }
}


/// Detail screen of a built-in workout, with the rider's changes applied. The menu edits it or, when it has
/// been changed, brings the original back. Everything is read from the stored changes on each redraw.
struct BuiltInWorkoutDetail: View {
    let workoutID: String
    let ftp: Int
    @Query private var overrides: [BuiltInOverride]
    @Environment(\.modelContext) private var context
    @Environment(CloudSync.self) private var cloud
    @State private var editing = false
    @State private var confirmRestore = false

    var body: some View {
        if let base = BuiltInCatalog.original(id: workoutID) {
            let changes = overrides.first { $0.workoutID == workoutID }
            WorkoutDetailView(workout: changes?.applied(to: base) ?? base, ftp: ftp, items: changes?.items)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) { FavoriteButton(workoutID: workoutID) }
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("Edit workout", systemImage: "pencil") { editing = true }
                            if changes != nil {
                                Button("Restore original", systemImage: "arrow.uturn.backward", role: .destructive) { confirmRestore = true }
                            }
                        } label: { Image(systemName: "ellipsis.circle") }
                    }
                }
                .sheet(isPresented: $editing) { WorkoutBuilderView(builtIn: base, changes: changes) }
                .confirmationDialog("Restore the original workout?", isPresented: $confirmRestore, titleVisibility: .visible) {
                    Button("Restore original", role: .destructive) {
                        if let changes { context.delete(changes); context.saveLogged(); cloud.requestSync(force: true) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Your changes to this workout are removed.")
                }
        } else {
            ContentUnavailableView("Workout not found", systemImage: "questionmark.circle")
        }
    }
}
