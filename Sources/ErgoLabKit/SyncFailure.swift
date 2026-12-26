// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Turns the error behind a failed file copy into something the rider can act on.
public enum SyncFailure {
    /// A short hint for the sync status, or `nil` when the error has no useful explanation of its own.
    public static func hint(domain: String, code: Int) -> String? {
        guard domain == NSCocoaErrorDomain else { return nil }
        switch code {
        case NSFileWriteOutOfSpaceError:
            return "Not enough free space (on this device or in iCloud)"
        case NSFileWriteNoPermissionError, NSFileReadNoPermissionError:
            return "No permission to use the iCloud folder"
        case NSFileWriteVolumeReadOnlyError:
            return "The folder is read-only"
        case NSUbiquitousFileUnavailableError, NSUbiquitousFileNotUploadedDueToQuotaError:
            return "iCloud has no room left or the file is not available"
        default:
            return nil
        }
    }

    public static func hint(for error: Error) -> String? {
        let ns = error as NSError
        return hint(domain: ns.domain, code: ns.code)
    }
}
