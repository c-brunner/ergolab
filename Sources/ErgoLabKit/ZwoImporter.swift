// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Imports workout files in the `.zwo` format (introduced by Zwift), which most workout libraries and coaches share.
///
/// Supported blocks: `Warmup`, `Cooldown`, `Ramp` (PowerLow → PowerHigh), `SteadyState` (Power),
/// `IntervalsT` (Repeat, OnDuration/OffDuration, OnPower/OffPower) and `FreeRide`. Power values are
/// fractions of FTP (0.75 = 75 %), the same unit this app uses after ×100. Text events, cadence targets
/// and unknown blocks are ignored.
public enum ZwoImporter {
    public struct Result: Equatable, Sendable {
        public var title: String
        public var summary: String
        public var segments: [Segment]
    }

    public enum Failure: Error, Equatable, LocalizedError, Sendable {
        case notXML, noWorkout
        public var errorDescription: String? {
            switch self {
            case .notXML: "This file is not a valid .zwo workout file."
            case .noWorkout: "The file contains no workout blocks that this app can use."
            }
        }
    }

    public static func parse(_ data: Data) throws -> Result {
        let collector = Collector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        guard parser.parse() else { throw Failure.notXML }
        guard !collector.segments.isEmpty else { throw Failure.noWorkout }
        let title = collector.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(title: title.isEmpty ? "Imported workout" : title,
                      summary: collector.summary.trimmingCharacters(in: .whitespacesAndNewlines),
                      segments: collector.segments)
    }

    /// Zwift writes fractions (0.75). Anything above 3 is taken to be a percentage already.
    static func percent(_ raw: String?) -> Double? {
        guard let raw, let v = Double(raw.trimmingCharacters(in: .whitespaces)), v >= 0 else { return nil }
        let pct = v > 3 ? v : v * 100
        return (pct * 100).rounded() / 100            // 1.10 * 100 = 110.00000000000001 otherwise
    }

    /// rpm suggestion from a `Cadence` attribute; implausible values are ignored.
    static func cadence(_ raw: String?) -> Int? {
        guard let raw, let v = Double(raw.trimmingCharacters(in: .whitespaces)), (20...200).contains(v) else { return nil }
        return Int(v.rounded())
    }

    private final class Collector: NSObject, XMLParserDelegate {
        private func cadence(_ raw: String?) -> Int? { ZwoImporter.cadence(raw) }
        var name = ""
        var summary = ""
        var segments: [Segment] = []
        private var text = ""
        private var collecting: String?

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String] = [:]) {
            func seconds(_ key: String) -> TimeInterval? { a[key].flatMap(Double.init) }

            switch element {
            case "name", "description":
                collecting = element; text = ""
            case "Warmup", "Cooldown", "Ramp":
                if let d = seconds("Duration"), d > 0, let lo = percent(a["PowerLow"]) {
                    segments.append(Segment(duration: d, startIntensity: lo,
                                            endIntensity: percent(a["PowerHigh"]) ?? lo,
                                            cadenceTarget: cadence(a["Cadence"])))
                }
            case "SteadyState":
                if let d = seconds("Duration"), d > 0,
                   let p = percent(a["Power"]) ?? percent(a["PowerLow"]) {
                    segments.append(Segment(duration: d, startIntensity: p, cadenceTarget: cadence(a["Cadence"])))
                }
            case "IntervalsT":
                if let on = seconds("OnDuration"), let off = seconds("OffDuration"),
                   let onP = percent(a["OnPower"]), let offP = percent(a["OffPower"]), on > 0, off > 0 {
                    let repeats = min(max(Int(a["Repeat"] ?? "1") ?? 1, 1), 200)
                    var block = SegmentPresets.intervals(repeats: repeats, onSeconds: on, onPercent: onP,
                                                         offSeconds: off, offPercent: offP)
                    for i in block.indices {                    // on-segments first, then recoveries
                        block[i].cadenceTarget = cadence(i % 2 == 0 ? a["Cadence"] : a["CadenceResting"])
                    }
                    segments += block
                }
            case "FreeRide":
                if let d = seconds("Duration"), d > 0 {
                    segments.append(Segment(duration: d, startIntensity: 60, mode: .free))
                }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if collecting != nil { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            guard collecting == element else { return }
            if element == "name" { name = text } else { summary = text }
            collecting = nil
        }
    }
}
