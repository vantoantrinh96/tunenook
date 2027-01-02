import CoreBindings
import Foundation
import os
@testable import TuneNook

@MainActor
final class SyncTestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ seconds: TimeInterval = 60) { now.addTimeInterval(seconds) }
}

/// What a controller asked the app to do.
@MainActor
final class SyncTestApp {
    var radioStopped = true
    /// How often a controller asked for the radio. Each pass does once before it changes anything.
    var radioChecks = 0
    /// Called with `radioChecks` each time.
    var onRadioCheck: ((Int) -> Void)?
    var stations: [String] = []
    var deletedTasks: [String] = []
    var notices: [SyncAttentionNotice] = []
}

/// One simulated Mac: its own store, settings and controller.
@MainActor
final class SyncTestMac {
    let store: CoreStore
    let defaults = TestDefaults.make()
    let controller: SyncController
    let app = SyncTestApp()
    let storeURL: URL
    private let clock: SyncTestClock
    private let folder: URL

    enum Start {
        /// A new user's store.
        case fresh
        /// As an import leaves it.
        case imported(LegacyData)
        /// Its import is still to come.
        case waiting
        /// A store as it was before, given as its file.
        case copy(URL)
    }

    /// - Parameter debounce: nil leaves passes to explicit `syncNow()` calls.
    init(
        clock: SyncTestClock, deviceID: String = UUID().uuidString, start: Start = .fresh, debounce: Duration? = nil,
        locale: CoreLocale = .utc, identity: SyncIdentity = SyncIdentity(deviceName: "Test Mac", appVersion: "1.0"),
        hooks: CoreStore.Hooks = .init()
    ) throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunenook-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        storeURL = folder.appendingPathComponent("tunenook.sqlite")
        if case .copy(let url) = start { try FileManager.default.copyItem(at: url, to: storeURL) }
        // Long before, as rows are added with times of the past.
        store = try CoreStore(
            path: storeURL, deviceID: deviceID, locale: locale, now: clock.now.addingTimeInterval(-365 * 86_400),
            hooks: hooks)
        switch start {
        case .fresh: try store.markFreshInstall(now: clock.now)
        case .imported(let data): _ = try store.importLegacy(data)
        case .waiting, .copy: break
        }
        self.clock = clock
        let app = self.app
        controller = SyncController(
            store: store, defaults: defaults,
            app: SyncController.Host(
                radioIsStopped: {
                    app.radioChecks += 1
                    app.onRadioCheck?(app.radioChecks)
                    return app.radioStopped
                },
                setRadioStation: { app.stations.append($0) },
                notifyTaskDeleted: { app.deletedTasks.append($0) },
                notifyAttention: { app.notices.append($0) }),
            identity: identity, now: { clock.now }, schedules: debounce != nil, debounce: debounce ?? .seconds(3))
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var deviceID: String { store.deviceID }

    func topicNames() throws -> [String] { try store.topics().map(\.name).sorted() }

    func topic(_ name: String) throws -> TopicItem? { try store.topics().first { $0.name == name } }

    func tasks() throws -> [TaskItem] {
        let board = try store.taskBoard(topicID: nil, now: clock.now)
        return try board.overdue + board.today + board.tomorrow
            + store.doneTasks(topicID: nil, limit: 500, now: clock.now)
    }

    /// Without the breaks that `addTopic` gives up.
    func sessionCount() throws -> Int { try store.allSessions().filter { $0.kind == .focus }.count }

    /// A topic with a task, and whole focus sessions on it.
    @discardableResult
    func addTopic(_ name: String, sessions: Int, at date: Date) throws -> TopicItem {
        let topic = try store.addTopic(name: name, colorHex: "#E5533D", now: date)
        let task = try store.addTask(
            title: "\(name) task", estimatedSessions: 1, topicID: topic.id, deadline: nil, now: date)
        for i in 0..<sessions {
            let start = date.addingTimeInterval(Double(i) * 1_800)
            _ = try store.timerStartFocus(on: task.id, now: start)
            _ = try store.timerTick(now: start.addingTimeInterval(1_500))
            _ = try store.timerAbandon(now: start.addingTimeInterval(1_500))
        }
        return topic
    }

    /// The store's file as it is now.
    func copyOfStore() throws -> URL {
        let copy = folder.appendingPathComponent("copy-\(UUID().uuidString).sqlite")
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/sqlite3")
        process.arguments = [storeURL.path, "VACUUM INTO '\(copy.path)'"]
        try process.run()
        process.waitUntilExit()
        return copy
    }
}

extension LegacyData {
    /// What an import brings, nothing but these.
    static func rows(
        topics: [LegacyTopic] = [], tasks: [LegacyTask] = [], sessions: [LegacySession] = [],
        mergedTopics: [LegacyMerge] = [], now: Date
    ) -> LegacyData {
        LegacyData(
            topics: topics, tasks: tasks, sessions: sessions, goals: [], settings: [], unlockedIcons: [],
            selectedIcon: MenuBarIcon.classic.id, mergedTopics: mergedTopics, baseline: nil, noTopicName: "No topic",
            noTopicColorHex: "#8A8F98", nowMs: now.milliseconds)
    }
}
