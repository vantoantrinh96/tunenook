import Foundation
import os
@testable import TuneNook

extension TopicItem {
    static func named(_ name: String) -> TopicItem {
        TopicItem(
            id: UUID(), name: name, colorHex: "#E5533D", createdAt: Date(timeIntervalSince1970: 1), openTasks: 0,
            doneTasks: 0)
    }
}

extension TaskItem {
    static func open(
        _ title: String, in topic: UUID, createdAt: TimeInterval = 1, deadline: Date? = nil
    ) -> TaskItem {
        TaskItem(
            id: UUID(), title: title, estimatedSessions: 1, actualSessions: 0, isDone: false,
            createdAt: Date(timeIntervalSince1970: createdAt), deadline: deadline, topicID: topic, bucket: .today,
            isLocked: false)
    }
}

extension TodoTask {
    /// For the tests of what still runs on SwiftData.
    var timerTask: TimerTask { TimerTask(id: syncID, title: title) }
}

/// How often each query of a facade ran.
final class ReadCounter: Sendable {
    private let counts = OSAllocatedUnfairLock(initialState: [String: Int]())

    var hooks: CoreStore.Hooks {
        CoreStore.Hooks(didRead: { [counts] _, what in counts.withLock { $0[what, default: 0] += 1 } })
    }

    func count(_ what: String) -> Int { counts.withLock { $0[what, default: 0] } }
}

/// Turned on and off by a test, and asked on any thread.
final class Switch: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    var isOn: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }

    /// Hooks that have these queries fail while this is on.
    func hooks(_ queries: Set<String>) -> CoreStore.Hooks {
        CoreStore.Hooks(didRead: { _, what throws(CoreStoreError) in
            if self.isOn, queries.contains(what) { throw .busy }
        })
    }
}
