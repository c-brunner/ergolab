// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// The rules of the persistent disk cache of the live view (elevation tiles and map answers): how big it may get and which files go
/// first when it is full. The app does the file work; this is the part that can be tested.
public enum CachePolicy {
    public struct Entry: Sendable, Equatable {
        public var path: String
        public var bytes: Int
        /// When the file was written or last used.
        public var lastUsed: Date

        public init(path: String, bytes: Int, lastUsed: Date) {
            self.path = path
            self.bytes = bytes
            self.lastUsed = lastUsed
        }
    }

    public static let bytesPerGigabyte = 1_073_741_824
    /// What the user can choose (GB).
    public static let gigabyteRange: ClosedRange<Double> = 0.25...8
    public static let defaultGigabytes = 2.0
    /// When the cache is over its limit, the oldest files are deleted until it is down to this share of the limit (so that it is not trimmed
    /// again after every write).
    public static let trimTarget = 0.85

    /// The limit in bytes for a chosen size, kept inside the range (an unset or invalid choice gives the default).
    public static func limitBytes(gigabytes: Double) -> Int {
        let value = gigabytes.isFinite && gigabytes > 0 ? gigabytes : defaultGigabytes
        return Int((min(max(value, gigabyteRange.lowerBound), gigabyteRange.upperBound) * Double(bytesPerGigabyte)).rounded())
    }

    /// The paths to delete: none while the total fits the limit, otherwise the least recently used first until the total is at most
    /// `trimTarget` of the limit.
    public static func evictions(_ entries: [Entry], limitBytes: Int) -> [String] {
        var total = entries.reduce(0) { $0 + $1.bytes }
        guard total > limitBytes else { return [] }
        let target = Int(Double(limitBytes) * trimTarget)
        var result: [String] = []
        for entry in entries.sorted(by: { $0.lastUsed == $1.lastUsed ? $0.path < $1.path : $0.lastUsed < $1.lastUsed }) {
            if total <= target { break }
            result.append(entry.path)
            total -= entry.bytes
        }
        return result
    }

    /// A stored answer is complete: JSON that ends with a closing brace (answers are written whole, so this is a cheap check on reading).
    public static func looksComplete(_ data: Data) -> Bool {
        guard data.count > 20 else { return false }
        for byte in data.reversed() {
            if byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 { continue }
            return byte == 0x7D
        }
        return false
    }
}
