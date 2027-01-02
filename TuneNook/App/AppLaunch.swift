import AppKit
import Foundation
import Observation

/// Where the app finds its data, and what else its launch depends on.
@MainActor
struct AppPlace {
    var storeURL: URL
    var oldStoreURL: URL
    var baselineURL: URL
    var defaults: UserDefaults
    var locale: () -> CoreLocale = { .current }
    var now: () -> Date = Date.init
    /// Asked off the main actor too.
    var isAnotherRunning: @Sendable () -> Bool
    /// Where an import keeps its copy of the old store.
    var temporaryURL: URL

    /// The user's own data. Never for tests, which share the container with the installed app.
    static func live() -> AppPlace {
        precondition(!TestHosting.isActive, "tests must not open the user's data")
        return AppPlace(
            storeURL: CoreStore.defaultPath(), oldStoreURL: ImportGate.oldStoreURL,
            baselineURL: URL.applicationSupportDirectory
                .appendingPathComponent("TuneNook", isDirectory: true)
                .appendingPathComponent("sync-baseline.json"),
            defaults: .standard, isAnotherRunning: isAnotherTuneNookRunning,
            temporaryURL: FileManager.default.temporaryDirectory)
    }

    private nonisolated static func isAnotherTuneNookRunning() -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let own = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .contains { $0.processIdentifier != own && !$0.isTerminated }
    }
}

/// The updater as the launch needs it. The app's is `UpdaterController`.
@MainActor
protocol LaunchUpdater: AnyObject {
    var canCheckForUpdates: Bool { get }
    func checkForUpdates()
}

/// Opens the user's data, imports that of the earlier version if there is any, and only then builds the app.
/// Until then nothing else may touch the store, so there is no timer, no sync and no MCP server.
///
/// The updater runs after a failure too, as a newer version may be the way out.
///
/// `App` is what the app runs on. Tests put something smaller in its place, and in that of the updater.
@MainActor
@Observable
final class AppLaunch<App, Updater: LaunchUpdater> {
    private enum State {
        /// The data of the earlier version is being taken over. Once per user.
        case updating
        case ready(App)
        case failed(ImportFailure)
    }

    private var state = State.updating
    /// Made when the first try is over, one way or the other, and kept from then on: a second one would be a
    /// second Sparkle. Not before, so that no update gets in the way of an import.
    private(set) var updater: Updater?

    @ObservationIgnored private let place: AppPlace
    @ObservationIgnored private let makeUpdater: () -> Updater
    @ObservationIgnored private let build: (CoreStore, Updater) -> App
    /// Kept between tries.
    @ObservationIgnored private var store: CoreStore?

    init(
        place: AppPlace,
        makeUpdater: @escaping () -> Updater,
        build: @escaping (CoreStore, Updater) -> App
    ) {
        self.place = place
        self.makeUpdater = makeUpdater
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
        let isAnotherRunning = place.isAnotherRunning()
        // Another one could be at an import right now.
        if !isAnotherRunning { LegacyStore.removeLeftovers(in: place.temporaryURL) }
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
        guard !isAnotherRunning else {
            return fail(ImportFailure(
                cause: .alreadyRunning, detail: "another instance is running", oldStoreURL: place.oldStoreURL))
        }
        let (oldStoreURL, baselineURL, now) = (place.oldStoreURL, place.baselineURL, place.now())
        let (temporaryURL, asksAgain) = (place.temporaryURL, place.isAnotherRunning)
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                ImportGate.run(
                    store: store, defaults: defaults, oldStoreURL: oldStoreURL, baselineURL: baselineURL,
                    temporaryURL: temporaryURL, now: now, isAnotherRunning: asksAgain)
            }.value
            switch result {
            case .ready: finish(store)
            case .failed(let failure): show(failure)
            }
        }
    }

    /// Tries again after a failure.
    func retry() {
        if failure != nil { start() }
    }

    private func finish(_ store: CoreStore) {
        let now = place.now()
        do {
            // Catch up on rewards earned before this version, without celebrating them. Here and not off the
            // main actor, as it has to come before the first command of the timer, and the app can't wait.
            _ = try store.unlockEarned(now: now)
        } catch .busy {
            // The app starts all the same. A session takes minutes, so this is still done before one ends.
            Task.detached(priority: .userInitiated) {
                do {
                    _ = try store.waiting { store throws(CoreStoreError) in try store.unlockEarned(now: now) }
                } catch {
                    Self.logNotUnlocked(error)
                }
            }
        } catch {
            Self.logNotUnlocked(error)
        }
        state = .ready(build(store, startedUpdater()))
    }

    private nonisolated static func logNotUnlocked(_ error: any Error) {
        DiagnosticLog.write(.system, "store: could not unlock earned icons: \(error)")
    }

    private func fail(_ failure: ImportFailure) {
        DiagnosticLog.write(.system, "launch failed, \(failure.cause): \(failure.detail)")
        show(failure)
    }

    private func show(_ failure: ImportFailure) {
        _ = startedUpdater()
        state = .failed(failure)
    }

    private func startedUpdater() -> Updater {
        if let updater { return updater }
        let updater = makeUpdater()
        self.updater = updater
        return updater
    }
}
