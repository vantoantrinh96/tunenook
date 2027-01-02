import Foundation
import SwiftData
import Testing
@testable import TuneNook

private typealias Topic = LegacyStore.Topic
private typealias TodoTask = LegacyStore.TodoTask
private typealias FocusSession = LegacyStore.FocusSession

private func container(at url: URL) throws -> ModelContainer {
    try ModelContainer(
        for: Topic.self, TodoTask.self, FocusSession.self, configurations: ModelConfiguration(url: url))
}

@MainActor
struct LegacyImportTests {
    // MARK: Every row

    /// Compares what the core shows with what SwiftData finds in another copy of the same store.
    private func expectSameRows(_ mac: OldMac, _ store: CoreStore) throws {
        let copy = try OldMac()
        try FileManager.default.copyItem(at: mac.storeURL, to: copy.storeURL)
        let context = ModelContext(try container(at: copy.storeURL))

        let topics = Dictionary(uniqueKeysWithValues: try store.topics().map { ($0.id, $0) })
        let oldTopics = try context.fetch(FetchDescriptor<Topic>())
        #expect(topics.count == oldTopics.count)
        for old in oldTopics {
            let new = try #require(topics[old.syncID])
            #expect(new.name == old.name)
            #expect(new.colorHex == old.colorHex)
            #expect(new.createdAt == old.createdAt.syncMillis)
            #expect(new.openTasks == old.tasks.filter { !$0.isDone }.count)
            #expect(new.doneTasks == old.tasks.filter(\.isDone).count)
        }

        let tasks = Dictionary(uniqueKeysWithValues: try store.allTasks().map { ($0.id, $0) })
        let oldTasks = try context.fetch(FetchDescriptor<TodoTask>())
        #expect(tasks.count == oldTasks.count)
        for old in oldTasks {
            let new = try #require(tasks[old.syncID])
            #expect(new.title == old.title)
            #expect(new.estimatedSessions == old.estimatedSessions)
            #expect(new.actualSessions == old.sessions.filter { $0.completed && $0.kindRaw == "focus" }.count)
            #expect(new.isDone == old.isDone)
            #expect(new.createdAt == old.createdAt.syncMillis)
            #expect(new.completedAt == old.completedAt?.syncMillis)
            #expect(new.deadline == old.deadline?.syncMillis)
            #expect(new.topicID == old.topic?.syncID)
        }

        let sessions = Dictionary(uniqueKeysWithValues: try store.allSessions().map { ($0.id, $0) })
        let oldSessions = try context.fetch(FetchDescriptor<FocusSession>())
        #expect(sessions.count == oldSessions.count)
        for old in oldSessions {
            let new = try #require(sessions[old.syncID])
            #expect(new.kind.rawValue == old.kindRaw)
            #expect(new.startedAt == old.startedAt.syncMillis)
            #expect(new.endedAt == old.endedAt.syncMillis)
            #expect(new.activeDuration == old.activeSeconds)
            #expect(new.completed == old.completed)
            #expect(new.taskID == old.task?.syncID)
        }
    }

    @Test func importsTheFixtureStore() throws {
        let mac = try OldMac("legacy")
        let store = try mac.imported()
        try expectSameRows(mac, store)

        // The fixture itself, so that an empty one can't pass.
        #expect(try store.topics().map(\.name).sorted()
            == ["Công việc / dự án 🎸", "Empty topic", "Nhà cửa", "Đọc sách \"mỗi ngày\"", "日本語"].sorted())
        #expect(try store.allTasks().count == 10)
        let sessions = try store.allSessions()
        #expect(sessions.count == 26)
        #expect(Set(sessions.map(\.kind)) == Set(SessionKind.allCases))
        #expect(sessions.contains { $0.activeDuration == 0 })
        #expect(sessions.contains { $0.activeDuration == 611.123_456 && !$0.completed })
        #expect(sessions.contains { $0.kind == .focus && $0.taskID == nil })

