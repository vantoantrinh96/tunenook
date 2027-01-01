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
        /// The store must be neither shown nor synced. For `ImportFailedView`.
        case failed(ImportFailure)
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
        // Until it is known that there is none.
        var oldFile: URL? = oldStoreURL
        do {
            switch try store.importState() {
            case .done, .fresh: return .ready
            case .pending: break
            }
            // The store may have been opened before the earlier version had an ID, and its import failed.
            if let old = oldDeviceID(in: defaults), old != store.deviceID { try store.adoptDeviceID(old) }
            // An empty new store says nothing about the old one: that is also what a failed import leaves.
            if try !LegacyStore.exists(at: oldStoreURL) {
                guard try !LegacyStore.hasLog(at: oldStoreURL) else { throw ImportProblem.damaged }
                oldFile = nil
            }
            guard oldFile != nil || LegacyImporter.hasData(in: defaults) else {
                try store.markFreshInstall(now: now)
                DiagnosticLog.write(.system, "import: no earlier data")
                return .ready
            }
            let report = try LegacyImporter.run(
                into: store, defaults: defaults, oldStoreURL: oldFile, baselineURL: baselineURL, now: now)
            DiagnosticLog.write(.system, "import: \(report)")
            return .ready
        } catch {
            let failure = ImportFailure(error, oldStoreURL: oldFile)
            DiagnosticLog.write(.system, "import failed, \(failure.cause): \(failure.detail)")
            return .failed(failure)
        }
    }

    private static func oldDeviceID(in defaults: UserDefaults) -> String? {
        defaults.string(forKey: SyncController.deviceIDKey).flatMap { $0.isEmpty ? nil : $0 }
    }
}
