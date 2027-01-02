import Foundation
import os
import Testing
@testable import TuneNook

@MainActor
struct AppLaunchTests {
    /// What the launch hands over, in the place of the app.
    struct App {
        let store: CoreStore
        let updater: Updater
    }

    final class Updater: LaunchUpdater {
        let canCheckForUpdates = true
        var checks = 0
        func checkForUpdates() { checks += 1 }
    }

    typealias Launch = AppLaunch<App, Updater>

    @MainActor
    final class World {
        /// Asked off the main actor too.
        let another = OSAllocatedUnfairLock(initialState: false)
        var isAnotherRunning: Bool {
            get { another.withLock { $0 } }
            set { another.withLock { $0 = newValue } }
        }
        var updaters = 0
        var built = 0
    }

    let world = World()

    private func makeLaunch(_ mac: OldMac, now: @escaping () -> Date = { importTime }) -> Launch {
        let (world, another) = (world, world.another)
        return AppLaunch(
            place: AppPlace(
                storeURL: mac.newStoreURL, oldStoreURL: mac.storeURL, baselineURL: mac.baselineURL,
                defaults: mac.defaults, locale: { .utc }, now: now,
                isAnotherRunning: { another.withLock { $0 } },
                temporaryURL: mac.temporaryURL),
            makeUpdater: {
                world.updaters += 1
                return Updater()
            },
            build: { store, updater in
                world.built += 1
                return App(store: store, updater: updater)
            })
    }

    private func started(_ mac: OldMac) async -> Launch {
        let launch = makeLaunch(mac)
        launch.start()
        #expect(await eventually { !launch.isUpdating })
        return launch
    }

    @Test func theDataIsImportedBeforeTheAppStarts() async throws {
        let mac = try OldMac("legacy")
        let before = try mac.files()
        let launch = makeLaunch(mac)
        launch.start()
        // The import is not done on the main actor.
        #expect(launch.isUpdating)
        #expect(launch.app == nil && launch.failure == nil)
        #expect(await eventually { !launch.isUpdating })
        let app = try #require(launch.app)
        #expect(try app.store.importState() == .done)
        #expect(try !app.store.topics().isEmpty)
        #expect(world.built == 1)
        #expect(try mac.files() == before)
    }

    /// As on every launch but the first.
    @Test func afterTheImportTheAppStartsAtOnce() async throws {
        let mac = try OldMac("legacy")
        _ = try mac.imported()
        world.isAnotherRunning = true
        let launch = makeLaunch(mac)
        launch.start()
        #expect(launch.app != nil)
    }

    @Test func aNewUserStartsEmpty() async throws {
        let launch = await started(try OldMac())
        #expect(try launch.app?.store.importState() == .fresh)
    }

    @Test func importFailureShowsOnlyTheErrorScreen() async throws {
        let mac = try OldMac("legacy-newer")
        let launch = await started(mac)
        #expect(launch.failure?.cause == .newerVersion)
        #expect(launch.app == nil)
        #expect(world.built == 0)
        // Again with the same outcome.
        launch.retry()
        #expect(launch.isUpdating)
        #expect(await eventually { !launch.isUpdating })
        #expect(launch.failure?.cause == .newerVersion)
        #expect(world.built == 0)
    }

    @Test func retryAfterAFailedImportReachesTheApp() async throws {
        let mac = try OldMac("legacy")
        let away = mac.folder.appendingPathComponent("away")
        let broken = Data("not a database".utf8)
        try FileManager.default.moveItem(at: mac.storeURL, to: away)
        try broken.write(to: mac.storeURL)
        let launch = await started(mac)
        #expect(launch.failure?.cause == .damaged)

        try FileManager.default.removeItem(at: mac.storeURL)
        try FileManager.default.moveItem(at: away, to: mac.storeURL)
        launch.retry()
        #expect(await eventually { launch.app != nil })
        #expect(launch.failure == nil)
        #expect(try launch.app?.store.importState() == .done)
        #expect(world.built == 1)
        // Nothing to retry any more.
        launch.retry()
        #expect(launch.app != nil && world.built == 1)
    }

    @Test func aSecondRunningInstanceBlocksTheImport() async throws {
        world.isAnotherRunning = true
        let mac = try OldMac("legacy")
        let launch = await started(mac)
        #expect(launch.failure?.cause == .alreadyRunning)
        #expect(launch.failure?.canPass == true)
        #expect(world.built == 0)
        try mac.open().expectNothing()

        world.isAnotherRunning = false
        launch.retry()
        #expect(await eventually { launch.app != nil })
    }

