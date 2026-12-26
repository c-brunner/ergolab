// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import SwiftData
import ErgoLabKit

/// Favourites live in the profile (`UserProfile.favorites`), so they are saved and restored with it.
@MainActor
enum Favorites {
    static func contains(_ id: String, in store: ProfileStore) -> Bool { store.profile.isFavorite(id) }

    static func toggle(_ id: String, in store: ProfileStore) {
        store.update { $0.setFavorite(id, !$0.isFavorite(id)) }
    }

    /// Leading swipe action for list rows.
    @ViewBuilder static func swipeButton(_ id: String, store: ProfileStore) -> some View {
        let on = contains(id, in: store)
        Button(on ? "Unfavourite" : "Favourite", systemImage: on ? "star.slash" : "star.fill") {
            toggle(id, in: store)
        }
        .tint(.yellow)
    }
}

/// Star button for toolbars of workout detail screens.
struct FavoriteButton: View {
    let workoutID: String
    @Environment(ProfileStore.self) private var store

    var body: some View {
        let on = Favorites.contains(workoutID, in: store)
        Button {
            Favorites.toggle(workoutID, in: store)
        } label: {
            Image(systemName: on ? "star.fill" : "star").foregroundStyle(on ? Color.yellow : Color.accentColor)
        }
        .accessibilityLabel(on ? "Remove from favourites" : "Add to favourites")
    }
}

/// Small star shown in list rows of favourite workouts.
struct FavoriteMark: View {
    let isFavorite: Bool
    var body: some View {
        if isFavorite {
            Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow).accessibilityLabel("Favourite")
        }
    }
}

/// The favourite workouts, built-in and custom, as navigation rows (for a `List`).
struct FavoriteRows: View {
    enum EmptyStyle { case page, note }
    let ftp: Int
    /// Only the workouts of this sport are listed: cycling and running keep separate favourites.
    let sport: Sport
    let whenEmpty: EmptyStyle
    @Environment(ProfileStore.self) private var store
    @Query private var overrides: [BuiltInOverride]
    @Query(sort: \CustomWorkout.createdAt, order: .reverse) private var customs: [CustomWorkout]

    private var builtIns: [Workout] {
        let profile = store.profile
        return BuiltInCatalog.all(overrides: overrides).filter { $0.sport == sport && profile.isFavorite($0.id) }
    }

    private var ownWorkouts: [CustomWorkout] {
        let profile = store.profile
        return customs.filter { $0.workout.sport == sport && profile.isFavorite($0.workout.id) }
    }

    var body: some View {
        if builtIns.isEmpty && ownWorkouts.isEmpty {
            switch whenEmpty {
            case .page:
                ContentUnavailableView("No favourites yet", systemImage: "star",
                                       description: Text("Tap the star on a workout, or swipe a workout to the right, to keep it here."))
            case .note:
                Text("Star a workout to find it here.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        ForEach(builtIns) { w in
            NavigationLink { BuiltInWorkoutDetail(workoutID: w.id, ftp: ftp) } label: { row(w, own: false) }
                .swipeActions(edge: .leading) { Favorites.swipeButton(w.id, store: store) }
        }
        ForEach(ownWorkouts, id: \.persistentModelID) { item in
            let w = item.workout
            NavigationLink { CustomWorkoutDetail(item: item, ftp: ftp) } label: { row(w, own: true) }
                .swipeActions(edge: .leading) { Favorites.swipeButton(w.id, store: store) }
        }
    }

    private func row(_ w: Workout, own: Bool) -> some View {
        HStack(spacing: 14) {
            WorkoutProfileView(workout: w, showsIncline: w.showsIncline).frame(width: 110, height: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(w.title).font(.headline)
                Text("\(formatDuration(w.totalDuration)) · \(own ? "My workout" : w.goal.title)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            BoltRating(level: w.difficulty)
        }
    }
}

struct FavoritesView: View {
    let sport: Sport
    @Environment(ProfileStore.self) private var store

    var body: some View {
        List { FavoriteRows(ftp: store.profile.ftp, sport: sport, whenEmpty: .page) }
        .navigationTitle(sport == .running ? "Running favourites" : "Cycling favourites")
    }
}

struct FavoritesCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Favourites").font(.title.weight(.semibold))
                Spacer()
                Image(systemName: "star.fill").font(.title2)
            }
            Text("Your starred workouts.").font(.callout)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        .background(LinearGradient(colors: [Color(red: 0.95, green: 0.65, blue: 0.10), Color(red: 0.95, green: 0.45, blue: 0.20)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
