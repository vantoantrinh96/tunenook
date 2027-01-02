import Foundation
import Testing
@testable import TuneNook

@Suite struct TaskGroupsTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private var now: Date { date(2026, 11, 25, 15) }
    private var afterMidnight: Date { date(2026, 11, 26, 0, 1) }

    /// The same task in the core, and as the MCP tools still have it, which have to agree.
    private struct Both {
        let store: CoreStore
        let id: UUID
        let old: TodoTask
        let calendar: Calendar

        func bucket(now: Date, sourceLocation: SourceLocation = #_sourceLocation) throws -> TaskBucket? {
            let row = try #require(try store.task(id, now: now))
            #expect(row.bucket == old.bucket(now: now, calendar: calendar), sourceLocation: sourceLocation)
            return row.bucket
        }

        func isLocked(now: Date, sourceLocation: SourceLocation = #_sourceLocation) throws -> Bool {
            let row = try #require(try store.task(id, now: now))
            #expect(row.isLocked == old.isLocked(now: now, calendar: calendar), sourceLocation: sourceLocation)
            return row.isLocked
        }
    }

    private let temporary: TemporaryStore
    private let topic: UUID

    init() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        temporary = try TemporaryStore(now: start)
        topic = try temporary.store.addTopic(name: "Work", colorHex: "#E5533D", now: start).id
    }

    @discardableResult
    private func task(
        _ title: String = "T", due: Date?, done: Bool = false, created: Date? = nil, completed: Date? = nil
    ) throws -> Both {
        let store = temporary.store
        let created = created ?? date(2026, 11, 1)
        let old = TodoTask(title: title, deadline: due, createdAt: created)
        let item = try store.addTask(title: title, estimatedSessions: 1, topicID: topic, deadline: due, now: created)
        if done {
            old.setDone(true, at: completed ?? now)
            _ = try store.setTaskDone(item.id, true, now: completed ?? now)
        }
        return Both(store: store, id: item.id, old: old, calendar: calendar)
    }

    @Test func bucketsByDeadlineDay() throws {
        #expect(try task(due: date(2026, 11, 24)).bucket(now: now) == .overdue)
        #expect(try task(due: nil).bucket(now: now) == .overdue)
        #expect(try task(due: date(2026, 11, 25)).bucket(now: now) == .today)
        #expect(try task(due: date(2026, 11, 26)).bucket(now: now) == .tomorrow)
        #expect(try task(due: date(2026, 11, 30)).bucket(now: now) == .tomorrow)
        #expect(try task(due: date(2026, 11, 25), done: true).bucket(now: now) == nil)
    }

    @Test func rollsOverAtMidnight() throws {
        let tomorrowTask = try task(due: date(2026, 11, 26))
        #expect(try tomorrowTask.bucket(now: now) == .tomorrow)
        #expect(try tomorrowTask.bucket(now: afterMidnight) == .today)
        let todayTask = try task(due: date(2026, 11, 25))
        #expect(try todayTask.bucket(now: now) == .today)
        #expect(try todayTask.bucket(now: afterMidnight) == .overdue)
    }

    @Test func lockOnlyDoneOnAPastDay() throws {
        let yesterday = date(2026, 11, 24, 18)
        // Done yesterday and due yesterday (or no deadline): locked.
        #expect(try task(due: date(2026, 11, 24), done: true, completed: yesterday).isLocked(now: now))
        #expect(try task(due: nil, done: true, completed: yesterday).isLocked(now: now))
        // Done today, even if overdue or without a deadline: can still be undone today.
        #expect(try !task(due: date(2026, 11, 24), done: true, completed: now).isLocked(now: now))
        #expect(try !task(due: nil, done: true, completed: now).isLocked(now: now))
        // ...and locks once that day has passed.
        #expect(try task(due: date(2026, 11, 24), done: true, completed: now).isLocked(now: afterMidnight))
        // Due today, done today: open until the day ends.
        #expect(try !task(due: date(2026, 11, 25), done: true, completed: now).isLocked(now: now))
        #expect(try task(due: date(2026, 11, 25), done: true, completed: now).isLocked(now: afterMidnight))
        // Done yesterday but due tomorrow: not locked until tomorrow has passed.
        #expect(try !task(due: date(2026, 11, 26), done: true, completed: yesterday).isLocked(now: afterMidnight))
        // Open tasks never lock.
        #expect(try !task(due: date(2026, 11, 24)).isLocked(now: now))
    }

    @Test func groupsAndOrders() throws {
        try task("none", due: nil, created: date(2026, 11, 1))
        try task("due23", due: date(2026, 11, 23))
        try task("due20", due: date(2026, 11, 20))
        try task("todayLate", due: date(2026, 11, 25), created: date(2026, 11, 25, 9))
        try task("todayEarly", due: date(2026, 11, 25), created: date(2026, 11, 25, 8))
        try task("tomorrowB", due: date(2026, 11, 26), created: date(2026, 11, 25, 10))
        try task("tomorrowA", due: date(2026, 11, 26), created: date(2026, 11, 25, 7))
        try task("doneOld", due: date(2026, 11, 25), done: true, completed: date(2026, 11, 25, 9))
        try task("doneNew", due: date(2026, 11, 25), done: true, completed: date(2026, 11, 25, 11))

        let groups = try temporary.store.taskBoard(topicID: nil, now: now)
        let done = try temporary.store.doneTasks(topicID: nil, limit: 10, now: now)
        #expect(groups.overdue.map(\.title) == ["due20", "due23", "none"])
        #expect(groups.today.map(\.title) == ["todayEarly", "todayLate"])
        #expect(groups.tomorrow.map(\.title) == ["tomorrowA", "tomorrowB"])
        #expect(done.map(\.title) == ["doneNew", "doneOld"])
    }
}
