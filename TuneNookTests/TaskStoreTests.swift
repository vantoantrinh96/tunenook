import Foundation
import Testing
@testable import TuneNook

@MainActor
struct TaskStoreTests {
    let clock = FakeClock()
    let temporary: TemporaryStore
    let pause = ManualPause()
    let tasks: TaskStore
    var store: CoreStore { temporary.store }

    init() throws {
        let clock = clock
        temporary = try TemporaryStore(now: clock.now)
        tasks = TaskStore(store: temporary.store, clock: { clock.now }, pause: pause.pause)
    }

    @Test func aChangeInTheCoreRefreshesTheBoard() async throws {
        let topic = try store.addTopic(name: "Work", colorHex: "#E5533D", now: clock.now)
        #expect(await eventually { tasks.topics.map(\.name) == ["Work"] })
        _ = try store.addTask(
            title: "Write", estimatedSessions: 1, topicID: topic.id, deadline: clock.now, now: clock.now)
        #expect(await eventually { tasks.board.today.map(\.title) == ["Write"] })
        #expect(await eventually { tasks.topics.first?.openTasks == 1 })
    }

    @Test func aCommandShowsAtOnce() throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let other = try tasks.addTopic(name: "Home", colorHex: "#43AA8B")
        let task = try tasks.addTask(title: "Write", topicID: topic.id, deadline: clock.now)
        #expect(tasks.board.today.map(\.id) == [task.id])
        try tasks.renameTask(task.id, to: "Edit")
        #expect(tasks.board.today.map(\.title) == ["Edit"])
        try tasks.setDeadline(clock.now.addingTimeInterval(86_400), of: task.id)
        #expect(tasks.board.tomorrow.map(\.id) == [task.id])
        try tasks.setDeadline(nil, of: task.id)
        #expect(tasks.board.overdue.map(\.id) == [task.id])
        try tasks.moveTask(task.id, to: other.id)
        #expect(tasks.board.overdue.map(\.topicID) == [other.id])
        try tasks.mergeTopic(other.id, into: topic.id)
        #expect(tasks.topics.map(\.id) == [topic.id])
        #expect(tasks.board.overdue.map(\.topicID) == [topic.id])
        try tasks.setDone(true, task.id)
        #expect(tasks.board.overdue.isEmpty)
        #expect(tasks.board.doneCount == 1)
        try tasks.deleteTask(task.id)
        #expect(tasks.board == TaskBoard())
    }

    @Test func aFailedCommandLeavesTheFacadeUnchanged() throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let task = try tasks.addTask(title: "Write", topicID: topic.id, deadline: clock.now)
        let (topics, board) = (tasks.topics, tasks.board)

        #expect(throws: CoreStoreError.notFound) { try tasks.renameTask(UUID(), to: "Edit") }
        #expect(throws: CoreStoreError.notFound) { try tasks.moveTask(task.id, to: UUID()) }
        _ = try store.timerStartFocus(on: task.id, now: clock.now)
        #expect(throws: CoreStoreError.taskInUse) { try tasks.deleteTask(task.id) }
        #expect(throws: CoreStoreError.taskInUse) { try tasks.deleteTopic(topic.id) }

        #expect(tasks.topics == topics)
        #expect(tasks.board == board)
    }

    @Test func theFilterFallsBackWhenItsTopicIsGone() async throws {
        let work = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let home = try tasks.addTopic(name: "Home", colorHex: "#43AA8B")
        _ = try tasks.addTask(title: "Write", topicID: work.id, deadline: clock.now)
        _ = try tasks.addTask(title: "Cook", topicID: home.id, deadline: clock.now)
        tasks.filter = .topic(home.id)
        #expect(tasks.board.today.map(\.title) == ["Cook"])
        // As an agent or a sync pass would.
        try store.deleteTopic(home.id, now: clock.now)
        #expect(await eventually { tasks.filter == .all })
        #expect(tasks.board.today.map(\.title) == ["Write"])
    }

    @Test func doneTasksComeInPages() throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        for n in 1...60 {
            let task = try store.addTask(
                title: "Task \(n)", estimatedSessions: 1, topicID: topic.id, deadline: nil, now: clock.now)
            clock.advance(minutes: 1)
            _ = try store.setTaskDone(task.id, true, now: clock.now)
        }
        tasks.refresh()
        #expect(tasks.doneTasks.isEmpty)
        #expect(tasks.hasMoreDone)
        tasks.loadMoreDone()
        #expect(tasks.doneTasks.count == TaskStore.donePage)
        #expect(tasks.doneTasks.first?.title == "Task 60")
        tasks.loadMoreDone()
        #expect(tasks.doneTasks.count == 60)
        #expect(!tasks.hasMoreDone)
    }

    @Test func theBoardRefreshesAtMidnight() async throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let midnight = CoreLocale.utc.calendar.startOfDay(for: clock.now).addingTimeInterval(86_400)
        _ = try tasks.addTask(title: "Write", topicID: topic.id, deadline: midnight)
        #expect(await eventually { pause.asked == [60] })

        clock.now = midnight.addingTimeInterval(-20)
        pause.end()
        // No longer than to midnight, and nothing has moved yet.
        #expect(await eventually { pause.asked == [60, 20] })
        #expect(tasks.board.tomorrow.map(\.title) == ["Write"])

        clock.now = midnight
        pause.end()
        #expect(await eventually { tasks.board.today.map(\.title) == ["Write"] })
        #expect(tasks.today == midnight)
    }

    @Test func aNewTimeZoneRegroupsTheTasks() async throws {
        // 05:00 to 23:00 is one day in London. In Honolulu it is 19:00 to 13:00 on the next.
        clock.now = clock.now.addingTimeInterval(-3 * 3600)
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        _ = try tasks.addTask(title: "Write", topicID: topic.id, deadline: clock.now.addingTimeInterval(18 * 3600))
        #expect(tasks.board.today.count == 1)
        store.setLocale(CoreLocale(timeZone: try #require(TimeZone(identifier: "Pacific/Honolulu")), firstWeekday: 2))
        #expect(await eventually { tasks.board.tomorrow.count == 1 })
        #expect(tasks.today == store.locale.calendar.startOfDay(for: clock.now))
    }

    /// Another thread's change, right after the facade's very first read.
    @Test func aChangeDuringTheFirstReadIsNotMissed() async throws {
        let (once, now) = (FirstCall(), clock.now)
        let temporary = try TemporaryStore(now: now, hooks: CoreStore.Hooks(didRead: { store, _ throws(CoreStoreError) in
            try once { () throws(CoreStoreError) in
                _ = try store.addTopic(name: "Work", colorHex: "#E5533D", now: now)
            }
        }))
        let tasks = TaskStore(store: temporary.store, clock: { now })
        #expect(tasks.topics.isEmpty)
        #expect(await eventually { tasks.topics.map(\.name) == ["Work"] })
    }
}
