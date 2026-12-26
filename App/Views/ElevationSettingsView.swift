// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import ErgoLabKit

/// Courses > gear: where the heights of a course come from and how many points are looked up.
struct ElevationSettingsView: View {
    @AppStorage(ElevationSettings.storageKey) private var data = Data()
    @State private var apiKey = ""
    @State private var testResult: String?
    @State private var testing = false
    @Environment(\.dismiss) private var dismiss

    private var settings: ElevationSettings { ElevationSettings.load(from: data) }

    private func change(_ edit: (inout ElevationSettings) -> Void) {
        var s = ElevationSettings.load(from: data)
        edit(&s)
        data = s.normalized.encoded()
        testResult = nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Service", selection: Binding(get: { settings.service }, set: { v in change { $0.service = v } })) {
                        Text("Open-Meteo (free)").tag(ElevationSettings.Service.openMeteoFree)
                        Text("Open Topo Data (free)").tag(ElevationSettings.Service.openTopoData)
                        Text("Open-Meteo (API key)").tag(ElevationSettings.Service.openMeteoKey)
                        Text("Own address").tag(ElevationSettings.Service.custom)
                    }
                    if settings.service == .openTopoData {
                        Picker("Dataset", selection: Binding(get: { settings.dataset }, set: { v in change { $0.dataset = v } })) {
                            ForEach(ElevationSettings.Dataset.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                    if settings.service == .openMeteoKey {
                        SecureField("API key", text: $apiKey)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onChange(of: apiKey) { _, v in SecretStore.write(v.trimmingCharacters(in: .whitespacesAndNewlines), account: SecretStore.elevationKey); testResult = nil }
                    }
                    if settings.service == .custom {
                        TextField("https://…/v1/elevation", text: Binding(get: { settings.customURL }, set: { v in change { $0.customURL = v } }))
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    }
                } header: { Text("Service") } footer: {
                    Text(footerText)
                }

                Section {
                    Stepper(value: Binding(get: { settings.spacingMeters }, set: { v in change { $0.spacingMeters = v } }),
                            in: ElevationSettings.spacingRange, step: 25) {
                        Text("A point every \(Int(settings.spacingMeters)) m").monospacedDigit()
                    }
                    Stepper(value: Binding(get: { settings.maxPoints }, set: { v in change { $0.maxPoints = v } }),
                            in: ElevationSettings.maxPointsRange, step: 50) {
                        Text("At most \(settings.maxPoints) points per course").monospacedDigit()
                    }
                } header: { Text("Detail") } footer: {
                    Text("Every point is one call against the service's limits. Fewer points save calls; more points follow steep, winding climbs more closely. Heights between points are interpolated. Lookups already made are kept on this device and are not repeated.")
                }

                Section {
                    Button(testing ? "Testing…" : "Test the service") { Task { await test() } }.disabled(testing)
                    if let testResult { Text(testResult).font(.footnote) }
                    Button("Reset to defaults", role: .destructive) {
                        data = ElevationSettings().encoded()
                        apiKey = ""
                        SecretStore.write("", account: SecretStore.elevationKey)
                        testResult = nil
                    }
                }
            }
            .navigationTitle("Elevation settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { apiKey = SecretStore.read(account: SecretStore.elevationKey) ?? "" }
        }
    }

    private var footerText: String {
        switch settings.service {
        case .openMeteoFree: "The free public service needs no key. It is for non-commercial use and allows 600 points a minute, 5,000 an hour and 10,000 a day."
        case .openTopoData: "The public Open Topo Data API needs no key. It is free for everyone, allows one request a second and 1,000 requests a day, each of up to 100 points (so a course of 300 points is 3 requests). Heights come from the chosen dataset; EU-DEM is the most detailed one for Europe. Lookups run about one request a second, so a long course takes a few seconds."
        case .openMeteoKey: "Open-Meteo's paid plan (customer-api.open-meteo.com) with your API key, for higher limits and commercial use. The key is kept in the Keychain on this device."
        case .custom: "Any https address that takes latitude and longitude lists and answers {\"elevation\":[…]} like Open-Meteo, for example your own server."
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        let key = SecretStore.read(account: SecretStore.elevationKey)
        do {
            let height = try await CourseElevationService.test(settings: settings, apiKey: key)
            testResult = String(format: "Works: the Hochtor pass is %.0f m (about 2,500 m expected).", height)
        } catch {
            testResult = "Failed: \(error.localizedDescription)"
        }
    }
}
