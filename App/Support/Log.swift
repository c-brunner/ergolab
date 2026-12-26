// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import OSLog
import SwiftData

/// Where failures that used to vanish into `try?` are recorded. Read them in Console.app (filter by subsystem) or
/// Xcode's log; nothing here changes what the app does after a failure.
enum Log {
    static let subsystem = "com.cbrunner.ergolab"
    static let store = Logger(subsystem: subsystem, category: "store")
    static let files = Logger(subsystem: subsystem, category: "files")
}

extension ModelContext {
    /// `save()` that records a failure instead of dropping it. Returns whether the save worked.
    @discardableResult
    func saveLogged() -> Bool {
        do {
            try save()
            return true
        } catch {
            Log.store.error("save failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

extension Data {
    /// Atomic write that records a failure; returns whether it worked.
    @discardableResult
    func writeLogged(to url: URL) -> Bool {
        do {
            try write(to: url, options: .atomic)
            return true
        } catch {
            Log.files.error("write of \(url.lastPathComponent, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

extension Log {
    /// Runs a file operation whose failure the app can live with, but records the failure instead of dropping it.
    /// A file that is simply not there (`removeItem` on something already gone) is not worth a log line.
    static func attempt(_ label: String = #function, _ body: () throws -> Void) {
        do {
            try body()
        } catch {
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain, ns.code == NSFileNoSuchFileError || ns.code == NSFileReadNoSuchFileError { return }
            files.error("\(label, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}

extension ModelContext {
    /// `fetch` that records a failure and gives no rows, instead of dropping the error.
    func fetchLogged<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) -> [T] {
        do {
            return try fetch(descriptor)
        } catch {
            Log.store.error("fetch of \(String(describing: T.self), privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }
}
