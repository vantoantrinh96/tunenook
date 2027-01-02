import Foundation
import Testing
@testable import TuneNook

@MainActor
struct TopicMergerTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let mac: SyncTestMac

    init() throws { mac = try SyncTestMac(clock: SyncTestClock()) }

    @Test func movesTasksAndSessions() throws {
        let source = try mac.addTopic("Work", sessions: 3, at: now.addingTimeInterval(-20_000))
        let target = try mac.addTopic("Office", sessions: 0, at: now.addingTimeInterval(-10_000))
        try mac.store.mergeTopic(source.id, into: target.id, now: now)
        #expect(try mac.topicNames() == ["Office"])
        let tasks = try mac.tasks()
        #expect(tasks.count == 2)
        #expect(tasks.allSatisfy { $0.topicID == target.id })
        #expect(tasks.first { $0.title == "Work task" }?.actualSessions == 3)
        #expect(try mac.sessionCount() == 3)
    }

    @Test func recordsMergeForSync() async throws {
        let source = try mac.addTopic("Work", sessions: 0, at: now)
        let target = try mac.addTopic("Office", sessions: 0, at: now)
        _ = try await mac.store.firstPass(now: now)
        try mac.store.mergeTopic(source.id, into: target.id, now: now)
        let file = try DeviceSnapshot.decode(await mac.store.firstPass(now: now))
        let sent = try #require(file.topics.first { $0.id == source.id })
        #expect(sent.meta.deleted)
        #expect(sent.mergedInto == target.id)
    }

    @Test func runningTaskKeepsRunning() throws {
        let source = try mac.addTopic("Work", sessions: 0, at: now)
        let target = try mac.addTopic("Office", sessions: 0, at: now)
        let task = try #require(try mac.tasks().first { $0.topicID == source.id })
        _ = try mac.store.timerStartFocus(on: task.id, now: now)
        try mac.store.mergeTopic(source.id, into: target.id, now: now)
        let timer = try mac.store.timerState()
        #expect(timer.status != .idle)
        #expect(timer.currentTaskID == task.id)
        #expect(try mac.store.task(task.id, now: now)?.topicID == target.id)
    }

    @Test func mergeIntoSelfThrows() throws {
        let source = try mac.addTopic("Work", sessions: 0, at: now)
        #expect(throws: CoreStoreError.self) { try mac.store.mergeTopic(source.id, into: source.id, now: now) }
        #expect(try mac.topicNames() == ["Work"])
    }

    @Test func summaryCountsTasks() {
        #expect(MergeTopicSheet.summary(taskCount: 1, sourceName: "Work")
                == "Moves 1 task and their history into the topic you pick, then deletes “Work”.")
        #expect(MergeTopicSheet.summary(taskCount: 3, sourceName: "Work")
                == "Moves 3 tasks and their history into the topic you pick, then deletes “Work”.")
    }
}
