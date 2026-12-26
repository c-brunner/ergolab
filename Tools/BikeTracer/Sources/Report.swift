// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import AppKit

enum Exporter {
    @MainActor
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @MainActor
    static func save(_ text: String, suggestedName: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

extension TracerModel {

    /// Everything needed to continue the iOS Bluetooth work, in one Markdown document.
    func makeReport() -> String {
        var out = "# FTMS BLE trace (\(machineKind.rawValue))\n\n"
        out += "- Captured: \(ISO8601DateFormatter().string(from: Date()))\n"
        out += "- Mac: macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        out += "- Device: \(connectedName ?? "(not connected right now)"), id \(connectedID?.uuidString ?? "n/a")\n"
        out += "- Machine type (from the data characteristic): \(machineKind.rawValue)\n"
        if machineKind == .treadmill {
            out += "- Supported speed range: \(speedRangeKmh.map { "\(g($0.lowerBound))…\(g($0.upperBound)) km/h" } ?? "not read")\n"
            out += "- Supported incline range: \(inclineRangePercent.map { "\(g($0.lowerBound))…\(g($0.upperBound)) %" } ?? "not read")\n"
            if let t = targetSettings {
                out += "- Target settings advertised: speed \(t & 1 != 0 ? "YES" : "NO"), inclination \(t & 2 != 0 ? "YES" : "NO")\n"
            }
        }

        out += "\n## Advertisement\n\n"
        if let a = connectedAdv {
            out += "- Local name: \(a.localName ?? "n/a")\n"
            out += "- Advertised services: \(a.serviceUUIDs.isEmpty ? "none" : a.serviceUUIDs.joined(separator: ", "))\n"
            if !a.overflowServiceUUIDs.isEmpty { out += "- Overflow services: \(a.overflowServiceUUIDs.joined(separator: ", "))\n" }
            out += "- Advertises FTMS (1826): \(a.serviceUUIDs.contains("1826") ? "YES" : "NO")\n"
            out += "- Manufacturer data: \(a.manufacturerData ?? "none")\n"
            out += "- TX power: \(a.txPower.map(String.init) ?? "n/a"), connectable: \(a.connectable.map { $0 ? "yes" : "no" } ?? "n/a")\n"
        } else {
            out += "(no advertisement captured: scan and connect from this app)\n"
        }

        out += "\n## GATT table\n\n"
        if services.isEmpty { out += "(not discovered)\n" }
        for s in services {
            out += "- **\(Decode.serviceNames[s.uuid] ?? "Service")** `\(s.uuid)`\n"
            for c in s.chars {
                out += "  - `\(c.uuid)` \(Decode.title(forKey: c.key)) [\(c.props)]\n"
            }
        }

        out += "\n## Static reads\n\n```\n"
        for key in staticValues.keys.sorted() {
            guard let v = staticValues[key] else { continue }
            out += "\(key)  \(Decode.title(forKey: key)): \(Hex.string(v))\n    → \(Decode.describe(key: key, data: v))\n"
        }
        out += "```\n"

        out += "\n## Notification streams\n\n```\n"
        for key in counts.keys.sorted() {
            let n = counts[key] ?? 0
            var rate = ""
            if let f = firstPacketTime[key], let l = lastPacketTime[key], l > f, n > 1 {
                rate = String(format: "(%.2f Hz)", Double(n - 1) / l.timeIntervalSince(f))
            }
            out += "\(key)  \(Decode.title(forKey: key)): \(n) packets \(rate)\n"
        }
        out += "```\n"

        out += machineKind == .treadmill ? "\n### Treadmill Data (2ACD)\n\n" : "\n### Indoor Bike Data (2AD2)\n\n"
        if flagsSeen.isEmpty {
            out += "No packets captured.\n"
        } else {
            out += "Flag values seen:\n\n```\n"
            for (flags, n) in flagsSeen.sorted(by: { $0.key < $1.key }) {
                out += String(format: "0x%04X  ×%d\n", flags, n)
            }
            out += "```\n\nField ranges observed:\n\n```\n"
            for key in fieldRanges.keys.sorted() {
                if let r = fieldRanges[key] { out += "\(key): \(g(r.lowerBound)) … \(g(r.upperBound))\n" }
            }
            out += "```\n"
        }

        out += "\n### Distinct packets (up to 12 per characteristic)\n\n```\n"
        for key in distinctPackets.keys.sorted() {
            out += "\(key)  \(Decode.title(forKey: key))\n"
            for p in distinctPackets[key] ?? [] {
                out += "  \(Hex.string(p))\n      → \(Decode.describe(key: key, data: p))\n"
            }
        }
        out += "```\n"

        out += "\n## Control point transcript (writes, responses, status events, notes, tests)\n\n```\n"
        out += transcript.isEmpty ? "(nothing sent yet)\n" : transcript.joined(separator: "\n") + "\n"
        out += "```\n"

        if !testResults.isEmpty {
            out += "\n## Last test result\n\n```\n" + testResults.joined(separator: "\n") + "\n```\n"
        }
        return out
    }

    /// Swift snippets with the captured packets, ready to paste into ErgoLabKit's unit tests.
    func makeFixtures() -> String {
        var out = "// Packets captured from the bike with BikeTracer\n"
        for key in distinctPackets.keys.sorted() {
            let name = "fixture" + key.filter { $0.isLetter || $0.isNumber }
            out += "\n// \(Decode.title(forKey: key)) (\(key)), \(counts[key] ?? 0) packets\n"
            out += "let \(name): [Data] = [\n"
            for p in distinctPackets[key] ?? [] {
                out += "    \(Hex.swiftData(p)),   // \(Decode.describe(key: key, data: p))\n"
            }
            out += "]\n"
        }
        return out
    }
}
