// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import UniformTypeIdentifiers
import SwiftData
import ErgoLabKit

// MARK: - Editing model

/// `Segment` has no identity, so the editor wraps it (List editing needs stable ids).
struct DraftSegment: Identifiable, Equatable {
    var id = UUID()
    var duration: Double        // seconds
    var start: Double           // % FTP
    var end: Double
    var isRamp: Bool
    var isFree: Bool
    var cadence: Int?           // suggested rpm, nil = none
    var incline: Double?        // treadmill incline in %, nil = level
    var distance: Double?       // metres: a distance segment (its `duration` is then the nominal time at the planned pace); nil = time

    init(_ s: Segment) {
        duration = s.duration
        start = s.startIntensity
        end = s.endIntensity
        isRamp = s.startIntensity != s.endIntensity
        isFree = s.mode == .free
        cadence = s.cadenceTarget
        incline = s.inclinePercent
        distance = s.distanceMeters
    }

    var segment: Segment {
        Segment(duration: duration, startIntensity: start, endIntensity: isRamp ? end : start,
                mode: isFree ? .free : .targeted, cadenceTarget: cadence, inclinePercent: incline, distanceMeters: distance)
    }

    /// Gives a distance segment the nominal time at its planned pace (after the distance, the intensity, the sport or the
    /// free choice changed). Time segments are left alone.
    mutating func retime(sport: Sport, threshold: Double) {
        guard let meters = distance else { return }
        duration = segment.withDistance(meters, sport: sport, thresholdSpeedKmh: threshold).duration
    }
}

/// One row of the editor: a plain segment, or a loop (children repeated `count` times; children may be
/// loops themselves).
struct DraftItem: Identifiable, Equatable {
    var id = UUID()
    var isLoop = false
    var count = 2
    var segment = DraftSegment(Segment(duration: 60, startIntensity: 100))   // when not a loop
    var children: [DraftItem] = []                                            // when a loop

    init(_ item: WorkoutItem) {
        switch item {
        case .segment(let s): segment = DraftSegment(s)
        case .loop(let c, let inner): isLoop = true; count = c; children = inner.map(DraftItem.init)
        }
    }

    var item: WorkoutItem {
        isLoop ? .loop(count: count, items: children.map(\.item)) : .segment(segment.segment)
    }

    /// A copy with fresh ids (a nested loop is copied with its children).
    var copy: DraftItem { DraftItem(item) }

    /// This item as the only child of a new loop.
    var wrappedInLoop: DraftItem { DraftItem(.loop(count: 2, items: [item])) }

    mutating func retime(sport: Sport, threshold: Double) {
        if isLoop {
            for i in children.indices { children[i].retime(sport: sport, threshold: threshold) }
        } else {
            segment.retime(sport: sport, threshold: threshold)
        }
    }

    /// Some segment inside ends by distance, so the duration is an estimate.
    var hasDistance: Bool { isLoop ? children.contains(where: \.hasDistance) : segment.distance != nil }

    /// Seconds of one pass, all repetitions included.
    var duration: Double {
        isLoop ? Double(count) * children.reduce(0) { $0 + $1.duration } : segment.duration
    }
}

// MARK: - What the editor is editing (bike or treadmill)

private struct EditorSportKey: EnvironmentKey { static let defaultValue = Sport.cycling }
private struct EditorThresholdKey: EnvironmentKey { static let defaultValue = 10.0 }
extension EnvironmentValues {
    fileprivate var editorSport: Sport {
        get { self[EditorSportKey.self] }
        set { self[EditorSportKey.self] = newValue }
    }
    fileprivate var editorThresholdSpeed: Double {
        get { self[EditorThresholdKey.self] }
        set { self[EditorThresholdKey.self] = newValue }
    }
}

// MARK: - Builder

