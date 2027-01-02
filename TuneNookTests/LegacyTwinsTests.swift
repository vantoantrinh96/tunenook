import Foundation
import SwiftData
import Testing
@testable import TuneNook

/// Rows of the old store that share a `syncID`.
@MainActor
struct LegacyTwinsTests {
    let container: ModelContainer
    let context: ModelContext

    init() throws {
        container = try ModelContainer(
            for: LegacyStore.Topic.self, LegacyStore.TodoTask.self, LegacyStore.FocusSession.self,
            configurations: .init(isStoredInMemoryOnly: true))
        context = container.mainContext
    }

    private func topic(_ name: String, at offset: TimeInterval = 0) -> LegacyStore.Topic {
        LegacyStore.Topic(name: name, colorHex: "#E5533D", createdAt: Date(timeIntervalSince1970: offset))
    }

    private func session(at offset: TimeInterval) -> LegacyStore.FocusSession {
        let start = Date(timeIntervalSince1970: 1_800_000_000 + offset)
        return LegacyStore.FocusSession(
            kindRaw: "focus", startedAt: start, endedAt: start.addingTimeInterval(60), activeSeconds: 60,
            completed: true, task: nil)
    }

    @Test func backfillGivesDuplicatesFreshIDs() throws {
        let shared = UUID()
        let sharedSessions = UUID()
        for i in 0..<3 {
            let t = topic("T\(i)", at: Double(i))
            t.syncID = shared
            context.insert(t)
        }
        for i in 0..<2 {
            let s = session(at: Double(i) * 100)
            s.syncID = sharedSessions
            context.insert(s)
        }
        try context.save()

        let changed = try LegacyStore.separateTwins(in: context)
        #expect(changed == 3)
        let topics = try context.fetch(FetchDescriptor<LegacyStore.Topic>())
        let sessions = try context.fetch(FetchDescriptor<LegacyStore.FocusSession>())
        #expect(topics.count == 3)
        #expect(sessions.count == 2)
        #expect(Set(topics.map(\.syncID)).count == 3)
        #expect(Set(sessions.map(\.syncID)).count == 2)
    }

    @Test func backfillIsNoOpWhenUnique() throws {
        context.insert(topic("A"))
        context.insert(LegacyStore.TodoTask(title: "B", estimatedSessions: 1, topic: nil, createdAt: .now))
        context.insert(session(at: 0))
        try context.save()
        #expect(try LegacyStore.separateTwins(in: context) == 0)
    }
}
