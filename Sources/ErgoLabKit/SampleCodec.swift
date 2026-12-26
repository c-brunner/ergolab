// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// How a ride's samples are stored inside the app's database: the same JSON as before, compressed (zlib) behind a
/// 4-byte marker. One sample repeats its key names, so an hour of riding shrinks from about 0.5 MB to a fraction.
/// Rides saved before this existed hold plain JSON (it starts with `[`), which `decode` still reads, so nothing needs
/// migrating; they are rewritten compressed only if they are saved again. The lossless `Rides/*.json` export stays
/// plain JSON.
public enum SampleCodec {
    /// "ELZ1": ErgoLab, zlib, version 1.
    static let marker = Data([0x45, 0x4C, 0x5A, 0x31])

    public static func encode(_ samples: [RideSample]) -> Data {
        guard let json = try? JSONEncoder().encode(samples) else { return Data() }
        return compress(json).map { marker + $0 } ?? json
    }

    public static func decode(_ data: Data) -> [RideSample] {
        let json: Data
        if data.starts(with: marker) {
            guard let plain = decompress(Data(data.dropFirst(marker.count))) else { return [] }
            json = plain
        } else {
            json = data
        }
        return (try? JSONDecoder().decode([RideSample].self, from: json)) ?? []
    }

    private static func compress(_ data: Data) -> Data? {
        #if canImport(Darwin)
        return (try? (data as NSData).compressed(using: .zlib)) as Data?
        #else
        return nil
        #endif
    }

    private static func decompress(_ data: Data) -> Data? {
        #if canImport(Darwin)
        return (try? (data as NSData).decompressed(using: .zlib)) as Data?
        #else
        return nil
        #endif
    }
}