struct WorkoutBuilderView: View {
    let existing: CustomWorkout?
    /// A built-in workout being edited (the original definition), and the rider's earlier changes to it, if any.
    let builtIn: Workout?
    let changes: BuiltInOverride?
    @Environment(\.modelContext) private var context
    @Environment(CloudSync.self) private var cloud
    @Environment(\.dismiss) private var dismiss
    @Environment(ProfileStore.self) private var store

    @State private var title: String
    @State private var drafts: [DraftItem]
    /// Fixed for existing and built-in workouts; chosen when a new one is started.
    @State private var sport: Sport
    @State private var confirmDiscard = false
    @State private var confirmRestore = false
    private let originalTitle: String
    private let originalItems: [WorkoutItem]

    init(existing: CustomWorkout? = nil, builtIn: Workout? = nil, changes: BuiltInOverride? = nil, sport: Sport = .cycling) {
        _sport = State(initialValue: existing?.sport ?? builtIn?.sport ?? sport)
        self.existing = existing
        self.builtIn = builtIn
        self.changes = changes
        let initial = existing?.items ?? changes?.items ?? builtIn.map { WorkoutItem.compress($0.segments) }
            ?? WorkoutItem.plain(SegmentPresets.warmup(minutes: 5))
        originalTitle = existing?.title ?? changes?.title ?? builtIn?.title ?? ""
        originalItems = initial
        _title = State(initialValue: originalTitle)
        _drafts = State(initialValue: initial.map(DraftItem.init))
    }

    private var items: [WorkoutItem] { drafts.map(\.item) }
    private var hasChanges: Bool { title != originalTitle || items != originalItems }
    private var segments: [Segment] { WorkoutItem.flatten(items) }
    private var issues: [String] {
        WorkoutItem.issues(items) + WorkoutValidation.issues(title: title, segments: segments)
    }

