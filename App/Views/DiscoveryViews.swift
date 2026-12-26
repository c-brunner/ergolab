// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import SwiftData
import ErgoLabKit

// MARK: - Discovery (goal cards)

struct DiscoveryView: View {   // the Workout Library tab
    @AppStorage(SettingsKey.sport) private var sportRaw = Sport.cycling.rawValue
    private var sport: Sport { Sport(rawValue: sportRaw) ?? .cycling }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Sport", selection: $sportRaw) {
                    ForEach(Sport.allCases, id: \.rawValue) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .padding([.horizontal, .top])

                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16)], spacing: 16) {
                        ForEach(BuiltInWorkouts.browsableGoals(for: sport), id: \.self) { goal in
                            NavigationLink(value: goal) { GoalCard(goal: goal, sport: sport) }.buttonStyle(.plain)
                        }
                        NavigationLink { FavoritesView(sport: sport) } label: { FavoritesCard() }.buttonStyle(.plain)
                        NavigationLink { MyWorkoutsView(sport: sport) } label: { MyWorkoutsCard() }.buttonStyle(.plain)
                    }
                    .padding()
                }
            }
            .navigationTitle("Workout Library")
            .navigationDestination(for: WorkoutGoal.self) { WorkoutListView(goal: $0, sport: sport) }
        }
    }
}

struct GoalCard: View {
    let goal: WorkoutGoal
    var sport: Sport = .cycling
    var body: some View {
        let count = BuiltInWorkouts.workouts(for: goal, sport: sport).count
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(goal.title).font(.title2.weight(.semibold))
                Spacer()
                Image(systemName: goal.symbol).font(.title2).opacity(0.9)
            }
            Text(goal.tagline(for: sport)).font(.callout)
            Spacer(minLength: 0)
            Text("\(count) workouts").font(.caption.weight(.semibold)).opacity(0.85)
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .background(goal.gradient, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

// MARK: - Workout list

struct WorkoutListView: View {
    let goal: WorkoutGoal
    var sport: Sport = .cycling
    @Environment(ProfileStore.self) private var store
    @Query private var overrides: [BuiltInOverride]

    var body: some View {
        let profile = store.profile
        let ftp = profile.ftp
        List(BuiltInCatalog.workouts(for: goal, sport: sport, overrides: overrides)) { w in
            NavigationLink(value: w) {
                HStack(spacing: 14) {
                    WorkoutProfileView(workout: w, showsIncline: w.showsIncline).frame(width: 110, height: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(w.title).font(.headline)
                            FavoriteMark(isFavorite: profile.isFavorite(w.id))
                        }
                        HStack(spacing: 8) {
                            Label("\(w.estimatedKilocalories(profile: profile, ftp: ftp)) CAL", systemImage: "flame")
                            if overrides.contains(where: { $0.workoutID == w.id }) {
                                Label("Edited", systemImage: "pencil").foregroundStyle(Color.accentColor)
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    BoltRating(level: w.difficulty)
                }
            }
            .swipeActions(edge: .leading) { Favorites.swipeButton(w.id, store: store) }
        }
        .navigationTitle(goal.title)
        .navigationDestination(for: Workout.self) { BuiltInWorkoutDetail(workoutID: $0.id, ftp: ftp) }
    }
}

struct BoltRating: View {
    let level: Int
    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { i in
                Image(systemName: "bolt.fill").font(.caption2)
                    .foregroundStyle(i <= level ? Color.primary : Color.secondary.opacity(0.3))
            }
        }
        .accessibilityLabel("Difficulty \(level) of 5")
    }
}

// MARK: - Workout detail

struct WorkoutDetailView: View {
    let workout: Workout
    let ftp: Int
    /// The workout as it was written, with its loops. When it has none (or is `nil`) repeats are found in the
    /// flat segment list (`WorkoutItem.compress`), so the table shows loops as loops either way.
    var items: [WorkoutItem]? = nil
    /// Extra content above the stats (a course shows its map and settings here).
    var header: AnyView? = nil
    var showsSegments = true
    /// The route of a course, shown as a map during the ride.
    var coursePoints: [GeoPoint]? = nil
    @Environment(MachineConnection.self) private var bike
    @Environment(ProfileStore.self) private var store
    @State private var session: RideSession?

    private var profile: UserProfile { store.profile }
    private var running: Bool { workout.sport == .running }
    private var tableItems: [WorkoutItem] {
        if let items, items.contains(where: \.isLoop) { return items }
        return WorkoutItem.compress(workout.segments)
    }

    /// The ramp test is defined in absolute watts (see FTPTest), so it runs against a 100 W reference FTP.
    private var rideFTP: Int { workout.id == "test.ramp" ? FTPTest.referenceFTP : ftp }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let header { header }
                HStack {
                    stat("Duration", formatClock(workout.totalDuration))
                    stat("Energy", "\(workout.estimatedKilocalories(profile: profile, ftp: rideFTP)) CAL")
                    VStack { Text("Difficulty").font(.caption).foregroundStyle(.secondary); BoltRating(level: workout.difficulty) }
                        .frame(maxWidth: .infinity)
                }

                section("Course Intro") { Text(workout.summary).foregroundStyle(.secondary) }

                section("Course Plan") {
                    WorkoutProfileView(workout: workout, showsTargetLine: true, showsIncline: workout.showsIncline).frame(height: 220)
                    if showsSegments { SegmentTableView(entries: SegmentTable.entries(for: tableItems, sport: workout.sport, ftp: rideFTP,
                                                                   thresholdSpeedKmh: profile.thresholdSpeedKmh),
                                     running: running) }
                }
            }
            .padding()
            .frame(maxWidth: 720)                       // readable width on iPad and in landscape
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                session = RideSession(workout: workout, ftp: rideFTP, profile: profile, bike: bike, course: coursePoints)
            } label: {
                Text("GO").font(.title3.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .padding().background(.bar)
        }
        .navigationTitle(workout.title)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $session) { RideView(session: $0) }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack { Text(title).font(.caption).foregroundStyle(.secondary); Text(value).font(.title2.bold()) }
            .frame(maxWidth: .infinity)
    }
    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) { Text(title).font(.headline); content() }
    }
}

extension RideSession: Identifiable { nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) } }
