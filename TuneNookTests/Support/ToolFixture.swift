import CoreBindings
import Foundation
import os
import Testing
@testable import TuneNook

/// A clock the tools can ask from any thread.
final class ToolClock: Sendable {
    private let date: OSAllocatedUnfairLock<Date>

    init(_ now: Date) { date = OSAllocatedUnfairLock(initialState: now) }

    var now: Date {
        get { date.withLock { $0 } }
        set { date.withLock { $0 = newValue } }
    }
}

/// The MCP tools on a store of their own. Rows that no tool can make are added before the first call, which
/// puts them into the store by an import.
@MainActor
final class ToolFixture {
    let clock: ToolClock
    private let locale: CoreLocale
    private let stations: [RadioStation]
    private var topics: [LegacyTopic] = []
    private var tasks: [LegacyTask] = []
    private var sessions: [LegacySession] = []

    init(
        now: Date = Date(timeIntervalSince1970: 1_800_000_000),
        timeZone: TimeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!, stations: [RadioStation] = []
    ) {
        clock = ToolClock(now)
        locale = CoreLocale(timeZone: timeZone, firstWeekday: 2)
        self.stations = stations
    }

    private(set) lazy var temporary: TemporaryStore = {
        let temporary = try! TemporaryStore(now: clock.now, locale: locale)
        guard !topics.isEmpty || !sessions.isEmpty else { return temporary }
        _ = try! temporary.store.importLegacy(LegacyData(
            topics: topics, tasks: tasks, sessions: sessions, goals: [], settings: [], unlockedIcons: [],
            selectedIcon: MenuBarIcon.classic.id, mergedTopics: [], baseline: nil, noTopicName: "No topic",
            noTopicColorHex: "#8A8F98", nowMs: clock.now.milliseconds))
        return temporary
    }()
    var store: CoreStore { temporary.store }
    private(set) lazy var tools = TuneNookTools(
        store: temporary.store, stations: stations, now: { [clock] in clock.now })

    // MARK: Rows

    func addTopic(_ name: String) -> UUID {
        let id = UUID()
        topics.append(LegacyTopic(
            id: id.uuidString, name: name, colorHex: "#E5533D", createdAtMs: clock.now.milliseconds))
        return id
    }

    func addTask(_ title: String, in topic: UUID) -> UUID {
        let id = UUID()
        tasks.append(LegacyTask(
            id: id.uuidString, title: title, estimatedSessions: 1, isDone: false,
            createdAtMs: clock.now.milliseconds, completedAtMs: nil, deadlineMs: nil, topicId: topic.uuidString))
        return id
    }

    func addSession(
        kind: TuneNook.SessionKind = .focus, start: Date, minutes: Double = 25, completed: Bool = true,
        task: UUID? = nil
    ) {
        sessions.append(LegacySession(
            id: UUID().uuidString, kind: kind.rawValue, startedAtMs: start.milliseconds,
            endedAtMs: start.addingTimeInterval(minutes * 60).milliseconds, activeSeconds: minutes * 60,
            completed: completed, taskId: task?.uuidString))
    }

    /// One from before the app recorded the active time.
    func addOldSession(start: Date, minutes: Double) {
        addSession(start: start, minutes: minutes)
        sessions[sessions.count - 1].activeSeconds = 0
    }

    // MARK: Calls

    @discardableResult
    func call(_ name: String, _ json: String = "{}") throws -> [String: Any] {
        let data = try tools.call(name, arguments: Data(json.utf8))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
