// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import SwiftData
import ErgoLabKit

struct HomeView: View {
    @Environment(ProfileStore.self) private var store
    @AppStorage(SettingsKey.weeklyGoal) private var goalData = Data()
    @State private var editingGoal = false
    @Query(sort: \RideRecord.start, order: .reverse) private var rides: [RideRecord]
    @Query private var overrides: [BuiltInOverride]
    @AppStorage(SettingsKey.sport) private var sportRaw = Sport.cycling.rawValue
    private var sport: Sport { Sport(rawValue: sportRaw) ?? .cycling }

    private var goal: Binding<WeeklyGoal> {
        Binding(get: { (try? JSONDecoder().decode(WeeklyGoal.self, from: goalData)) ?? WeeklyGoal() },
                set: { goalData = (try? JSONEncoder().encode($0)) ?? Data() })
    }

    var body: some View {
        NavigationStack {
            let profile = store.profile
            let stats = rides.map(\.stats)                      // once per render, not once per use
            let weeklyGoal = goal.wrappedValue                   // decodes JSON: once per render
            let week = Reports.recentBuckets(stats, period: .week, count: 1).first
            let progress = WeeklyProgress.make(rides: stats, goal: weeklyGoal)
            let streak = WeeklyStreak.count(rides: stats, goal: weeklyGoal)
            let suggestion = WorkoutRecommender.suggest(rides: rides.prefix(30).map {
                .init(start: $0.start, duration: $0.duration, tss: $0.tss, workoutTitle: $0.workoutTitle)
            }, catalog: BuiltInCatalog.all(overrides: overrides).filter { $0.sport == sport })

            List {
                Section {
                    HomeHeader(name: profile.name, progress: progress, streak: streak) { editingGoal = true }
                }
                Section {
                    Picker("Sport", selection: $sportRaw) {
                        ForEach(Sport.allCases, id: \.rawValue) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                }
                if let s = suggestion {
                    Section("Suggested for you") {
                        NavigationLink {
                            BuiltInWorkoutDetail(workoutID: s.workout.id, ftp: profile.ftp)
                        } label: {
                            HStack(spacing: 14) {
                                WorkoutProfileView(workout: s.workout, showsIncline: s.workout.showsIncline).frame(width: 110, height: 52)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(s.workout.title).font(.headline)
                                    Text(s.reason).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                BoltRating(level: s.workout.difficulty)
                            }
                        }
                    }
                }
                Section("Favourites") {
                    FavoriteRows(ftp: profile.ftp, sport: sport, whenEmpty: .note)
                }
                Section("Quick start") {
                    if sport == .running {
                        NavigationLink("Free run") { WorkoutDetailView(workout: BuiltInWorkouts.freeRun, ftp: profile.ftp) }
                        NavigationLink("Threshold test: 30 minutes") { WorkoutDetailView(workout: ThresholdSpeedTest.workout(), ftp: profile.ftp) }
                    } else {
                        NavigationLink("Free ride") { WorkoutDetailView(workout: BuiltInWorkouts.freeRide, ftp: profile.ftp) }
                        NavigationLink("FTP test: 20 minutes") { WorkoutDetailView(workout: FTPTest.twentyMinuteWorkout(), ftp: profile.ftp) }
                        NavigationLink("FTP test: ramp") { WorkoutDetailView(workout: FTPTest.rampWorkout(), ftp: profile.ftp) }
                    }
                }
                Section("This week") {
                    LabeledContent("Rides", value: "\(week?.rides ?? 0)")
                    LabeledContent("Time", value: formatDuration(week?.duration ?? 0))
                    LabeledContent("Calories", value: "\(week?.calories ?? 0) kcal")
                }
                if let last = rides.first {
                    Section("Last ride") {
                        NavigationLink {
                            RideDetailView(ride: last)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(last.workoutTitle).font(.headline)
                                Text("\(last.start.formatted(date: .abbreviated, time: .shortened)) · \(formatDuration(last.duration))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Home")
            .sheet(isPresented: $editingGoal) { GoalEditor(goal: goal) }
        }
    }
}
