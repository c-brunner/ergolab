// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import SwiftData
import ErgoLabKit

struct ProfileView: View {
    @Environment(ProfileStore.self) private var store
    @AppStorage(RideSounds.enabledKey) private var rideSounds = true
    @AppStorage("appearance") private var appearance = AppearanceMode.system.rawValue

    private enum Field { case name, weight, height, ftp, speed, maxHeartRate }
    @FocusState private var focus: Field?
    /// The profile as it was when the field got the focus, so "Cancel" can put it back.
    @State private var beforeEditing: UserProfile?
    /// Threshold pace as typed ("5:30"); the profile stores the matching speed.
    @State private var paceText = ""

    /// Birthday (for the age) and, once set, the age.
    @ViewBuilder private func birthdayRows(_ profile: Binding<UserProfile>) -> some View {
        if let birthday = profile.wrappedValue.birthday {
            DatePicker("Birthday",
                       selection: Binding(get: { Birthday.local(from: birthday) },
                                          set: { profile.wrappedValue.birthday = Birthday.stored(from: $0) }),
                       in: ...Date.now, displayedComponents: .date)
            if let age = profile.wrappedValue.age() { LabeledContent("Age", value: "\(age)") }
            Button("Remove birthday", role: .destructive) { profile.wrappedValue.birthday = nil }
        } else {
            Button("Add birthday") {
                let thirtyYearsAgo = Calendar.current.date(byAdding: .year, value: -30, to: .now) ?? .now
                profile.wrappedValue.birthday = Birthday.stored(from: thirtyYearsAgo)
            }
        }
    }

    /// Maximum heart rate (own value or calculated from the age) and the zones the ride screen colours by.
    private func heartRateSection(_ profile: Binding<UserProfile>) -> some View {
        let p = profile.wrappedValue
        let maxHR = p.effectiveMaxHeartRate()
        let estimate = p.estimatedMaxHeartRate()
        return Section {
            LabeledContent("Maximum heart rate (bpm)") {
                TextField("bpm", value: Binding(get: { maxHR },
                                                set: { v in
                                                    let value = v.clamped(to: HeartRate.allowedMax)
                                                    profile.wrappedValue.maxHeartRate = value == estimate ? nil : value
                                                }),
                          format: .number)
                    .focused($focus, equals: .maxHeartRate)
                    .multilineTextAlignment(.trailing).keyboardType(.numberPad)
            }
            if p.maxHeartRate != nil {
                Button(estimate.map { "Use the calculated value (\($0) bpm)" } ?? "Use the default (\(HeartRate.defaultMax) bpm)") {
                    profile.wrappedValue.maxHeartRate = nil
                }
            }
            ForEach(HeartRateZone.allCases, id: \.self) { zone in
                let r = zone.bpmRange(maxHeartRate: maxHR)
                HStack {
                    Circle().fill(zone.color).frame(width: 12, height: 12)
                    Text(zone.label)
                    Spacer()
                    Text(zone == .zone5 ? "\(r.lowerBound)+ bpm" : "\(r.lowerBound)–\(r.upperBound) bpm")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
        } header: {
            Text("Heart rate")
        } footer: {
            Text(p.maxHeartRate != nil
                 ? "Your own maximum. The ride screen colours your heart rate by these zones."
                 : estimate != nil
                     ? "Calculated from your age (208 − 0.7 × age). Enter your own value if you know it from a test. The ride screen colours your heart rate by these zones."
                     : "Add your birthday to calculate it, or enter your own value. Until then \(HeartRate.defaultMax) bpm is used. The ride screen colours your heart rate by these zones.")
        }
    }

    private func syncPaceText() {
        paceText = RunMath.pace(speedKmh: store.profile.thresholdSpeedKmh) ?? ""
    }

    var body: some View {
        let binding = Binding(get: { store.profile }, set: { store.set($0) })
        NavigationStack {
            Form {
                Section("Profile") {
                    TextField("Name", text: binding.name)
                        .focused($focus, equals: .name)
                        .submitLabel(.done)
                        .onSubmit { focus = nil }
                    LabeledContent("Weight (kg)") {
                        TextField("kg", value: binding.weightKg, format: .number)
                            .focused($focus, equals: .weight)
                            .multilineTextAlignment(.trailing).keyboardType(.decimalPad)
                    }
                    LabeledContent("Height (cm)") {
                        TextField("cm", value: binding.heightCm, format: .number)
                            .focused($focus, equals: .height)
                            .multilineTextAlignment(.trailing).keyboardType(.decimalPad)
                    }
                    birthdayRows(binding)
                    LabeledContent("FTP (W)") {
                        TextField("W", value: binding.ftp, format: .number)
                            .focused($focus, equals: .ftp)
                            .multilineTextAlignment(.trailing).keyboardType(.numberPad)
                    }
                    LabeledContent("Threshold pace (min/km)") {
                        TextField("m:ss", text: $paceText)
                            .focused($focus, equals: .speed)
                            .multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation)
                    }
                    LabeledContent("Threshold speed", value: String(format: "%.1f km/h", binding.wrappedValue.thresholdSpeedKmh))
                        .foregroundStyle(.secondary)
                    LabeledContent("BMI", value: binding.wrappedValue.bmi.formatted(.number.precision(.fractionLength(1))))
                    LabeledContent("W/kg", value: binding.wrappedValue.wattsPerKg.formatted(.number.precision(.fractionLength(2))))
                }
                heartRateSection(binding)
                Section {
                    Toggle("Workout sounds", isOn: $rideSounds)
                } header: { Text("Sounds") } footer: {
                    Text("A tick for each second of the count-in, a rising chord at GO and a chime when a workout ends by itself. They play over your music and ignore the silent switch.")
                }
                Section("Appearance") {
                    Picker("Theme", selection: $appearance) {
                        ForEach(AppearanceMode.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                }
                Section { CloudBackupView() } header: { Text("iCloud") } footer: {
                    Text("Rides (FIT and data files), custom workouts and your profile are always saved as files on this device first. With sync on, they are copied to the “ErgoLab” folder in iCloud Drive when the app opens, after each ride and every 15 minutes. Rides and workouts that iCloud has but this device lacks (for example on a new device) are restored automatically, and deleting a ride or workout here deletes it in iCloud and on your other devices too. Your profile (name, weight, height, FTP, threshold pace and favourites) syncs both ways: the most recent change wins, so edit it on one device at a time and let it sync (a few seconds) before editing on the other. Machines, sensors and their settings (Devices tab) stay on each device.") }
                Section { NavigationLink("Credits and licences") { CreditsView() } }
            }
            .navigationTitle("Me")
            .scrollDismissesKeyboard(.interactively)
            .onAppear { syncPaceText() }
            .onChange(of: store.profile) { _, _ in if focus != .speed { syncPaceText() } }
            .onChange(of: paceText) { _, text in
                guard focus == .speed, let speed = RunMath.speedKmh(paceText: text) else { return }
                store.update { $0.thresholdSpeedKmh = speed }
            }
            .onChange(of: focus) { old, new in
                if old == .speed { syncPaceText() }
                // Remember the profile when editing starts; moving between fields keeps the first snapshot.
                if old == nil, new != nil { beforeEditing = store.profile }
                if new == nil { beforeEditing = nil }
            }
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Button("Cancel", role: .cancel) {
                        let original = beforeEditing
                        focus = nil                       // the field commits its text while losing the focus ...
                        Task { @MainActor in              // ... so the old values go back one step later
                            if let original { store.set(original) }
                        }
                    }
                    Spacer()
                    Button("Done") { focus = nil }.bold()
                }
            }
        }
    }
}
