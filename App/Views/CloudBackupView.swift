// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import SwiftData
import ErgoLabKit

struct CloudBackupView: View {
    @Environment(CloudSync.self) private var cloud

    var body: some View {
        @Bindable var cloud = cloud
        Toggle("Sync with iCloud Drive", isOn: $cloud.isEnabled)
        if cloud.isEnabled {
            switch cloud.status {
            case .syncing:
                HStack { ProgressView(); Text("Syncing…") }
            case .waiting:
                HStack { ProgressView(); Text("Waiting for iCloud to deliver files…") }
            case .done(let date, let uploaded, let restored, let removed):
                LabeledContent("Last sync", value: date.formatted(date: .abbreviated, time: .shortened))
                if uploaded + restored + removed > 0 {
                    Text([uploaded > 0 ? "\(uploaded) file(s) uploaded" : nil,
                          restored > 0 ? "\(restored) restored from iCloud" : nil,
                          removed > 0 ? "\(removed) deleted in iCloud" : nil]
                        .compactMap { $0 }.joined(separator: ", "))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            case .unavailable:
                Text("iCloud Drive is not available. Sign in to iCloud and turn on iCloud Drive for ErgoLab in Settings.")
                    .font(.footnote).foregroundStyle(.red)
            case .failed(let message):
                Text(message).font(.footnote).foregroundStyle(.red)
            case .idle, .off:
                EmptyView()
            }
            Button("Sync now") { cloud.requestSync(force: true) }.disabled(cloud.status == .syncing)
        }
    }
}
