import Foundation
@testable import TuneNook

/// Makes timers, each on a core store of its own, and keeps the stores as long as the test lasts.
@MainActor
final class TestEngines {
    private var stores: [TemporaryStore] = []

    /// The store of the last timer made.
    var store: CoreStore { stores.last!.store }

    /// Another connection to that store.
    func otherConnection() throws -> OtherConnection { try OtherConnection(to: stores.last!.url) }

    func make(
        _ settings: TimerSettings = TimerSettings(), locale: CoreLocale = .utc, clock: @escaping () -> Date
    ) throws -> TimerEngine {
        let temporary = try TemporaryStore(now: clock(), locale: locale)
        stores.append(temporary)
        let store = SettingsStore(store: temporary.store, clock: clock)
        try store.set(.focusMinutes, to: settings.focusMinutes)
        try store.set(.shortBreakMinutes, to: settings.shortBreakMinutes)
        try store.set(.longBreakMinutes, to: settings.longBreakMinutes)
        try store.set(.longBreakInterval, to: settings.longBreakInterval)
        try store.set(.autoStartBreaks, to: settings.autoStartBreaks)
        try store.set(.autoStartFocus, to: settings.autoStartFocus)
        return TimerEngine(store: temporary.store, settings: store, clock: clock)
    }

    /// A new task in the store of the last timer.
    func task(_ title: String) throws -> TimerTask {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let topic = try store.topics().first ?? store.addTopic(name: "Topic", colorHex: "#E5533D", now: now)
        let task = try store.addTask(title: title, estimatedSessions: 1, topicID: topic.id, deadline: nil, now: now)
        return TimerTask(id: task.id, title: title)
    }

    /// Makes the store of the last timer know a SwiftData task, as an import would.
    func add(_ task: TodoTask) throws {
        task.syncID = try self.task(task.title).id
    }
}
