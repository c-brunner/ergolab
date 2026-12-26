// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import SwiftData
import ErgoLabKit

@main
struct ErgoLabApp: App {
    @AppStorage("appearance") private var appearance = AppearanceMode.system.rawValue

    var body: some Scene {
        WindowGroup {
            LaunchGate()
                .preferredColorScheme(AppearanceMode(rawValue: appearance)?.scheme)
        }
    }
}

/// Shows the splash screen as the very first frame and builds everything heavy (the SwiftData store,
/// the Bluetooth manager, the check for an unfinished ride) afterwards. Doing that work in the `App`
/// initialiser instead kept the static launch screen up for seconds, before the first frame existed.
struct LaunchGate: View {
    private struct Services {
        let container: ModelContainer
        let bike: MachineConnection
        let cloud: CloudSync
        let draft: RideDraft?
    }

    @State private var services: Services?
    @State private var failure: String?

    var body: some View {
        ZStack {
            if let services {
                RootView(recoverable: services.draft)
                    .environment(services.bike)
                    .environment(services.cloud)
                    .environment(ProfileStore.shared)
                    .modelContainer(services.container)
                    .transition(.opacity)
            } else if let failure {
                ContentUnavailableView("The ride database could not be opened", systemImage: "exclamationmark.triangle",
                                       description: Text(failure))
            } else {
                SplashView().transition(.opacity)
            }
        }
        .task {
            guard services == nil else { return }
            await Task.yield()                                   // let the splash screen be drawn first
            let started = ContinuousClock.now
            do {
                // The iCloud entitlement makes SwiftData switch on CloudKit sync by itself, which needs optional attributes
                // and no unique constraints. Sync is done with files (CloudSync), so CloudKit is switched off explicitly.
                let configuration = ModelConfiguration(cloudKitDatabase: .none)
                let container = try ModelContainer(for: RideRecord.self, CustomWorkout.self, BuiltInOverride.self, CustomCourse.self,
                                                   configurations: configuration)
                let bike = MachineConnection()
                let cloud = CloudSync(container: container)
                let draft = await Task.detached { RideDraftStore.load() }.value
                var recoverable: RideDraft?
                if let draft {
                    // A draft of a ride that is stored already is a leftover: drop it without asking.
                    let lo = draft.start.addingTimeInterval(-2), hi = draft.start.addingTimeInterval(2)
                    let starts = (try? ModelContext(container).fetch(FetchDescriptor<RideRecord>(
                        predicate: #Predicate { $0.start >= lo && $0.start <= hi })))?.map(\.start) ?? []
                    if !draft.isWorthSaving || draft.isAlreadySaved(inRidesStartingAt: starts) { RideDraftStore.clear() }
                    else { recoverable = draft }
                }
                // Never flash by: show the splash screen for at least 0.6 s.
                let remaining = Duration.milliseconds(600) - (ContinuousClock.now - started)
                if remaining > .zero { try? await Task.sleep(for: remaining) }
                withAnimation(.easeOut(duration: 0.3)) {
                    services = Services(container: container, bike: bike, cloud: cloud, draft: recoverable)
                }
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

struct RootView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(CloudSync.self) private var cloud
    @Environment(ProfileStore.self) private var profileStore
    @State private var recoverable: RideDraft?

    init(recoverable: RideDraft?) {
        _recoverable = State(initialValue: recoverable)
    }

    var body: some View {
        TabView {
            Tab("Home", systemImage: "house") { HomeView() }
            Tab("Workouts", systemImage: "circle.hexagongrid") { DiscoveryView() }
            Tab("Courses", systemImage: "map") { CourseLibraryView() }
            Tab("Reports", systemImage: "chart.bar") { ReportsView() }
            Tab("Devices", systemImage: "antenna.radiowaves.left.and.right") { DevicesView() }
            Tab("Me", systemImage: "person") { ProfileView() }
            Tab("Playground", systemImage: "cube.transparent") { PlaygroundView() }     // 3D live view spike, see Plans/live-view-plan.md
        }
        .tabViewStyle(.sidebarAdaptable)                 // top tabs / sidebar on iPad, bottom bar on iPhone
        .onChange(of: profileStore.profile) { _, _ in cloud.profileChanged() }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { cloud.requestSync() }  // files first, then the iCloud upload if enabled
        }
        .alert("Unfinished ride found", isPresented: Binding(get: { recoverable != nil },
                                                             set: { if !$0 { recoverable = nil } })) {
            Button("Save ride") { if let d = recoverable { recover(d) } }
            Button("Discard", role: .destructive) { RideDraftStore.clear() }
        } message: {
            if let d = recoverable {
                Text("\(d.workout.title), \(formatDuration(Double(d.samples.count))) recorded. The app closed before you finished. Save what was recorded?")
            }
        }
    }

    private func recover(_ draft: RideDraft) {
        // The ramp test runs against a 100 W reference; stats use the rider's real FTP.
        let ftp = profileStore.profile.ftp
        let stats = RideStats.from(recording: draft.recording, ftp: ftp, thresholdSpeedKmh: draft.thresholdSpeedKmh)
        context.insert(RideRecord(stats: stats, workoutTitle: draft.workout.title + " (recovered)",
                                  ftp: ftp, samples: draft.samples, sport: draft.workout.sport,
                                  thresholdSpeedKmh: draft.thresholdSpeedKmh ?? 0))
        context.saveLogged()
        RideDraftStore.clear()
        cloud.requestSync(force: true)
    }
}
