import Foundation

/// Decides at launch whether the core's store may be used, and first imports the data of the version
/// before the core if there is any.
///
/// It never writes to the old store, the old defaults or the baseline, and a failed import leaves the new
/// store empty and without a marker, so running it again is a retry.
@MainActor
enum ImportGate {
    enum Result: Equatable {
        case ready
        /// Why, for `ImportFailedView`. The store must be neither shown nor synced.
        case failed(String)
    }

    /// Where the app kept its SwiftData store.
    static var oldStoreURL: URL { URL.applicationSupportDirectory.appendingPathComponent("default.store") }

    /// Opens the core's store for `run`. A new one gets the ID the other Macs know this one by.
    static func openStore(
        path: URL = CoreStore.defaultPath(), defaults: UserDefaults, locale: CoreLocale = .current, now: Date
    ) throws(CoreStoreError) -> CoreStore {
        try CoreStore(
            path: path, deviceID: oldDeviceID(in: defaults) ?? UUID().uuidString, locale: locale, now: now)
    }

    static func run(
        store: CoreStore, defaults: UserDefaults, oldStoreURL: URL, baselineURL: URL, now: Date
    ) -> Result {
        do {
            switch try store.importState() {
            case .done, .fresh: return .ready
            case .pending: break
            }
            // Only a missing file means there is no old data. An empty new store says nothing: that is
            // also what a failed import leaves.
            guard try LegacyStore.exists(at: oldStoreURL) else {
                try store.markFreshInstall(now: now)
                DiagnosticLog.write(.system, "import: no earlier data")
                return .ready
            }
            if let old = oldDeviceID(in: defaults), old != store.deviceID { throw ImportProblem.otherDevice }
            let report = try LegacyImporter.run(
                into: store, defaults: defaults, oldStoreURL: oldStoreURL, baselineURL: baselineURL, now: now)
            DiagnosticLog.write(.system, "import: \(report)")
            return .ready
        } catch {
            let reason = reason(for: error)
            DiagnosticLog.write(.system, "import failed: \(reason)")
            return .failed(reason)
        }
    }

    private static func oldDeviceID(in defaults: UserDefaults) -> String? {
        defaults.string(forKey: SyncController.deviceIDKey).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// With the details the core gives, which are all there is to go by.
    private static func reason(for error: Error) -> String {
        switch error as? CoreStoreError {
        case .database(let detail), .importFailed(let detail), .invalid(let detail):
            "The earlier data couldn't be read or saved: \(detail)."
        case .schemaTooNew:
            "It was saved by a newer version of TuneNook. Update the app to open it."
        default:
            error.localizedDescription
        }
    }
}
