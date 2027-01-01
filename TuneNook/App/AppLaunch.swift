import AppKit
import Foundation
import Observation
import SwiftData

/// Where the app finds its data, and what else its launch depends on.
@MainActor
struct AppPlace {
    var storeURL: URL
    var oldStoreURL: URL
    var baselineURL: URL
    var defaults: UserDefaults
    var locale: () -> CoreLocale = { .current }
    var now: () -> Date = Date.init
    var isAnotherRunning: () -> Bool

    /// The user's own data. Never for tests, which share the container with the installed app.
    static func live() -> AppPlace {
        precondition(!TestHosting.isActive, "tests must not open the user's data")
        return AppPlace(
            storeURL: CoreStore.defaultPath(), oldStoreURL: ImportGate.oldStoreURL,
            baselineURL: URL.applicationSupportDirectory
                .appendingPathComponent("TuneNook", isDirectory: true)
                .appendingPathComponent("sync-baseline.json"),
            defaults: .standard, isAnotherRunning: isAnotherTuneNookRunning)
    }

    private static func isAnotherTuneNookRunning() -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let own = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .contains { $0.processIdentifier != own && !$0.isTerminated }
    }
}

/// Opens the user's data, imports that of the earlier version if there is any, and only then builds the app.
/// Until then nothing else may touch the store, so there is no timer, no sync and no MCP server.
///
/// `App` is what the app runs on. Tests put something smaller in its place.
@MainActor
@Observable
final class AppLaunch<App> {
    private enum State {
        /// The data of the earlier version is being taken over. Once per user.
        case updating
        case ready(App)
        case failed(ImportFailure)
    }

    private var state = State.updating

    @ObservationIgnored private let place: AppPlace
    @ObservationIgnored private let openOldStore: () throws -> ModelContainer
    @ObservationIgnored private let build: (CoreStore, ModelContainer) -> App
    /// Kept between tries.
    @ObservationIgnored private var store: CoreStore?

    /// - Parameter openOldStore: opens the SwiftData store that the task views, the MCP tools and sync still
    ///   use, until Task 16. Called once the import is done.
    init(
        place: AppPlace,
        openOldStore: @escaping () throws -> ModelContainer,
        build: @escaping (CoreStore, ModelContainer) -> App
    ) {
        self.place = place
        self.openOldStore = openOldStore
        self.build = build
    }

    var isUpdating: Bool {
        if case .updating = state { true } else { false }
    }

    var app: App? {
        if case .ready(let app) = state { app } else { nil }
    }

    var failure: ImportFailure? {
        if case .failed(let failure) = state { failure } else { nil }
    }

    /// Done on return, unless there may be something to import.
    func start() {
        state = .updating
        let defaults = LegacyDefaults(place.defaults)
        let store: CoreStore
        do {
            store = try self.store ?? ImportGate.openStore(
                path: place.storeURL, defaults: defaults, locale: place.locale(), now: place.now())
            self.store = store
            guard try store.importState() == .pending else { return finish(store) }
        } catch {
            return fail(.opening(error, storeURL: place.storeURL))
        }
        // The other one may be the earlier version, which would go on writing to the old store.
        guard !place.isAnotherRunning() else {
            return fail(ImportFailure(
                cause: .alreadyRunning, detail: "another instance is running", oldStoreURL: place.oldStoreURL))
        }
        let (oldStoreURL, baselineURL, now) = (place.oldStoreURL, place.baselineURL, place.now())
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                ImportGate.run(
                    store: store, defaults: defaults, oldStoreURL: oldStoreURL, baselineURL: baselineURL, now: now)
            }.value
            switch result {
            case .ready: finish(store)
            case .failed(let failure): state = .failed(failure)
            }
        }
    }

    /// Tries again after a failure.
    func retry() {
        if failure != nil { start() }
    }

    private func finish(_ store: CoreStore) {
        let container: ModelContainer
        do {
            container = try openOldStore()
        } catch {
            return fail(.opening(error, storeURL: place.oldStoreURL))
        }
        do {
            // Catch up on rewards earned before this version, without celebrating them.
            _ = try store.unlockEarned(now: place.now())
        } catch {
            DiagnosticLog.write(.system, "store: could not unlock earned icons: \(error)")
        }
        state = .ready(build(store, container))
    }

    private func fail(_ failure: ImportFailure) {
        DiagnosticLog.write(.system, "launch failed, \(failure.cause): \(failure.detail)")
        state = .failed(failure)
    }
}