    var body: some View {
        let profile = store.profile
        let ftp = profile.ftp
        let preview = Workout(id: "preview", title: title, summary: "", goal: .endurance,
                              difficulty: WorkoutValidation.suggestedDifficulty(segments), segments: segments, sport: sport)
        let running = sport == .running

        NavigationStack {
            Form {
                Section("Name") { TextField(running ? "e.g. Tuesday intervals" : "e.g. Sunday tempo", text: $title) }

                if existing == nil && builtIn == nil {
                    Section("Sport") {
                        Picker("Sport", selection: $sport) {
                            ForEach(Sport.allCases, id: \.rawValue) { Label($0.title, systemImage: $0.symbol).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                Section("Preview") {
                    WorkoutProfileView(workout: preview, showsIncline: preview.showsIncline).frame(height: 120)
                    LabeledContent(preview.hasDistanceSegments ? "Duration (estimated)" : "Duration", value: formatDuration(preview.totalDuration))
                    if preview.isDistanceBased { LabeledContent("Distance", value: SegmentTable.distanceText(preview.totalDistance)) }
                    LabeledContent(running ? "Energy (at \(Int(profile.weightKg)) kg)" : "Energy (at \(ftp) W FTP)",
                                   value: "\(preview.estimatedKilocalories(profile: profile, ftp: ftp)) kcal")
                    LabeledContent("Difficulty") { BoltRating(level: preview.difficulty) }
                }

                Section {
                    ForEach($drafts) { $item in
                        ItemEditor(item: $item, depth: 1)
                            .contextMenu {
                                Button("Duplicate", systemImage: "plus.square.on.square") { duplicate(item.id) }
                                Button("Repeat in a loop", systemImage: "repeat") { wrap(item.id) }
                                if item.isLoop {
                                    Button("Dissolve loop", systemImage: "arrow.up.left.and.arrow.down.right") { dissolve(item.id) }
                                }
                            }
                    }
                        .onDelete { drafts.remove(atOffsets: $0) }
                        .onMove { drafts.move(fromOffsets: $0, toOffset: $1) }

                    Menu {
                        Button("Warm-up, 5 min") { add(SegmentPresets.warmup(minutes: 5)) }
                        Button("Steady, 10 min at 70 %") { add(SegmentPresets.steady(minutes: 10, percent: 70)) }
                        Divider()
                        Button("Interval loop, 5 × (30 s hard + 90 s easy)", systemImage: "repeat") {
                            drafts.append(DraftItem(.loop(count: 5, items: [
                                .segment(Segment(duration: 30, startIntensity: running ? 115 : 120)),
                                .segment(Segment(duration: 90, startIntensity: running ? 60 : 50))])))
                        }
                        Button("Own loop, 4 × 1 min (add segments inside)", systemImage: "repeat") {
                            drafts.append(DraftItem(.loop(count: 4, items: [.segment(Segment(duration: 60, startIntensity: 100))])))
                        }
                        Divider()
                        Button("Tempo block, 6 min at 85 %") { add(SegmentPresets.steady(minutes: 6, percent: 85)) }
                        Button(running ? "Steady by distance, 1 km at 85 %" : "Steady by distance, 5 km at 70 %") {
                            let base = Segment(duration: 60, startIntensity: running ? 85 : 70)
                            add([base.withDistance(running ? 1000 : 5000, sport: sport, thresholdSpeedKmh: profile.thresholdSpeedKmh)])
                        }
                        Button("Cool-down, 5 min") { add(SegmentPresets.cooldown(minutes: 5)) }
                        Button(running ? "Free run, 10 min" : "Free ride, 10 min") { add(SegmentPresets.free(minutes: 10)) }
                    } label: {
                        Label("Add segments", systemImage: "plus.circle")
                    }
                } header: {
                    Text("Segments")
                } footer: {
                    Text("Intensity is a percentage of your \(running ? "threshold pace (set under Me)" : "FTP"). Every segment ends after a time or after a distance; a distance segment moves on only while you move, and its time here is an estimate at the planned pace. A loop repeats its segments, e.g. 5 × (30 s hard + 90 s easy); loops can contain loops. Swipe to delete, tap Edit to reorder.")
                }

                if let builtIn, changes != nil {
                    Section {
                        Button("Restore original workout", role: .destructive) { confirmRestore = true }
                    } footer: {
                        Text("Your changes to “\(builtIn.title)” are removed and the original segments come back.")
                    }
                }

                if !issues.isEmpty {
                    Section {
                        ForEach(issues, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    }
                }
            }
            .navigationTitle(builtIn != nil ? "Edit built-in workout" : existing == nil ? "New workout" : "Edit workout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if hasChanges { confirmDiscard = true } else { dismiss() } }
                }
                ToolbarItem(placement: .primaryAction) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(!issues.isEmpty || !hasChanges) }
            }
            .confirmationDialog("Restore the original workout?", isPresented: $confirmRestore, titleVisibility: .visible) {
                Button("Restore original", role: .destructive) {
                    if let changes { context.delete(changes); context.saveLogged(); cloud.requestSync(force: true) }
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .interactiveDismissDisabled(hasChanges)
        }
        .environment(\.editorSport, sport)
        .environment(\.editorThresholdSpeed, profile.thresholdSpeedKmh)
        .onChange(of: sport) { _, new in                              // the nominal times of distance segments depend on the sport
            for i in drafts.indices { drafts[i].retime(sport: new, threshold: profile.thresholdSpeedKmh) }
        }
    }

    private func add(_ new: [Segment]) { drafts.append(contentsOf: new.map { DraftItem(.segment($0)) }) }

    private func duplicate(_ id: UUID) {
        guard let i = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts.insert(drafts[i].copy, at: i + 1)
    }

    private func wrap(_ id: UUID) {
        guard let i = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts[i] = drafts[i].wrappedInLoop
    }

    /// Replaces a loop by one copy of its contents.
    private func dissolve(_ id: UUID) {
        guard let i = drafts.firstIndex(where: { $0.id == id }), drafts[i].isLoop else { return }
        let children = drafts[i].children
        drafts.replaceSubrange(i...i, with: children)
    }

    private func save() {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let builtIn {
            // Back to what the original is: no changes needed.
            if name == builtIn.title, segments == builtIn.segments {
                if let changes { context.delete(changes) }
            } else if let changes {
                changes.title = name
                changes.items = items
            } else {
                context.insert(BuiltInOverride(workoutID: builtIn.id, title: name, items: items))
            }
            context.saveLogged()
            cloud.requestSync(force: true)
            dismiss()
            return
        }
        if let existing {
            existing.title = name
            existing.items = items
        } else {
            context.insert(CustomWorkout(title: name, segments: segments, items: items, sport: sport))
        }
        context.saveLogged()
        cloud.requestSync(force: true)
        dismiss()
    }
}

/// A plain segment, or a loop: a repeat count with its own list of segments and loops (recursive).
struct ItemEditor: View {
    @Binding var item: DraftItem
    let depth: Int
    @Environment(\.editorSport) private var sport

    var body: some View {
        if item.isLoop {
            VStack(alignment: .leading, spacing: 10) {
                Label(depth > 1 ? "Loop inside a loop" : "Loop", systemImage: "repeat")
                    .font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                Stepper(value: $item.count, in: WorkoutItem.loopCountRange) {
                    Text("Repeat  \(item.count) ×").monospacedDigit()
                }
                Text("One round: \(item.hasDistance ? "≈ " : "")\(formatDuration(roundDuration)), all rounds: \(item.hasDistance ? "≈ " : "")\(formatDuration(item.duration))")
                    .font(.footnote).foregroundStyle(.secondary)

                ForEach($item.children) { $child in
                    HStack(alignment: .top, spacing: 8) {
                        ItemEditor(item: $child, depth: depth + 1)
                        Menu {
                            Button("Move up", systemImage: "arrow.up") { move(child.id, by: -1) }
                            Button("Move down", systemImage: "arrow.down") { move(child.id, by: 1) }
                            Button("Duplicate", systemImage: "plus.square.on.square") { duplicate(child.id) }
                            if depth < WorkoutItem.maxDepth {
                                Button("Repeat in a loop", systemImage: "repeat") { wrap(child.id) }
                            }
                            Button("Remove", systemImage: "trash", role: .destructive) {
                                item.children.removeAll { $0.id == child.id }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Segment options")
                    }
                    .padding(8)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                }
                Menu {
                    Button("Hard, 30 s at \(sport == .running ? 115 : 120) %") { add(.segment(Segment(duration: 30, startIntensity: sport == .running ? 115 : 120))) }
                    Button("Easy, 90 s at \(sport == .running ? 60 : 50) %") { add(.segment(Segment(duration: 90, startIntensity: sport == .running ? 60 : 50))) }
                    Button("Steady, 60 s at 100 %") { add(.segment(Segment(duration: 60, startIntensity: 100))) }
                    if depth < WorkoutItem.maxDepth {
                        Divider()
                        Button("Loop inside this loop", systemImage: "repeat") {
                            add(.loop(count: 3, items: [.segment(Segment(duration: 30, startIntensity: 110)),
                                                        .segment(Segment(duration: 30, startIntensity: 50))]))
                        }
                    }
                } label: {
                    Label("Add to loop", systemImage: "plus")
                }
                .buttonStyle(.borderless)
            }
            .padding(.vertical, 4)
        } else {
            SegmentEditor(draft: $item.segment)
        }
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let i = item.children.firstIndex(where: { $0.id == id }) else { return }
        let j = i + offset
        guard item.children.indices.contains(j) else { return }
        item.children.swapAt(i, j)
    }

    private func duplicate(_ id: UUID) {
        guard let i = item.children.firstIndex(where: { $0.id == id }) else { return }
        item.children.insert(item.children[i].copy, at: i + 1)
    }

    private func wrap(_ id: UUID) {
        guard let i = item.children.firstIndex(where: { $0.id == id }) else { return }
        item.children[i] = item.children[i].wrappedInLoop
    }

    private var roundDuration: Double { item.children.reduce(0) { $0 + $1.duration } }
    private func add(_ new: WorkoutItem) { item.children.append(DraftItem(new)) }
}

struct SegmentEditor: View {
    @Binding var draft: DraftSegment
    @Environment(\.editorSport) private var sport
    @Environment(\.editorThresholdSpeed) private var threshold

    private var running: Bool { sport == .running }
    private var unit: String { running ? "% speed" : "% FTP" }

    /// "(5:30 /km)" next to a running intensity.
    private func speed(_ percent: Double) -> String {
        guard running, let pace = RunMath.pace(speedKmh: RunMath.speedKmh(percent: percent, threshold: threshold)) else { return "" }
        return " (\(pace) /km)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let seg = draft.segment
            Text(draft.isFree ? (running ? "Free run" : "Free ride") : seg.zone(for: sport).label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(draft.isFree ? Color.secondary : seg.zone(for: sport).color)

            Picker("Length", selection: Binding(get: { draft.distance != nil }, set: setByDistance)) {
                Text("Time").tag(false)
                Text("Distance").tag(true)
            }
            .pickerStyle(.segmented)
            if let meters = draft.distance {
                Stepper(value: Binding(get: { meters }, set: { draft.distance = $0; retime() }),
                        in: distanceStep...(running ? 50_000 : 200_000), step: distanceStep) {
                    Text("Distance  \(SegmentTable.distanceText(meters))  (≈ \(formatDuration(draft.duration)))").monospacedDigit()
                }
            } else {
                Stepper(value: $draft.duration, in: 10...3600, step: 10) {
                    Text("Duration  \(formatDuration(draft.duration))").monospacedDigit()
                }
            }
            Toggle(running ? "Free run (no target)" : "Free ride (no target)", isOn: $draft.isFree)
            if !running {
                Toggle("Suggest a cadence", isOn: Binding(get: { draft.cadence != nil },
                                                           set: { draft.cadence = $0 ? (draft.cadence ?? 90) : nil }))
                if let rpm = draft.cadence {
                    Stepper(value: Binding(get: { rpm }, set: { draft.cadence = $0 }), in: 40...140, step: 5) {
                        Text("Cadence  \(rpm) rpm").monospacedDigit()
                    }
                }
            }

            if !draft.isFree {
                Stepper(value: $draft.start, in: 20...200, step: 5) {
                    Text("\(draft.isRamp ? "Start" : "Intensity")  \(Int(draft.start)) \(unit)\(speed(draft.start))").monospacedDigit()
                }
                Toggle("Ramp", isOn: $draft.isRamp)
                if draft.isRamp {
                    Stepper(value: $draft.end, in: 20...200, step: 5) {
                        Text("End  \(Int(draft.end)) \(unit)\(speed(draft.end))").monospacedDigit()
                    }
                }
                if running {
                    Stepper(value: Binding(get: { draft.incline ?? 0 }, set: { draft.incline = $0 == 0 ? nil : $0 }),
                            in: TreadmillLimits.current.inclineRange(), step: 0.5) {
                        Text("Incline  \(String(format: "%.1f", draft.incline ?? 0)) %").monospacedDigit()
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .onChange(of: draft.start) { retime() }
        .onChange(of: draft.end) { retime() }
        .onChange(of: draft.isRamp) { retime() }
        .onChange(of: draft.isFree) { retime() }
    }

    /// Distance steps: 100 m on foot, 250 m on the bike.
    private var distanceStep: Double { running ? 100 : 250 }

    private func retime() { draft.retime(sport: sport, threshold: threshold) }

    private func setByDistance(_ byDistance: Bool) {
        if byDistance {
            draft.distance = NominalPace.meters(forSeconds: draft.duration, segment: draft.segment, sport: sport,
                                                thresholdSpeedKmh: threshold, step: distanceStep)
            retime()
        } else {
            draft.distance = nil                                          // keeps the nominal time as the duration
            draft.duration = min(max((draft.duration / 10).rounded() * 10, 10), 3600)
        }
    }
}
