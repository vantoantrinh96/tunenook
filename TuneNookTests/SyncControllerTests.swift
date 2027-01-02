import CoreBindings
import Foundation
import os
import Testing
@testable import TuneNook

/// What is in a Mac's file, and the timer.
private let everyArea: Set<TuneNook.Area> = [.topics, .tasks, .sessions, .goals, .settings, .rewards, .timer]

@MainActor
private final class SeenStatus {
    var status: SyncController.Status?
}

@MainActor
final class SyncControllerTests {
    let root: URL
    let folder: URL
    let clock = SyncTestClock()
    let macA: SyncTestMac
    /// Replaced by the same Mac with an earlier store in one test.
    private(set) var macB: SyncTestMac

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SyncControllerTests-\(UUID().uuidString)")
        folder = root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        macA = try SyncTestMac(clock: clock)
        macB = try SyncTestMac(clock: clock)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func deviceFile(_ mac: SyncTestMac) -> URL {
        folder.appendingPathComponent("devices/\(mac.deviceID).json")
    }

    private func isSynced(_ mac: SyncTestMac) -> Bool {
        if case .synced = mac.controller.status { return true }
        return false
    }

    /// A has "Work" + 2 sessions, B has "Home" + 1 session; both end with everything.
    private func converge() async throws {
        try macA.addTopic("Work", sessions: 2, at: clock.now.addingTimeInterval(-86_400))
        try macB.addTopic("Home", sessions: 1, at: clock.now.addingTimeInterval(-43_200))
        await macA.controller.enable(folder: folder)
        clock.advance()
        await macB.controller.enable(folder: folder)
        clock.advance()
        await macA.controller.syncNow()
        clock.advance()
    }

    @Test func firstMacSyncsWithoutDialog() async throws {
        await macA.controller.enable(folder: folder)
        #expect(isSynced(macA))
        #expect(macA.controller.isEnabled)
        #expect(FileManager.default.fileExists(atPath: deviceFile(macA).path))
        #expect(try macA.store.syncHasBaseline())
    }

    @Test func twoMacsConverge() async throws {
        try await converge()
        #expect(isSynced(macA))
        #expect(isSynced(macB))
        #expect(try macA.topicNames() == ["Home", "Work"])
        #expect(try macB.topicNames() == ["Home", "Work"])
        #expect(try macA.sessionCount() == 3)
        #expect(try macB.sessionCount() == 3)
        #expect(macA.controller.devices.map(\.deviceID) == [macB.deviceID])
        #expect(macB.controller.devices.map(\.deviceID) == [macA.deviceID])
    }

    @Test func secondPassChangesNothing() async throws {
        try await converge()
        await macB.controller.syncNow()
        clock.advance()
        await macA.controller.syncNow()
        let first = try Data(contentsOf: deviceFile(macA))
        let changes = macA.store.changeCount(of: everyArea)
        clock.advance()
        await macA.controller.syncNow()
        #expect(try Data(contentsOf: deviceFile(macA)) == first)
        #expect(macA.store.changeCount(of: everyArea) == changes)
    }

