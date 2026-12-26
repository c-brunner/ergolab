// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import Compression

/// Unpacks what Strava and Garmin hand out: the activity file itself, a `.gz` of it (Strava's bulk export) or a
/// `.zip` containing it (Garmin Connect's "Export Original").
enum ArchiveReader {
    enum Failure: LocalizedError {
        case unsupported, damaged
        var errorDescription: String? {
            switch self {
            case .unsupported: "The archive uses a compression this app can't open."
            case .damaged: "The archive is damaged."
            }
        }
    }

    /// Returns the data of the activity file: the input itself when it is a plain FIT/TCX file.
    static func activityData(from data: Data) throws -> Data {
        if data.starts(with: [0x1F, 0x8B]) { return try activityData(from: gunzip(data)) }      // .gz
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return try firstActivity(inZip: data) } // .zip
        return data
    }

    // MARK: gzip

    static func gunzip(_ data: Data) throws -> Data {
        let b = [UInt8](data)
        guard b.count > 18, b[2] == 8 else { throw Failure.damaged }
        let flags = b[3]
        var pos = 10
        if flags & 4 != 0 { guard pos + 2 <= b.count else { throw Failure.damaged }; pos += 2 + Int(b[pos]) + Int(b[pos + 1]) << 8 }
        if flags & 8 != 0 { while pos < b.count, b[pos] != 0 { pos += 1 }; pos += 1 }
        if flags & 16 != 0 { while pos < b.count, b[pos] != 0 { pos += 1 }; pos += 1 }
        if flags & 2 != 0 { pos += 2 }
        guard pos < b.count - 8 else { throw Failure.damaged }
        return try inflate(Data(b[pos..<(b.count - 8)]))
    }

    // MARK: zip

    private static func firstActivity(inZip data: Data) throws -> Data {
        let b = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }

        // central directory, found through the end-of-central-directory record
        guard b.count > 22 else { throw Failure.damaged }
        var eocd = b.count - 22
        while eocd >= 0, u32(eocd) != 0x06054B50 { eocd -= 1 }
        guard eocd >= 0 else { throw Failure.damaged }
        let count = u16(eocd + 10)
        var p = u32(eocd + 16)
        for _ in 0..<count {
            guard p + 46 <= b.count, u32(p) == 0x02014B50 else { throw Failure.damaged }
            let method = u16(p + 10), compressed = u32(p + 20)
            let nameLen = u16(p + 28), extraLen = u16(p + 30), commentLen = u16(p + 32), local = u32(p + 42)
            guard p + 46 + nameLen <= b.count else { throw Failure.damaged }
            let name = String(decoding: b[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self).lowercased()
            p += 46 + nameLen + extraLen + commentLen
            guard name.hasSuffix(".fit") || name.hasSuffix(".tcx") else { continue }

            guard local + 30 <= b.count, u32(local) == 0x04034B50 else { throw Failure.damaged }
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            guard start + compressed <= b.count else { throw Failure.damaged }
            let body = Data(b[start..<(start + compressed)])
            switch method {
            case 0: return body
            case 8: return try inflate(body)
            default: throw Failure.unsupported
            }
        }
        throw Failure.damaged
    }

    /// Raw deflate (no zlib header), as used by zip and gzip.
    private static func inflate(_ data: Data) throws -> Data {
        do { return try (data as NSData).decompressed(using: .zlib) as Data }
        catch { throw Failure.damaged }
    }
}