    @Test func theStoreThatCannotOpenShowsTheErrorScreen() async throws {
        let mac = try OldMac("legacy")
        // A folder where the file should be.
        try FileManager.default.createDirectory(at: mac.newStoreURL, withIntermediateDirectories: true)
        let launch = await started(mac)
        let failure = try #require(launch.failure)
        #expect(failure.cause == .cannotOpen)
        #expect(failure.oldFiles?.name == "tunenook.sqlite")
        #expect(world.built == 0)

        try FileManager.default.removeItem(at: mac.newStoreURL)
        launch.retry()
        #expect(await eventually { launch.app != nil })
    }

    @Test func earnedIconsAreUnlockedSilentlyAtLaunch() async throws {
        // Sessions, but no icon yet, as if the app had been updated from before the rewards.
        let mac = try OldMac("legacy")
        mac.defaults.removeObject(forKey: LegacyDefaults.unlockedIconsKey)
        let launch = await started(mac)
        let store = try #require(launch.app?.store)
        #expect(try store.rewardState().unlockedIDs.contains("timer"))
        // Nothing is left that the first session could celebrate.
        #expect(try store.unlockEarned(now: importTime).isEmpty)
    }

    @Test func earnedIconsAreUnlockedOnceTheStoreIsFree() async throws {
        let mac = try OldMac("legacy")
        mac.defaults.removeObject(forKey: LegacyDefaults.unlockedIconsKey)
        // It has them too.
        try FileManager.default.removeItem(at: mac.baselineURL)
        #expect(try !mac.imported().rewardState().unlockedIDs.contains("timer"))
        let other = try OtherConnection(to: mac.newStoreURL)
        // Asked when the store opens, and again right before the icons are unlocked.
        var asked = 0
        let launch = makeLaunch(mac, now: {
            asked += 1
            if asked == 2 { try? other.lock() }
            return importTime
        })
        launch.start()
        // The app does not wait for them.
        let store = try #require(launch.app?.store)
        #expect(asked == 2)
        #expect(throws: CoreStoreError.busy) { try store.unlockEarned(now: importTime) }
        try other.unlock()
        #expect(await eventually { (try? store.rewardState().unlockedIDs.contains("timer")) == true })
    }

    @Test func aFailedLaunchCanStillBeUpdated() async throws {
        world.isAnotherRunning = true
        let launch = await started(try OldMac("legacy"))
        #expect(launch.failure != nil)
        let updater = try #require(launch.updater)
        #expect(updater.canCheckForUpdates)
        // As the button and the menu do.
        updater.checkForUpdates()
        #expect(updater.checks == 1)

        // The app gets the same one: two would be two of Sparkle.
        launch.retry()
        #expect(launch.failure != nil)
        world.isAnotherRunning = false
        launch.retry()
        #expect(await eventually { launch.app != nil })
        #expect(launch.app?.updater === updater && launch.updater === updater)
        #expect(world.updaters == 1)
    }

    @Test func theUpdaterStaysOutOfTheImport() async throws {
        let launch = makeLaunch(try OldMac("legacy"))
        launch.start()
        #expect(launch.isUpdating && launch.updater == nil)
        #expect(await eventually { launch.app != nil })
        #expect(world.updaters == 1)
    }

    @Test func copiesOfAnImportThatDidNotFinishAreRemoved() async throws {
        let mac = try OldMac("legacy"), files = FileManager.default
        let copy = mac.temporaryURL.appendingPathComponent("tunenook-import-1", isDirectory: true)
        let other = mac.temporaryURL.appendingPathComponent("other", isDirectory: true)
        let outside = mac.folder.deletingLastPathComponent().appendingPathComponent("outside", isDirectory: true)
        for folder in [copy, other, outside] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appendingPathComponent("default.store"))
        }
        // Neither what a link in the copy leads to nor a link in its place is ours.
        try files.createSymbolicLink(at: copy.appendingPathComponent("link"), withDestinationURL: outside)
        let link = mac.temporaryURL.appendingPathComponent("tunenook-import-2")
        try files.createSymbolicLink(at: link, withDestinationURL: outside)

        // Another instance may be using it.
        world.isAnotherRunning = true
        let launch = await started(mac)
        #expect(files.fileExists(atPath: copy.path))

        world.isAnotherRunning = false
        launch.retry()
        #expect(await eventually { launch.app != nil })
        #expect(try Set(files.contentsOfDirectory(atPath: mac.temporaryURL.path)) == ["other", "tunenook-import-2"])
        #expect(try files.contentsOfDirectory(atPath: outside.path) == ["default.store"])
    }
}