    @Test func syncedMergeRedirectsLateTask() async throws {
        try macA.addTopic("X", sessions: 0, at: clock.now.addingTimeInterval(-86_400))
        try macA.addTopic("Y", sessions: 0, at: clock.now.addingTimeInterval(-80_000))
        await macA.controller.enable(folder: folder)
        clock.advance()
        await macB.controller.enable(folder: folder)
        clock.advance()
        #expect(try macB.topicNames() == ["X", "Y"])

        let (x, y) = (try #require(try macA.topic("X")), try #require(try macA.topic("Y")))
        try macA.store.mergeTopic(x.id, into: y.id, now: clock.now)
        await macA.controller.syncNow()
        clock.advance()

        // B has not synced since; it adds a task to X.
        let bx = try #require(try macB.topic("X"))
        _ = try macB.store.addTask(
            title: "Late", estimatedSessions: 1, topicID: bx.id, deadline: nil, now: clock.now)
        await macB.controller.syncNow()
        clock.advance()
        await macA.controller.syncNow()
        clock.advance()
        await macB.controller.syncNow()

        for mac in [macA, macB] {
            #expect(try mac.topicNames() == ["Y"])
            let tasks = try mac.tasks()
            let late = tasks.first { $0.title == "Late" }
            #expect(try late?.topicID == mac.topic("Y")?.id)
            #expect(late != nil)
            #expect(tasks.count == 3)
        }
    }

    @Test func editPropagates() async throws {
        try await converge()
        let work = try #require(try macA.topic("Work"))
        _ = try macA.store.updateTopic(work.id, name: "Office", now: clock.now)
        await macA.controller.syncNow()
        clock.advance()
        await macB.controller.syncNow()
        #expect(try macB.topicNames() == ["Home", "Office"])
    }

    @Test func deletePropagatesAndStaysDeleted() async throws {
        try await converge()
        await macB.controller.syncNow()
        let earlier = try macB.copyOfStore()

        let home = try #require(try macA.topic("Home"))
        try macA.store.deleteTopic(home.id, now: clock.now)
        clock.advance()
        await macA.controller.syncNow()
        clock.advance()
        await macB.controller.syncNow()
        #expect(try macB.topicNames() == ["Work"])

        // What this Mac published is in its store, so an earlier one comes back as a whole.
        macB = try SyncTestMac(clock: clock, start: .copy(earlier))
        #expect(try macB.topicNames() == ["Home", "Work"])
        clock.advance()
        await macB.controller.enable(folder: folder)
        #expect(isSynced(macB))
        #expect(try macB.topicNames() == ["Work"])
        clock.advance()
        await macB.controller.syncNow()
        clock.advance()
        await macA.controller.syncNow()
        #expect(try macB.topicNames() == ["Work"])
        #expect(try macA.topicNames() == ["Work"])
    }

    @Test func differingSettingsAwaitChoice() async throws {
        try macA.store.setSetting(.focusMinutes, to: .int(50), now: clock.now)
        try macB.store.setSetting(.focusMinutes, to: .int(25), now: clock.now)
        await macA.controller.enable(folder: folder)
        clock.advance()
        await macB.controller.enable(folder: folder)

        #expect(macB.controller.status == .awaitingChoice([
            SettingDifference(label: "Focus length", here: "25 min", there: "50 min"),
        ]))
        #expect(!FileManager.default.fileExists(atPath: deviceFile(macB).path))
        #expect(try !macB.store.syncHasBaseline())

        // Scheduled passes do nothing while awaiting a choice.
        await macB.controller.syncNow()
        #expect(!FileManager.default.fileExists(atPath: deviceFile(macB).path))

        clock.advance()
        await macB.controller.resolveFirstSync(useThisMac: false)
        #expect(isSynced(macB))
        #expect(try macB.store.settings().focusMinutes == 50)
        #expect(FileManager.default.fileExists(atPath: deviceFile(macB).path))
    }

    @Test func recordsMadeWhileChoosingSurvive() async throws {
        try macA.store.setSetting(.focusMinutes, to: .int(50), now: clock.now)
        try macB.store.setSetting(.focusMinutes, to: .int(25), now: clock.now)
        try macA.addTopic("Work", sessions: 1, at: clock.now.addingTimeInterval(-3_600))
        await macA.controller.enable(folder: folder)
        clock.advance()
        await macB.controller.enable(folder: folder)
        guard case .awaitingChoice = macB.controller.status else {
            Issue.record("Expected awaitingChoice, got \(macB.controller.status)")
            return
        }

        clock.advance()
        try macB.addTopic("New", sessions: 1, at: clock.now)
        clock.advance()
        await macB.controller.resolveFirstSync(useThisMac: false)
        #expect(isSynced(macB))
        #expect(try macB.topicNames() == ["New", "Work"])
        #expect(try macB.sessionCount() == 2)
        #expect(try macB.store.settings().focusMinutes == 50)

        clock.advance()
        await macA.controller.syncNow()
        #expect(try macA.topicNames() == ["New", "Work"])
        #expect(try macA.sessionCount() == 2)
        #expect(try macA.store.settings().focusMinutes == 50)
    }

    @Test func cancelFirstSyncWritesNothing() async throws {
        try macA.store.setSetting(.focusMinutes, to: .int(50), now: clock.now)
        await macA.controller.enable(folder: folder)
        clock.advance()
        await macB.controller.enable(folder: folder)
        guard case .awaitingChoice = macB.controller.status else {
            Issue.record("Expected awaitingChoice, got \(macB.controller.status)")
            return
        }
        macB.controller.cancelFirstSync()
        #expect(macB.controller.status == .off)
        #expect(!macB.controller.isEnabled)
        #expect(macB.defaults.data(forKey: SyncBookmark.key) == nil)
        await macB.controller.syncNow()
        #expect(!FileManager.default.fileExists(atPath: deviceFile(macB).path))
        #expect(try macB.store.settings().focusMinutes != 50)
    }

    @Test func unreadableFolderKeepsLocalData() async throws {
        try await converge()
        try FileManager.default.removeItem(at: folder)
        clock.advance()
        await macA.controller.syncNow()
        switch macA.controller.status {
        case .needsFolder, .failed: break
        default: Issue.record("Expected needsFolder or failed, got \(macA.controller.status)")
        }
        #expect(try macA.topicNames() == ["Home", "Work"])
        #expect(try macA.sessionCount() == 3)
        // The deleted folder is not recreated.
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func deferredRadioStationRetriesAndIsNotOverwritten() async throws {
        try await converge()
        await macB.controller.syncNow()
        clock.advance()

        try macA.store.setSetting(.selectedStationId, to: .string("lofi"), now: clock.now)
        await macA.controller.syncNow()
        clock.advance()

        macB.app.radioStopped = false
        await macB.controller.syncNow()
        #expect(try macB.store.settings().selectedStationID == nil)
        let bFile = try DeviceSnapshot.decode(Data(contentsOf: deviceFile(macB)))
        #expect(bFile.settings["radio.selectedStationID"]?.value == .null)
        #expect(bFile.settings["radio.selectedStationID"]?.meta.modifiedAt == .distantPast)

        clock.advance()
        await macA.controller.syncNow()
        #expect(try macA.store.settings().selectedStationID == "lofi")
        let aFile = try DeviceSnapshot.decode(Data(contentsOf: deviceFile(macA)))
        #expect(aFile.settings["radio.selectedStationID"]?.value == .string("lofi"))

        clock.advance()
        macB.app.radioStopped = true
        await macB.controller.syncNow()
        #expect(try macB.store.settings().selectedStationID == "lofi")
        #expect(macB.app.stations == ["lofi"])
    }

    @Test func disableStopsPasses() async throws {
        await macA.controller.enable(folder: folder)
        macA.controller.disable()
        #expect(macA.controller.status == .off)
        #expect(!macA.controller.isEnabled)
        try macA.addTopic("Later", sessions: 0, at: clock.now)
        clock.advance()
        await macA.controller.syncNow()
        let file = try DeviceSnapshot.decode(Data(contentsOf: deviceFile(macA)))
        #expect(file.topics.isEmpty)
    }

    @Test func removeDeviceDeletesItsFile() async throws {
        try await converge()
        try macA.controller.removeDevice(macB.deviceID)
        #expect(!FileManager.default.fileExists(atPath: deviceFile(macB).path))
        #expect(macA.controller.devices.isEmpty)
    }

    @Test func startWithSchedulingDoesNotCrash() async throws {
        let mac = try SyncTestMac(clock: clock, debounce: .seconds(3))
        mac.controller.start()
        #expect(mac.controller.status == .off)
        await mac.controller.enable(folder: folder)
        #expect(mac.controller.isEnabled)
        mac.controller.disable()
        #expect(mac.controller.status == .off)
    }

    @Test func firstSyncWaitsWhileOtherFileIsIncomplete() async throws {
        try macA.store.setSetting(.focusMinutes, to: .int(50), now: clock.now)
        await macA.controller.enable(folder: folder)
        let aFile = deviceFile(macA)
        let good = try Data(contentsOf: aFile)
        try good.prefix(good.count / 2).write(to: aFile)

        clock.advance()
        await macB.controller.enable(folder: folder)
        #expect(macB.controller.status == .waitingForDownload)
        #expect(!FileManager.default.fileExists(atPath: deviceFile(macB).path))
        #expect(try !macB.store.syncHasBaseline())
        #expect(try macB.store.settings().focusMinutes == 25)

        // The next pass, with the file complete, asks the question.
        try good.write(to: aFile)
        clock.advance()
        await macB.controller.syncNow()
        guard case .awaitingChoice = macB.controller.status else {
            Issue.record("Expected awaitingChoice, got \(macB.controller.status)")
            return
        }
    }

    @Test func incompleteFileAfterFirstSyncDoesNotBlock() async throws {
        try await converge()
        let bFile = deviceFile(macB)
        let good = try Data(contentsOf: bFile)
        try good.prefix(good.count / 2).write(to: bFile)
        clock.advance()
        await macA.controller.syncNow()
        #expect(isSynced(macA))
        #expect(try macA.topicNames() == ["Home", "Work"])
    }

    @Test func attentionIsNotifiedOncePerTransition() async throws {
        try await converge()
        try FileManager.default.removeItem(at: folder)
        clock.advance()
        await macA.controller.syncNow()
        #expect(macA.controller.status == .needsFolder)
        clock.advance()
        await macA.controller.syncNow()
        #expect(macA.controller.status == .needsFolder)
        #expect(macA.app.notices.map(\.title) == ["Sync paused"])

        // Back to working, then lost again: a second notice.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        clock.advance()
        await macA.controller.syncNow()
        #expect(isSynced(macA))
        try FileManager.default.removeItem(at: folder)
        clock.advance()
        await macA.controller.syncNow()
        #expect(macA.app.notices.map(\.title) == ["Sync paused", "Sync paused"])
    }

    @Test func awaitingChoiceIsNotified() async throws {
        try macA.store.setSetting(.focusMinutes, to: .int(50), now: clock.now)
        await macA.controller.enable(folder: folder)
        clock.advance()
        await macB.controller.enable(folder: folder)
        #expect(macB.app.notices.map(\.title) == ["Choose which settings to keep"])
        #expect(macA.app.notices.isEmpty)
    }

    @Test func enabledStateIsStoredAndPersisted() async throws {
        #expect(!macA.controller.isEnabled)
        await macA.controller.enable(folder: folder)
        #expect(macA.controller.isEnabled)
        #expect(macA.defaults.bool(forKey: SyncController.enabledKey))
        macA.controller.disable()
        #expect(!macA.controller.isEnabled)
        #expect(!macA.defaults.bool(forKey: SyncController.enabledKey))
    }

    /// An earlier version may leave a merge behind whose topic is there again. The import drops it, so it
    /// neither moves the topic's tasks nor reaches the other Macs.
    @Test func pendingMergeOfLiveTopicIsCleared() async throws {
        let (alive, other) = (UUID(), UUID())
        let created = clock.now.addingTimeInterval(-3_600).milliseconds
        let mac = try SyncTestMac(clock: clock, start: .imported(.rows(
            topics: [
                LegacyTopic(id: alive.uuidString, name: "Alive", colorHex: "#E5533D", createdAtMs: created),
                LegacyTopic(id: other.uuidString, name: "Other", colorHex: "#E5533D", createdAtMs: created),
            ],
            mergedTopics: [LegacyMerge(sourceId: alive.uuidString, targetId: other.uuidString)], now: clock.now)))
        await mac.controller.enable(folder: folder)
        #expect(isSynced(mac))
        #expect(try mac.topicNames() == ["Alive", "Other"])
        let file = try DeviceSnapshot.decode(Data(contentsOf: deviceFile(mac)))
        #expect(file.topics.count == 2)
        #expect(file.topics.allSatisfy { $0.mergedInto == nil && !$0.meta.deleted })
    }

    @Test func passOverManySessionsIsFast() async throws {
        let (topic, task) = (UUID().uuidString, UUID().uuidString)
        let start = clock.now.addingTimeInterval(-5_000 * 1_800 - 86_400).milliseconds
        let mac = try SyncTestMac(clock: clock, start: .imported(.rows(
            topics: [LegacyTopic(id: topic, name: "Big", colorHex: "#E5533D", createdAtMs: start)],
            tasks: [
                LegacyTask(
                    id: task, title: "Big task", estimatedSessions: 1, isDone: false, createdAtMs: start,
                    completedAtMs: nil, deadlineMs: nil, topicId: topic),
            ],
            sessions: (0..<5_000).map { i in
                LegacySession(
                    id: UUID().uuidString, kind: "focus", startedAtMs: start + i * 1_800_000,
                    endedAtMs: start + i * 1_800_000 + 1_500_000, activeSeconds: 1_500, completed: true, taskId: task)
            }, now: clock.now)))
        await mac.controller.enable(folder: folder)
        #expect(isSynced(mac))
        clock.advance()
        let file = try Data(contentsOf: deviceFile(mac))
        #expect(try DeviceSnapshot.decode(file).sessions.count == 5_000)
        let elapsed = await ContinuousClock().measure { await mac.controller.syncNow() }
        print("SyncController benchmark, pass over 5,000 sessions: \(elapsed)")
        #expect(isSynced(mac))
        #expect(try Data(contentsOf: deviceFile(mac)) == file)
        #expect(elapsed < .seconds(4))
    }

    // MARK: What starts a pass

    /// A Mac that runs passes by itself, soon after each change, with everything of `macA`.
    private func scheduled(hooks: CoreStore.Hooks = .init()) async throws -> SyncTestMac {
        try macA.addTopic("Work", sessions: 1, at: clock.now.addingTimeInterval(-3_600))
        await macA.controller.enable(folder: folder)
        clock.advance()
        return try SyncTestMac(clock: clock, debounce: .milliseconds(20), hooks: hooks)
    }

    private func topics(inFileOf mac: SyncTestMac) -> [String] {
        let file = try? DeviceSnapshot.decode(Data(contentsOf: deviceFile(mac)))
        return (file?.topics ?? []).filter { !$0.meta.deleted }.map(\.name).sorted()
    }

    @Test(arguments: ["topic", "task", "session", "goal", "setting", "icon"])
    func aNoticeFromTheCoreSchedulesAPass(change: String) async throws {
        let mac = try await scheduled()
        await mac.controller.enable(folder: folder)
        let before = try Data(contentsOf: deviceFile(mac)), passes = mac.app.radioChecks
        clock.advance()
        let (store, now) = (mac.store, clock.now)
        switch change {
        case "topic": _ = try store.addTopic(name: "New", colorHex: "#E5533D", now: now)
        case "task": _ = try store.setTaskDone(try #require(mac.tasks().first).id, true, now: now)
        case "session":
            _ = try store.timerStart(now: now)
            clock.advance(1_500)
            _ = try store.timerTick(now: clock.now)
        case "goal": try store.setGoal(DailyGoal(kind: .sessions, target: 2), now: now)
        case "setting": try store.setSetting(.idleMinutes, to: .int(5), now: now)
        default: try store.selectIcon("timer", now: now)
        }
        #expect(await eventually { (try? Data(contentsOf: self.deviceFile(mac))) != before })
        #expect(mac.app.radioChecks > passes)
        mac.controller.disable()
    }

    /// The timer of this Mac alone is in no file.
    @Test func theTimerSchedulesNoPass() async throws {
        let mac = try await scheduled()
        await mac.controller.enable(folder: folder)
        let passes = mac.app.radioChecks
        _ = try mac.store.timerStart(now: clock.now)
        try await Task.sleep(for: .milliseconds(200))
        #expect(mac.app.radioChecks == passes)
        mac.controller.disable()
    }

    @Test func aPassDoesNotScheduleItself() async throws {
        let mac = try await scheduled()
        var heard = 0
        let observation = mac.store.observe(everyArea) { heard += 1 }
        await mac.controller.enable(folder: folder)
        #expect(isSynced(mac))
        #expect(try mac.topicNames() == ["Work"])
        // The pass has told of its changes, and the controller had ten times its delay.
        #expect(await eventually { heard > 0 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(mac.app.radioChecks == 1)
        // It still hears of others.
        clock.advance()
        _ = try mac.store.addTopic(name: "New", colorHex: "#E5533D", now: clock.now)
        #expect(await eventually { self.topics(inFileOf: mac) == ["New", "Work"] })
        withExtendedLifetime(observation) {}
        mac.controller.disable()
    }

    /// The edit comes right when the pass tells of its own changes, so both notices are one delivery.
    @Test func anEditDuringAPassIsSentByTheNextPass() async throws {
        let (first, edit) = (FirstCall(), OSAllocatedUnfairLock<(@MainActor @Sendable () -> Void)?>(initialState: nil))
        let mac = try await scheduled(hooks: CoreStore.Hooks(didChange: {
            guard let edit = edit.withLock({ $0 }) else { return }
            first {
                #expect(!Thread.isMainThread)
                DispatchQueue.main.sync { MainActor.assumeIsolated(edit) }
            }
        }))
        let (store, now) = (mac.store, clock.now)
        let seen = SeenStatus()
        edit.withLock {
            $0 = {
                seen.status = mac.controller.status
                _ = try? store.addTopic(name: "Meanwhile", colorHex: "#E5533D", now: now)
            }
        }
        await mac.controller.enable(folder: folder)
        #expect(seen.status == .syncing)
        #expect(await eventually { self.topics(inFileOf: mac) == ["Meanwhile", "Work"] })
        #expect(mac.app.radioChecks == 2)
        mac.controller.disable()
        edit.withLock { $0 = nil }
    }

    /// Another pass asked for while one runs follows it.
    @Test func aPassAskedForDuringAnotherFollows() async throws {
        await macA.controller.enable(folder: folder)
        clock.advance()
        let before = macA.app.radioChecks
        macA.app.onRadioCheck = { [macA] n in
            guard n == before + 1 else { return }
            Task { await macA.controller.syncNow() }
        }
        await macA.controller.syncNow()
        #expect(macA.app.radioChecks == before + 2)
        macA.app.onRadioCheck = nil
    }

    @Test func syncDoesNotStartBeforeImport() async throws {
        let mac = try SyncTestMac(clock: clock, start: .waiting, debounce: .milliseconds(20))
        try SyncBookmark.save(folder, in: mac.defaults)
        mac.defaults.set(true, forKey: SyncController.enabledKey)
        let controller = SyncController(
            store: mac.store, defaults: mac.defaults, app: .init(radioIsStopped: { true }, setRadioStation: { _ in }),
            identity: SyncIdentity(deviceName: "Mac", appVersion: "1"), now: { [clock] in clock.now })
        controller.start()
        #expect(controller.status == .off)
        await controller.syncNow()
        #expect(controller.status == .off)
        await controller.enable(folder: folder)
        #expect(controller.status == .off)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("devices").path))
        #expect(try !mac.store.syncHasBaseline())

        try mac.store.markFreshInstall(now: clock.now)
        await controller.syncNow()
        #expect(controller.status == .synced(clock.now))
        #expect(FileManager.default.fileExists(atPath: deviceFile(mac).path))
        controller.disable()
    }

    // MARK: Files

    /// Changes with every atomic write.
    private func fileNumber(_ mac: SyncTestMac) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: deviceFile(mac).path)[.systemFileNumber] as? Int
    }

    @Test func anIdenticalFileIsNotRewritten() async throws {
        try await converge()
        await macA.controller.syncNow()
        let (file, number) = (try Data(contentsOf: deviceFile(macA)), try fileNumber(macA))
        clock.advance()
        await macA.controller.syncNow()
        #expect(try fileNumber(macA) == number)

        // Other bytes there are replaced, though nothing changed here.
        try Data("?".utf8).write(to: deviceFile(macA))
        await macA.controller.syncNow()
        #expect(try Data(contentsOf: deviceFile(macA)) == file)
        try FileManager.default.removeItem(at: deviceFile(macA))
        await macA.controller.syncNow()
        #expect(try Data(contentsOf: deviceFile(macA)) == file)
    }

    @Test func aFailedFolderWriteIsRetried() async throws {
        try await converge()
        await macB.controller.syncNow()
        let devices = folder.appendingPathComponent("devices").path
        let home = try #require(try macA.topic("Home"))
        try macA.store.deleteTopic(home.id, now: clock.now)
        let before = try Data(contentsOf: deviceFile(macA))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: devices)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: devices) }
        await macA.controller.syncNow()
        guard case .failed = macA.controller.status else {
            Issue.record("Expected failed, got \(macA.controller.status)")
            return
        }
        #expect(try Data(contentsOf: deviceFile(macA)) == before)

        // The delete counted as sent, and is sent now.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: devices)
        clock.advance()
        await macA.controller.syncNow()
        #expect(isSynced(macA))
        #expect(topics(inFileOf: macA) == ["Work"])
        clock.advance()
        await macB.controller.syncNow()
        #expect(try macB.topicNames() == ["Work"])
    }

    @Test func theOwnFileIsNeverReadAsRemote() async throws {
        // Not even a broken one, which would keep a first pass waiting.
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("devices"), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: deviceFile(macA))
        await macA.controller.enable(folder: folder)
        #expect(isSynced(macA))
        #expect(macA.controller.notes.isEmpty && macA.controller.devices.isEmpty)

        // A whole one does not bring back what is gone here.
        let topic = try macA.addTopic("Work", sessions: 0, at: clock.now)
        await macA.controller.syncNow()
        let old = try Data(contentsOf: deviceFile(macA))
        clock.advance()
        try macA.store.deleteTopic(topic.id, now: clock.now)
        await macA.controller.syncNow()
        try old.write(to: deviceFile(macA))
        // A copy of it under another name is this Mac's too.
        try old.write(to: folder.appendingPathComponent("devices/copy.json"))
        clock.advance()
        await macA.controller.syncNow()
        #expect(try macA.topicNames().isEmpty)
        #expect(topics(inFileOf: macA).isEmpty)
        #expect(macA.controller.devices.isEmpty)
    }

    /// A header that can be read, and the rest cut off or wrong: only the core can tell.
    @Test func aSnapshotTheCoreCannotReadIsNoted() async throws {
        await macA.controller.enable(folder: folder)
        let devices = folder.appendingPathComponent("devices")
        try Data(#"{"formatVersion":1,"deviceName":"Odd"}"#.utf8).write(to: devices.appendingPathComponent("odd.json"))
        try Data(#"{"formatVersion":2,"deviceName":"Studio"}"#.utf8).write(to: devices.appendingPathComponent("new.json"))
        try Data().write(to: devices.appendingPathComponent("zero.json"))
        clock.advance()
        await macB.controller.enable(folder: folder)
        #expect(macB.controller.status == .waitingForDownload)
        // In the order of the file names.
        let notes = [
            "Studio uses a newer TuneNook. Update TuneNook on this Mac to sync with it.",
            "Couldn't read odd.json. It will be tried again.", "Couldn't read zero.json. It will be tried again.",
        ]
        #expect(macB.controller.notes == notes)
        #expect(macB.controller.devices.map(\.deviceID) == [macA.deviceID])

        // Who has synced before goes on without them.
        await macA.controller.syncNow()
        #expect(isSynced(macA))
        #expect(macA.controller.notes == notes)
    }

    /// Of iCloud, and only until the first pass is through.
    @Test func aFileStillInICloudIsWaitedFor() async throws {
        let devices = folder.appendingPathComponent("devices")
        try FileManager.default.createDirectory(at: devices, withIntermediateDirectories: true)
        let placeholder = devices.appendingPathComponent(".other.json.icloud")
        try Data("stub".utf8).write(to: placeholder)
        await macA.controller.enable(folder: folder)
        #expect(macA.controller.status == .waitingForDownload)
        #expect(macA.controller.notes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: deviceFile(macA).path))
        try FileManager.default.removeItem(at: placeholder)
        await macA.controller.syncNow()
        #expect(isSynced(macA))
        try Data("stub".utf8).write(to: placeholder)
        await macA.controller.syncNow()
        #expect(isSynced(macA))
    }

    // MARK: What the app does after a pass

    @Test func theRadioEffectIsSkippedWhilePlaying() async throws {
        try await converge()
        await macB.controller.syncNow()
        try macA.store.setSetting(.selectedStationId, to: .string("fluid"), now: clock.now)
        await macA.controller.syncNow()
        clock.advance()
        // Stopped when the pass begins, and on by the time it is done.
        let checks = macB.app.radioChecks
        macB.app.onRadioCheck = { [macB] n in if n == checks + 2 { macB.app.radioStopped = false } }
        await macB.controller.syncNow()
        #expect(macB.app.radioChecks == checks + 2)
        #expect(macB.app.stations.isEmpty)
        #expect(try macB.store.settings().selectedStationID == "fluid")
        macB.app.onRadioCheck = nil

        // It is not lost: a pass that finds the radio stopped gives it the station, once.
        await macB.controller.syncNow()
        #expect(macB.app.stations.isEmpty)
        macB.app.radioStopped = true
        await macB.controller.syncNow()
        #expect(macB.app.stations == ["fluid"])
        await macB.controller.syncNow()
        #expect(macB.app.stations == ["fluid"])
    }

    @Test func aSkippedStationDoesNotUndoAPickMadeSince() async throws {
        try await converge()
        await macB.controller.syncNow()
        try macA.store.setSetting(.selectedStationId, to: .string("fluid"), now: clock.now)
        await macA.controller.syncNow()
        clock.advance()
        let checks = macB.app.radioChecks
        macB.app.onRadioCheck = { [macB] n in if n == checks + 2 { macB.app.radioStopped = false } }
        await macB.controller.syncNow()
        macB.app.onRadioCheck = nil
        clock.advance()
        try macB.store.setSetting(.selectedStationId, to: .string("lofi"), now: clock.now)
        macB.app.radioStopped = true
        await macB.controller.syncNow()
        #expect(macB.app.stations.isEmpty)
        // Nor if that station is picked and left again.
        try macB.store.setSetting(.selectedStationId, to: .string("fluid"), now: clock.now)
        await macB.controller.syncNow()
        #expect(macB.app.stations.isEmpty)
    }

    @Test func aStationPickedDuringAPassIsKept() async throws {
        try await converge()
        await macB.controller.syncNow()
        try macA.store.setSetting(.selectedStationId, to: .string("fluid"), now: clock.now)
        await macA.controller.syncNow()
        clock.advance()
        let checks = macB.app.radioChecks
        macB.app.onRadioCheck = { [macB, clock] n in
            guard n == checks + 2 else { return }
            try? macB.store.setSetting(.selectedStationId, to: .string("lofi"), now: clock.now)
        }
        await macB.controller.syncNow()
        #expect(macB.app.stations.isEmpty)
        #expect(try macB.store.settings().selectedStationID == "lofi")
        macB.app.onRadioCheck = nil
    }

    /// The radio saves a station it is given. Here it has it from the store, so that is no change to send.
    @Test func aStationFromAnotherMacIsNotSavedAgain() async throws {
        try await converge()
        await macB.controller.syncNow()
        let settings = SettingsStore(store: macB.store, clock: { [clock] in clock.now })
        let radio = RadioPlayer(selectedID: settings.selectedStationID, onSelect: settings.saveStation)
        let station = try #require(radio.stations.last { $0.id != radio.selectedStationID }).id
        // The station the radio falls back to is nobody's choice.
        #expect(try macB.store.settings().selectedStationID == nil)
        try macA.store.setSetting(.selectedStationId, to: .string(station), now: clock.now)
        await macA.controller.syncNow()
        clock.advance()
        await macB.controller.syncNow()
        #expect(macB.app.stations == [station])
        let file = try Data(contentsOf: deviceFile(macB)), changes = macB.store.changeCount(of: everyArea)
        clock.advance()
        radio.selectedStationID = station
        #expect(radio.selectedStationID == station)
        #expect(macB.store.changeCount(of: everyArea) == changes)
        await macB.controller.syncNow()
        #expect(try Data(contentsOf: deviceFile(macB)) == file)
    }

    @Test func aTaskDeletedUnderTheTimerIsNotified() async throws {
        try await converge()
        await macB.controller.syncNow()
        let settings = SettingsStore(store: macB.store, clock: { [clock] in clock.now })
        let engine = TimerEngine(store: macB.store, settings: settings, clock: { [clock] in clock.now })
        let task = try #require(try macB.tasks().first { $0.title == "Work task" })
        engine.startFocus(on: TimerTask(id: task.id, title: task.title))
        #expect(engine.currentTaskID == task.id)

        try macA.store.deleteTask(task.id, now: clock.now)
        await macA.controller.syncNow()
        clock.advance()
        await macB.controller.syncNow()
        #expect(macB.app.deletedTasks == ["Work task"])
        // The session goes on without a task.
        #expect(await eventually { engine.currentTaskID == nil })
        #expect(engine.isRunning)
        clock.advance()
        await macB.controller.syncNow()
        #expect(macB.app.deletedTasks == ["Work task"])
    }

    @Test func aRemoteChangeRefreshesTheFacades() async throws {
        try await converge()
        await macB.controller.syncNow()
        let now = { [clock] in clock.now }
        let tasks = TaskStore(store: macB.store, clock: now)
        let settings = SettingsStore(store: macB.store, clock: now)
        let engine = TimerEngine(store: macB.store, settings: settings, clock: now)
        #expect(engine.remaining == 25 * 60)

        let work = try #require(try macA.topic("Work"))
        _ = try macA.store.updateTopic(work.id, name: "Office", now: clock.now)
        _ = try macA.store.addTask(
            title: "From A", estimatedSessions: 1, topicID: work.id, deadline: nil, now: clock.now)
        try macA.store.setSetting(.focusMinutes, to: .int(50), now: clock.now)
        try macA.store.setGoal(DailyGoal(kind: .sessions, target: 7), now: clock.now)
        try macA.store.selectIcon("timer", now: clock.now)
        await macA.controller.syncNow()
        clock.advance()
        await macB.controller.syncNow()
        #expect(await eventually { tasks.topics.map(\.name).contains("Office") })
        #expect(tasks.openTasks.map(\.title).contains("From A"))
        #expect(await eventually { settings.focusMinutes == 50 && settings.goal.target == 7 })
        #expect(await eventually { settings.rewardState.selectedID == "timer" })
        #expect(engine.remaining == 50 * 60)
    }

    // MARK: What the user does during a pass

    /// Runs `body` once the next pass of `mac` is in its store call.
    private func duringTheStoreCall(of mac: SyncTestMac, _ body: @escaping @MainActor () async -> Void) {
        let checks = mac.app.radioChecks
        mac.app.onRadioCheck = { n in
            // The last thing a pass does on the main actor before the call.
            if n == checks + 1 { Task { await body() } }
        }
    }

    private func makeFolder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aFolderChosenDuringTheFirstPassIsAskedAbout() async throws {
        let second = try makeFolder("second")
        let macC = try SyncTestMac(clock: clock)
        try macA.store.setSetting(.focusMinutes, to: .int(50), now: clock.now)
        try macC.store.setSetting(.focusMinutes, to: .int(40), now: clock.now)
        await macA.controller.enable(folder: folder)
        await macC.controller.enable(folder: second)
        clock.advance()

        var atChange: SyncController.Status?
        duringTheStoreCall(of: macB) { [macB] in
            atChange = macB.controller.status
            await macB.controller.enable(folder: second)
        }
        await macB.controller.enable(folder: folder)
        #expect(atChange == .syncing)
        // Of the new folder only.
        #expect(macB.controller.status == .awaitingChoice([
            SettingDifference(label: "Focus length", here: "25 min", there: "40 min"),
        ]))
        #expect(macB.controller.devices.map(\.deviceID) == [macC.deviceID])
        #expect(macB.app.notices.count == 1)
        #expect(try !macB.store.syncHasBaseline())
        for url in [folder, second] {
            #expect(!FileManager.default.fileExists(atPath: url.appendingPathComponent("devices/\(macB.deviceID).json").path))
        }
    }

    /// The store counts the pass as sent, so the one over the new folder has to send all of it.
    @Test func aPassDoneForAnotherFolderIsWrittenToTheNewOneOnly() async throws {
        try await converge()
        await macB.controller.syncNow()
        let second = try makeFolder("second")
        let before = try Data(contentsOf: deviceFile(macB))
        try macA.addTopic("New", sessions: 1, at: clock.now)
        try macA.store.setSetting(.selectedStationId, to: .string("fluid"), now: clock.now)
        await macA.controller.syncNow()
        clock.advance()
        try macB.addTopic("Own", sessions: 0, at: clock.now)

        duringTheStoreCall(of: macB) { [macB] in await macB.controller.enable(folder: second) }
        await macB.controller.syncNow()
        #expect(isSynced(macB))
        #expect(try Data(contentsOf: deviceFile(macB)) == before)
        let file = try DeviceSnapshot.decode(
            Data(contentsOf: second.appendingPathComponent("devices/\(macB.deviceID).json")))
        #expect(file.topics.map(\.name).sorted() == ["Home", "New", "Own", "Work"])
        #expect(macB.controller.devices.isEmpty)
        // What the store tells only once is done all the same.
        #expect(macB.app.stations == ["fluid"])
    }

    /// The store takes the pass as a whole, but the folder is left alone once sync is off.
    @Test func aPassInTheStoreWhenSyncIsTurnedOffFinishesThereOnly() async throws {
        try await converge()
        await macB.controller.syncNow()
        try macA.addTopic("New", sessions: 1, at: clock.now)
        await macA.controller.syncNow()
        clock.advance()
        let before = try Data(contentsOf: deviceFile(macB))
        duringTheStoreCall(of: macB) { [macB] in macB.controller.disable() }
        await macB.controller.syncNow()
        #expect(macB.controller.status == .off)
        #expect(try macB.topicNames() == ["Home", "New", "Work"])
        #expect(try Data(contentsOf: deviceFile(macB)) == before)

        macB.app.onRadioCheck = nil
        await macB.controller.enable(folder: folder)
        #expect(isSynced(macB))
        #expect(topics(inFileOf: macB) == ["Home", "New", "Work"])
    }

    // MARK: A store in use

    @Test func aStoreThatStaysBusyFailsThePassOnly() async throws {
        try await converge()
        let other = try OtherConnection(to: macA.storeURL)
        try macA.store.setSetting(.idleMinutes, to: .int(5), now: clock.now)
        let before = try Data(contentsOf: deviceFile(macA))
        try other.lock()
        await macA.controller.syncNow()
        #expect(macA.controller.status == .storeInUse)
        // The next pass may well get through, so the user is not called.
        #expect(macA.app.notices.isEmpty)
        #expect(try Data(contentsOf: deviceFile(macA)) == before)
        try other.unlock()
        await macA.controller.syncNow()
        #expect(isSynced(macA))
        #expect(try Data(contentsOf: deviceFile(macA)) != before)
    }

    @Test func aStoreInUseHidesNoNoteOfTheFolder() async throws {
        try await converge()
        let devices = folder.appendingPathComponent("devices")
        // Only the core can tell that this one is not whole.
        try Data(#"{"formatVersion":1,"deviceName":"Odd"}"#.utf8).write(to: devices.appendingPathComponent("odd.json"))
        await macA.controller.syncNow()
        let odd = "Couldn't read odd.json. It will be tried again."
        #expect(macA.controller.notes == [odd])

        try Data(#"{"formatVersion":2,"deviceName":"Studio"}"#.utf8).write(to: devices.appendingPathComponent("new.json"))
        let other = try OtherConnection(to: macA.storeURL)
        try other.lock()
        await macA.controller.syncNow()
        #expect(macA.controller.status == .storeInUse)
        #expect(macA.controller.notes == [
            "Studio uses a newer TuneNook. Update TuneNook on this Mac to sync with it.", odd,
        ])
        try other.unlock()
        try FileManager.default.removeItem(at: devices.appendingPathComponent("odd.json"))
        try FileManager.default.removeItem(at: devices.appendingPathComponent("new.json"))
        await macA.controller.syncNow()
        #expect(macA.controller.notes.isEmpty)
    }
}
