import Foundation

/// Decides at launch whether the core's store may be used, and first imports the data of the version
/// before the core if there is any.
///
/// It never writes to the old store, the old defaults or the baseline, and a failed import leaves the new
/// store empty and without a marker, so running it again is a retry.
///
/// The import reads the whole old store, which takes too long for the main actor: `AppLaunch` runs it off it.
enum ImportGate {
    enum Result: Equatable, Sendable {
        case ready
        /// The store must be neither shown nor synced. For `ImportFailedView`.
        case failed(ImportFailure)
    }

    /// Where the app kept its SwiftData store.
    static var oldStoreURL: URL { URL.applicationSupportDirectory.appendingPathComponent("default.store") }

    /// Opens the core's store for `run`. A new one gets the ID the other Macs know this one by.
    static func openStore(
        path: URL, defaults: LegacyDefaults, locale: CoreLocale = .current, now: Date
    ) throws(CoreStoreError) -> CoreStore {
        try CoreStore(
            path: path, deviceID: defaults.deviceID ?? UUID().uuidString, locale: locale, now: now)
    }

    /// Off the main actor: reading the old store takes a while, and this waits while another process writes.
    /// - Parameter temporaryURL: where the old store is copied to.
    /// - Parameter isAnotherRunning: asked last thing before the new store is written to.
    static func run(
        store: CoreStore, defaults: LegacyDefaults, oldStoreURL: URL, baselineURL: URL, temporaryURL: URL,
        now: Date, isAnotherRunning: () -> Bool
    ) -> Result {
        // Until it is known that there is none.
        var oldFile: URL? = oldStoreURL
        do {
            switch try store.importState() {
            case .done, .fresh: return .ready
            case .pending: break
            }
            // The store may have been opened before the earlier version had an ID, and its import failed.
            if let old = defaults.deviceID, old != store.deviceID {
                try store.waiting { store throws(CoreStoreError) in try store.adoptDeviceID(old) }
            }
            // An empty new store says nothing about the old one: that is also what a failed import leaves.
            if try !LegacyStore.exists(at: oldStoreURL) {
                guard try !LegacyStore.hasLog(at: oldStoreURL) else { throw ImportProblem.damaged }
                oldFile = nil
            }
            guard oldFile != nil || defaults.hasData else {
                guard !isAnotherRunning() else { throw ImportProblem.otherInstance }
                try store.waiting { store throws(CoreStoreError) in try store.markFreshInstall(now: now) }
                DiagnosticLog.write(.system, "import: no earlier data")
                return .ready
            }
            let report = try LegacyImporter.run(
                into: store, defaults: defaults, oldStoreURL: oldFile, baselineURL: baselineURL,
                temporaryURL: temporaryURL, now: now, isAnotherRunning: isAnotherRunning)
            DiagnosticLog.write(.system, "import: \(report)")
            return .ready
        } catch {
            let failure = ImportFailure(error, oldStoreURL: oldFile)
            DiagnosticLog.write(.system, "import failed, \(failure.cause): \(failure.detail)")
            return .failed(failure)
        }
    }
}