        #expect(try store.goal() == DailyGoal(kind: .minutes, target: 150))
        #expect(try store.settings() == SyncedSettings(
            focusMinutes: 50, shortBreakMinutes: 5, longBreakMinutes: 15, longBreakInterval: 3,
            autoStartBreaks: false, autoStartFocus: false, pauseOnLock: true, idleMinutes: 5,
            breakAction: .switchStation, breakStationID: "dronezone", selectedStationID: "fluid",
            celebrationLevel: .everySession, dayStartHour: 4, menuBarIcon: "flame"))
        #expect(try store.rewardState().unlockedIDs == ["flame", "leaf", "note", "timer"])
        #expect(try store.rewardState().selectedID == "flame")
        #expect(try store.syncHasBaseline())
    }

    @Test func importsRowsThatAreOnlyInTheLog() throws {
        let writer = try OldMac()
        let container = try container(at: writer.storeURL)
        let context = ModelContext(container)
        let topic = Topic(name: "Work", colorHex: "#123456", createdAt: importTime)
        context.insert(topic)
        for n in 0..<20 {
            let task = TodoTask(title: "Task \(n)", estimatedSessions: n + 1, topic: topic, createdAt: importTime)
            context.insert(task)
            context.insert(FocusSession(
                kindRaw: "focus", startedAt: importTime, endedAt: importTime, activeSeconds: Double(n), completed: true,
                task: task))
        }
        try context.save()

        // As if the app had been stopped here: its store is still open.
        let mac = try OldMac()
        for name in try FileManager.default.contentsOfDirectory(atPath: writer.folder.path) {
            try FileManager.default.copyItem(
                at: writer.folder.appendingPathComponent(name), to: mac.folder.appendingPathComponent(name))
        }
        let log = try Data(contentsOf: URL(filePath: mac.storeURL.path + "-wal"))
        #expect(log.range(of: Data("Task 19".utf8)) != nil)
        #expect(try Data(contentsOf: mac.storeURL).range(of: Data("Task 19".utf8)) == nil)

        let before = try mac.files()
        let store = try mac.imported()
        #expect(try mac.files() == before)
        #expect(try store.topics().map(\.openTasks) == [20])
        #expect(try Set(store.allTasks().map(\.title)) == Set((0..<20).map { "Task \($0)" }))
        #expect(try store.allSessions().count == 20)

        // The log is beside the file, not beside a link to it.
        let linked = try OldMac()
        try FileManager.default.createSymbolicLink(at: linked.storeURL, withDestinationURL: mac.storeURL)
        #expect(try linked.imported().allTasks().count == 20)
        #expect(try mac.files() == before)
        withExtendedLifetime(container) {}
    }

    @Test func theOldStoreIsByteIdenticalAfterImport() throws {
        for fixture in ["legacy", "legacy-changed", "legacy-duplicates", "legacy-v0.8", "legacy-v0.9"] {
            let mac = try OldMac(fixture)
            let (files, defaults) = (try mac.files(), mac.defaults.dictionaryRepresentation() as NSDictionary)
            _ = try mac.imported()
            #expect(try mac.files() == files, "\(fixture)")
            #expect(mac.defaults.dictionaryRepresentation() as NSDictionary == defaults, "\(fixture)")
        }
    }

    @Test func aStoreThatMayOnlyBeReadIsImported() throws {
        let mac = try OldMac("legacy")
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: mac.storeURL.path)
        #expect(try mac.imported().topics().count == 5)
    }

    @Test func theCopyIsRemoved() throws {
        func copies() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
                .filter { $0.hasPrefix("tunenook-import-") }
        }
        let before = try copies()
        _ = try OldMac("legacy").imported()
        let broken = try OldMac("legacy-newer")
        _ = broken.run(try broken.open())
        #expect(try copies() == before)
    }

    // MARK: Old shapes

    @Test func duplicateSyncIDsAreAllImported() throws {
        let mac = try OldMac("legacy-duplicates")
        let store = try mac.imported()
        let topics = try store.topics()
        #expect(topics.map(\.name) == ["Topic 0", "Topic 1", "Topic 2", "Topic 3"])
        #expect(topics.map(\.openTasks) == [2, 2, 2, 2])
        let tasks = try store.allTasks()
        #expect(Set(tasks.map(\.title)).count == 8)
        #expect(Set(tasks.map(\.id)).count == 8)
        for task in tasks {
            let topic = try #require(topics.first { $0.id == task.topicID })
            #expect(task.title.dropFirst(5).prefix(1) == topic.name.dropFirst(6))
            #expect(task.actualSessions == 1)
        }
        #expect(try store.allSessions().count == 8)

        // The oldest keeps the ID that all of them had.
        let old = ModelContext(try container(at: mac.storeURL))
        let shared = try old.fetch(FetchDescriptor<Topic>()).first { $0.name == "Topic 2" }?.syncID
        #expect(topics.first { $0.name == "Topic 0" }?.id == shared)
    }

    /// 0.3 to 0.8 had no `syncID`, so SwiftData gives every row the same. Both had deadlines on topics, which
    /// 0.10 dropped.
    @Test(arguments: ["legacy-v0.8", "legacy-v0.9"])
    func importsStoresFromBefore010(fixture: String) throws {
        let store = try OldMac(fixture).imported()
        let topics = try store.topics()
        #expect(topics.map(\.name) == ["T0", "T1", "T2"])
        #expect(topics.map(\.openTasks) == [2, 2, 2])
        for task in try store.allTasks() {
            let topic = try #require(topics.first { $0.id == task.topicID })
            #expect(task.title.dropFirst().prefix(1) == topic.name.dropFirst())
            #expect(task.actualSessions == 1)
            #expect(task.deadline == nil)
        }
        #expect(try store.allSessions().count == 6)
    }

    @Test func tasksWithoutATopicGetOne() throws {
        let mac = try OldMac("legacy")
        do {
            let context = ModelContext(try container(at: mac.storeURL))
            context.insert(TodoTask(title: "Loose", estimatedSessions: 1, topic: nil, createdAt: importTime))
            try context.save()
        }
        let store = try mac.imported()
        let topic = try #require(store.topics().first { $0.name == "No topic" })
        #expect(topic.colorHex == TopicPalette.colors.last)
        #expect(try store.allTasks().filter { $0.topicID == topic.id }.map(\.title) == ["Loose"])
        #expect(try store.topics().count == 6)
    }

    // MARK: Sync

    @Test func firstPassAfterImportWritesTheBaselineBytes() async throws {
        let mac = try OldMac("legacy")
        let baseline = try Data(contentsOf: mac.baselineURL)
        // Within a day the file keeps its time.
        let now = try DeviceSnapshot.decode(baseline).exportedAt.addingTimeInterval(3_600)
        let store = try mac.imported(now: now)
        #expect(try await store.firstPass(now: now) == baseline)
        #expect(try await store.firstPass(now: now.addingTimeInterval(60)) == baseline)
    }

    /// What 0.17.3 wrote after changes its last pass had not seen.
    @Test func firstPassAfterImportWritesWhatTheEarlierVersionWould() async throws {
        let mac = try OldMac("legacy-changed")
        let expected = try Data(contentsOf: mac.folder.appendingPathComponent("expected-first-pass.json"))
        let now = try DeviceSnapshot.decode(expected).exportedAt
        let store = try mac.imported(now: now)
        try expectSameRows(mac, store)
        #expect(try await store.firstPass(now: now) == expected)
    }

    @Test func aDeleteAfterTheImportReachesTheOtherMacs() async throws {
        let mac = try OldMac("legacy")
        let store = try mac.imported()
        let task = try #require(store.allTasks().first { $0.title == "漢字 50" })
        try store.deleteTask(task.id, now: importTime)
        let file = try DeviceSnapshot.decode(await store.firstPass(now: importTime))
        #expect(file.tasks.first { $0.id == task.id }?.meta.deleted == true)
    }

    @Test func aMacThatNeverSyncedHasNoBaseline() throws {
        let mac = try OldMac("legacy")
        try FileManager.default.removeItem(at: mac.baselineURL)
        #expect(try !mac.imported().syncHasBaseline())
        // As the earlier version took a file it couldn't read.
        let other = try OldMac("legacy")
        try Data("{".utf8).write(to: other.baselineURL)
        #expect(try !other.imported().syncHasBaseline())
    }

    @Test func theStoreKeepsTheIDOfThisMac() throws {
        let mac = try OldMac("legacy")
        #expect(try mac.open().deviceID == "B953B596-55BF-4A45-A81B-E0A4B2595B7E")

        // A new one is not written to the old defaults.
        let new = try OldMac()
        #expect(UUID(uuidString: try new.open().deviceID) != nil)
        #expect(new.defaults.string(forKey: LegacyDefaults.deviceIDKey) == nil)
    }

    /// It was opened before the earlier version had an ID, and its import failed.
    @Test func aWaitingStoreTakesTheIDOfThisMac() throws {
        for fixture in ["legacy", nil] {
            let mac = try OldMac(fixture)
            let id = mac.defaults.string(forKey: LegacyDefaults.deviceIDKey) ?? "this-mac"
            mac.defaults.removeObject(forKey: LegacyDefaults.deviceIDKey)
            let store = try mac.open()
            #expect(store.deviceID != id)
            mac.defaults.set(id, forKey: LegacyDefaults.deviceIDKey)
            #expect(mac.run(store) == .ready)
            #expect(store.deviceID == id)
            #expect(try mac.open().deviceID == id)
        }
    }

    @Test func aStoreInUseKeepsItsID() throws {
        let mac = try OldMac("legacy")
        mac.defaults.set("another", forKey: LegacyDefaults.deviceIDKey)
        let store = try mac.open()
        _ = try store.addTopic(name: "Mine", colorHex: "#123456", now: importTime)
        mac.defaults.set("this-mac", forKey: LegacyDefaults.deviceIDKey)
        guard case .failed(let failure) = mac.run(store) else {
            Issue.record("it was imported")
            return
        }
        #expect(failure.cause == .rejected)
        #expect(store.deviceID == "another")
        #expect(try store.topics().map(\.name) == ["Mine"])
    }

    // MARK: The gate

    @Test func aFreshInstallStartsEmptyWithTheMarker() throws {
        let mac = try OldMac()
        let store = try mac.open()
        #expect(mac.run(store) == .ready)
        #expect(try store.importState() == .fresh)
        #expect(try store.topics().isEmpty)
        #expect(try mac.files().isEmpty)
        #expect(mac.run(store) == .ready)
    }

    @Test func aStoreIsImportedOnce() throws {
        let mac = try OldMac("legacy")
        let store = try mac.imported()
        _ = try store.addTopic(name: "New", colorHex: "#123456", now: importTime)
        #expect(mac.run(store) == .ready)
        #expect(try store.topics().count == 6)
        // Nor does it need the old files any more.
        try FileManager.default.removeItem(at: mac.storeURL)
        #expect(mac.run(store) == .ready)
        #expect(try store.importState() == .done)
    }

    @Test func aCorruptStoreFailsAndLeavesNoMarker() throws {
        let whole = try Data(contentsOf: OldMac.fixture("legacy").appendingPathComponent("default.store"))
        // Not a database, half a store, and one with pages overwritten.
        var overwritten = whole
        overwritten.replaceSubrange(4_096 * 3 ..< 4_096 * 12, with: Data(repeating: 0xA5, count: 4_096 * 9))
        for broken in [Data("no store".utf8), whole.prefix(whole.count / 2), overwritten] {
            let mac = try OldMac("legacy")
            try broken.write(to: mac.storeURL)
            #expect(try mac.failure()?.cause == .damaged)
            let store = try mac.open()

            // Once the file is whole again, a retry takes it over.
            try whole.write(to: mac.storeURL)
            #expect(mac.run(store) == .ready)
            #expect(try store.topics().count == 5)
        }
    }

    /// SwiftData would open it and drop what it doesn't know.
    @Test func aStoreOfANewerVersionFails() throws {
        #expect(try OldMac("legacy-newer").failure()?.cause == .newerVersion)
    }

    @Test func aStoreWithOtherTablesFails() throws {
        for sql in ["CREATE TABLE other (id INTEGER)", "CREATE TABLE ZTOPIC (Z_PK INTEGER, ZNAME VARCHAR)"] {
            let mac = try OldMac()
            try mac.makeStore(sql)
            #expect(try mac.failure()?.cause == .unknownContents)
        }
    }

    /// The log may hold all that is left.
    @Test func aStoreCutOffToNothingWithALogFails() throws {
        let mac = try OldMac()
        try Data().write(to: mac.storeURL)
        try Data(repeating: 1, count: 100).write(to: URL(filePath: mac.storeURL.path + "-wal"))
        #expect(try mac.failure()?.cause == .damaged)
    }

    /// With tables or without, and not there at all.
    @Test func aLogWithoutItsStoreFails() throws {
        let garbage = Data(repeating: 0xA5, count: 5_000)
        for fixture in ["legacy", nil] {
            let mac = try OldMac(fixture)
            try? FileManager.default.removeItem(at: mac.storeURL)
            try garbage.write(to: mac.logURL)
            let failure = try mac.failure()
            #expect(failure?.cause == .damaged)
            #expect(failure?.oldStoreURL == mac.storeURL)

            // A file with nothing in it yet.
            try mac.makeStore("PRAGMA user_version = 1")
            try garbage.write(to: mac.logURL)
            #expect(try mac.failure()?.cause == .damaged)
        }
        // An empty log says nothing.
        let mac = try OldMac()
        try Data().write(to: mac.logURL)
        let store = try mac.open()
        #expect(mac.run(store) == .ready)
        #expect(try store.importState() == .fresh)
    }

    /// No rows, a baseline that has some, and a log: whether that can be read makes the difference between
    /// rows that were lost and ones the user deleted.
    @Test func rowsLostWithTheLogAreNotDeletedOnOtherMacs() async throws {
        let mac = try OldMac("legacy")
        let published = try DeviceSnapshot.decode(Data(contentsOf: mac.baselineURL))
        let source = try OldMac("legacy")
        let container = try container(at: source.storeURL)
        let context = ModelContext(container)
        for session in try context.fetch(FetchDescriptor<FocusSession>()) { context.delete(session) }
        for task in try context.fetch(FetchDescriptor<TodoTask>()) { context.delete(task) }
        for topic in try context.fetch(FetchDescriptor<Topic>()) { context.delete(topic) }
        try context.save()
        // As if the app had been stopped here, so the deletes are only in the log.
        for (from, to) in [(source.storeURL, mac.storeURL), (source.logURL, mac.logURL)] {
            try? FileManager.default.removeItem(at: to)
            try FileManager.default.copyItem(at: from, to: to)
        }
        let log = try Data(contentsOf: mac.logURL)
        #expect(!log.isEmpty)
        let store = try mac.imported()
        #expect(try store.topics().isEmpty)
        let file = try DeviceSnapshot.decode(await store.firstPass(now: importTime))
        let live = Set(published.topics.filter { !$0.meta.deleted }.map(\.id))
        #expect(!live.isEmpty)
        #expect(Set(file.topics.filter(\.meta.deleted).map(\.id)).isSuperset(of: live))
        #expect(file.topics.allSatisfy { $0.meta.deleted })

        // The same store with no rows in the file, and a log that can't be read.
        let lost = try OldMac("legacy")
        for url in [lost.storeURL, lost.logURL] { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.copyItem(at: mac.storeURL, to: lost.storeURL)
        try lost.makeStore("DELETE FROM ZFOCUSSESSION; DELETE FROM ZTODOTASK; DELETE FROM ZTOPIC")
        try? FileManager.default.removeItem(at: lost.logURL)
        #expect(try lost.imported().topics().isEmpty)
        let damaged = try OldMac("legacy")
        for url in [damaged.storeURL, damaged.logURL] { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.copyItem(at: lost.storeURL, to: damaged.storeURL)
        var broken = log
        broken[broken.startIndex + 9] ^= 1
        try broken.write(to: damaged.logURL)
        #expect(try damaged.failure()?.cause == .damaged)
        withExtendedLifetime(container) {}
    }

    @Test func aStoreOutOfReachIsNotAFreshInstall() throws {
        let mac = try OldMac("legacy")
        let store = try mac.open()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: mac.folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mac.folder.path) }
        guard case .failed(let failure) = mac.run(store) else {
            Issue.record("the store was taken for missing")
            return
        }
        #expect(failure.cause == .temporary)
        #expect(failure.oldStoreURL == mac.storeURL)
        try store.expectNothing()
    }

    /// An import without it is for good, and would bring deleted records back.
    @Test func aBaselineOutOfReachFails() throws {
        let mac = try OldMac("legacy")
        let store = try mac.open()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: mac.baselineURL.path)
        guard case .failed(let failure) = mac.run(store) else {
            Issue.record("the baseline was taken for missing")
            return
        }
        #expect(failure.cause == .temporary)
        try store.expectNothing()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: mac.baselineURL.path)
        #expect(mac.run(store) == .ready)
        #expect(try store.syncHasBaseline())
    }

    // MARK: No rows

    /// An empty file, and a database in which nothing was made.
    @Test(arguments: [false, true])
    func anEmptyStoreIsImportedWithoutTheBaseline(isDatabase: Bool) async throws {
        let mac = try OldMac("legacy")
        try FileManager.default.removeItem(at: mac.storeURL)
        if isDatabase {
            try mac.makeStore("PRAGMA journal_mode = WAL; CREATE TABLE a (b); DROP TABLE a")
        } else {
            try Data().write(to: mac.storeURL)
        }
        let before = try mac.files()
        let store = try mac.imported()
        #expect(try mac.files() == before)
        try await expectOnlyDefaults(store)
    }

    @Test func aMissingStoreLeavesTheDefaultsToImport() async throws {
        let mac = try OldMac("legacy")
        try FileManager.default.removeItem(at: mac.storeURL)
        let store = try mac.imported()
        #expect(try !LegacyStore.exists(at: mac.storeURL))
        try await expectOnlyDefaults(store)
    }

    /// Those of `legacy`, and nothing that would delete records on other Macs.
    private func expectOnlyDefaults(_ store: CoreStore) async throws {
        #expect(try store.topics().isEmpty)
        #expect(try store.allSessions().isEmpty)
        #expect(try store.goal() == DailyGoal(kind: .minutes, target: 150))
        #expect(try store.settings().focusMinutes == 50)
        #expect(try store.settings().dayStartHour == 4)
        #expect(try store.rewardState().selectedID == "flame")
        #expect(try store.rewardState().unlockedIDs == ["flame", "leaf", "note", "timer"])
        #expect(try !store.syncHasBaseline())
        let file = try DeviceSnapshot.decode(await store.firstPass(now: importTime))
        #expect(file.topics.isEmpty && file.tasks.isEmpty && file.sessions.isEmpty)
        #expect(file.goals.count == 3)
        #expect(file.goals.allSatisfy { !$0.meta.deleted })
        #expect(file.settings.values.allSatisfy { !$0.meta.deleted && $0.meta.modifiedAt == .distantPast })
    }

    @Test func anyImportedDefaultIsEarlierData() throws {
        let values: [String: Any] = [
            "timer.focusMinutes": 25, "goals.dayStartHour": 0, "goals.history": Data(), "rewards.menuBarIcon": "note",
            "rewards.unlockedIcons": ["note"], "music.breakStationID": "fluid",
        ]
        for (key, value) in values {
            let mac = try OldMac()
            mac.defaults.set(value, forKey: key)
            _ = try mac.imported()
        }
        // The ID alone is made by the first start.
        let mac = try OldMac()
        mac.defaults.set("this-mac", forKey: LegacyDefaults.deviceIDKey)
        let store = try mac.open()
        #expect(mac.run(store) == .ready)
        #expect(try store.importState() == .fresh)
    }

    // MARK: Files

    @Test func aLinkedStoreIsCopiedToo() throws {
        let real = try OldMac("legacy-duplicates")
        let mac = try OldMac()
        try FileManager.default.createSymbolicLink(at: mac.storeURL, withDestinationURL: real.storeURL)
        // Twins get new IDs, which would be written to the original.
        let before = try real.files()
        #expect(try mac.imported().topics().count == 4)
        #expect(try real.files() == before)

        // A link to nothing is not a missing store.
        let broken = try OldMac()
        try FileManager.default.createSymbolicLink(
            at: broken.storeURL, withDestinationURL: broken.folder.appendingPathComponent("none"))
        guard case .failed(let failure) = broken.run(try broken.open()) else {
            Issue.record("a broken link was taken for no store")
            return
        }
        #expect(failure.cause == .temporary)
    }

    /// With another path everybody would start empty.
    @Test func theOldStoreIsWhereSwiftDataPutsIt() {
        #expect(ImportGate.oldStoreURL.standardizedFileURL == ModelConfiguration().url.standardizedFileURL)
    }

    // MARK: What the user is told

    @Test func eachErrorHasItsCause() {
        let url = URL(filePath: "/old/default.store")
        let causes: [(any Error, ImportFailure.Cause)] = [
            (ImportProblem.damaged, .damaged),
            (ImportProblem.unknownContents, .unknownContents),
            (ImportProblem.newerVersion, .newerVersion),
            (ImportProblem.rowsMissing(expected: "2", found: "1"), .rejected),
            (CoreStoreError.importFailed(reason: "r"), .rejected),
            (CoreStoreError.invalid(reason: "r"), .rejected),
            (CoreStoreError.schemaTooNew, .newerVersion),
            (CoreStoreError.database(reason: "r"), .temporary),
            (CoreStoreError.busy, .temporary),
            (CocoaError(.fileReadNoPermission), .temporary),
        ]
        for (error, cause) in causes {
            let failure = ImportFailure(error, oldStoreURL: url)
            #expect(failure.cause == cause, "\(error)")
            #expect(failure.oldStoreURL == url)
        }
    }

    @Test func theTextClaimsOnlyWhatIsKnown() {
        for cause in ImportFailure.Cause.allCases {
            let failure = ImportFailure(cause: cause, detail: "", oldStoreURL: URL(filePath: "/old/default.store"))
            #expect(failure.canPass == [.temporary, .alreadyRunning, .cannotOpen].contains(cause))
            #expect(failure.nextStep.contains("Trying again won't help") == !failure.canPass)
            #expect(failure.nextStep.contains("Update TuneNook") == (cause == .newerVersion))
            // `default.store` alone may be worthless.
            let keepsAll = failure.nextStep.contains("every file whose name starts with “default.store”")
            #expect(keepsAll == [.damaged, .unknownContents, .rejected].contains(cause))
            #expect(failure.oldFiles?.folder == "/old/")
            #expect(!failure.oldDataNote.contains("lost"))
            #expect(failure.oldDataNote.contains("folder"))
            #expect((failure.reportURL != nil) == failure.nextStep.contains("report the problem"))
            // Not where an earlier version could take what it can't read for deleted.
            let canGoBack = failure.reinstallNote?.contains("safely reinstall the previous version") == true
            #expect(canGoBack == [.temporary, .rejected, .cannotOpen].contains(cause))
            #expect(failure.reinstallNote?.contains("untouched") != false)
        }
        #expect(ImportFailure.issuesURL.absoluteString == "https://github.com/vantoantrinh96/tunenook/issues")
        let withoutFile = ImportFailure(cause: .temporary, detail: "", oldStoreURL: nil)
        #expect(!withoutFile.oldDataNote.contains("file"))
        #expect(withoutFile.oldFiles == nil && withoutFile.reinstallNote == nil)
        #expect(!ImportFailure(cause: .rejected, detail: "", oldStoreURL: nil).nextStep.contains("file"))
    }

    /// The one before the copy is made is `AppLaunch`'s.
    @Test func anInstanceStartedDuringTheImportStopsIt() throws {
        let mac = try OldMac("legacy")
        let store = try mac.open()
        var copies: [String] = []
        let result = mac.run(store, isAnotherRunning: {
            // Asked once the copy is read and gone.
            copies = (try? FileManager.default.contentsOfDirectory(atPath: mac.temporaryURL.path)) ?? ["?"]
            return true
        })
        guard case .failed(let failure) = result else {
            Issue.record("it was imported")
            return
        }
        #expect(failure.cause == .alreadyRunning && copies.isEmpty)
        try store.expectNothing()
        #expect(mac.run(store) == .ready)
    }

    @Test(arguments: ["music.breakStationID", "radio.selectedStationID"])
    func anEmptyStationIsImportedAsNone(key: String) throws {
        let mac = try OldMac("legacy")
        mac.defaults.set("", forKey: key)
        let settings = try mac.imported().settings()
        #expect((key == "music.breakStationID" ? settings.breakStationID : settings.selectedStationID) == nil)
    }
}
