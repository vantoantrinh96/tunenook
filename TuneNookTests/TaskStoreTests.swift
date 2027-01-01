import Foundation
import SwiftUI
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
        for n in 1...210 {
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
        #expect(tasks.doneTasks.first?.title == "Task 210")
        tasks.loadMoreDone()
        #expect(tasks.doneTasks.count == 210)
        #expect(!tasks.hasMoreDone)
    }

    /// A list may tell of a row more than once, and of rows in any order.
    @Test func theLastRowLoadsTheNextPageOnce() throws {
        let counter = ReadCounter()
        let temporary = try TemporaryStore(now: clock.now, hooks: counter.hooks)
        let store = temporary.store
        let topic = try store.addTopic(name: "Work", colorHex: "#E5533D", now: clock.now)
        for n in 1...410 {
            let task = try store.addTask(
                title: "Task \(n)", estimatedSessions: 1, topicID: topic.id, deadline: nil, now: clock.now)
            clock.advance(minutes: 1)
            _ = try store.setTaskDone(task.id, true, now: clock.now)
        }
        let clock = clock
        let tasks = TaskStore(store: store, clock: { clock.now })
        #expect(counter.count("done tasks") == 0)
        tasks.loadMoreDone()
        #expect(counter.count("done tasks") == 1)

        let first = tasks.doneTasks
        for row in first.dropLast() { tasks.doneTaskAppeared(row.id) }
        #expect(counter.count("done tasks") == 1)
        let last = try #require(first.last)
        for _ in 1...3 { tasks.doneTaskAppeared(last.id) }
        #expect(counter.count("done tasks") == 2)
        #expect(tasks.doneTasks.count == 400)
        #expect(Array(tasks.doneTasks.prefix(200)) == first)

        for _ in 1...3 { tasks.doneTaskAppeared(try #require(tasks.doneTasks.last).id) }
        #expect(counter.count("done tasks") == 3)
        #expect(tasks.doneTasks.count == 410)
        #expect(Set(tasks.doneTasks.map(\.id)).count == 410)

        // Folded, it is neither kept nor read.
        tasks.hideDone()
        #expect(tasks.doneTasks.isEmpty && tasks.hasMoreDone)
        tasks.refresh()
        #expect(counter.count("done tasks") == 3)
    }

    @Test func aPageThatCannotBeReadIsAskedForAgain() throws {
        let (once, now) = (FirstCall(), clock.now)
        let temporary = try TemporaryStore(now: now, hooks: CoreStore.Hooks(didRead: { _, what throws(CoreStoreError) in
            guard what == "done tasks" else { return }
            try once { () throws(CoreStoreError) in throw .busy }
        }))
        let tasks = TaskStore(store: temporary.store, clock: { now })
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        try tasks.setDone(true, tasks.addTask(title: "Write", topicID: topic.id, deadline: nil).id)
        #expect(!tasks.loadMoreDone())
        #expect(tasks.loadMoreDone())
        #expect(tasks.doneTasks.map(\.title) == ["Write"])
    }

    /// For the timer's menu and the Deadlines card.
    @Test func allOpenTasksStayWhateverTheFilter() throws {
        let counter = ReadCounter()
        let now = clock.now
        let temporary = try TemporaryStore(now: now, hooks: counter.hooks)
        let tasks = TaskStore(store: temporary.store, clock: { now })
        let work = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let home = try tasks.addTopic(name: "Home", colorHex: "#43AA8B")
        try tasks.addTask(title: "Write", topicID: work.id, deadline: now)
        try tasks.addTask(title: "Cook", topicID: home.id, deadline: nil)
        try tasks.setDone(true, tasks.addTask(title: "Mop", topicID: home.id, deadline: now).id)
        try tasks.setDone(true, tasks.addTask(title: "Dust", topicID: home.id, deadline: now).id)
        try tasks.setDone(true, tasks.addTask(title: "Mail", topicID: work.id, deadline: now).id)
        let reads = counter.count("the task board")

        for filter in [TopicFilter.topic(home.id), .topic(work.id), .all] {
            tasks.filter = filter
            #expect(Set(tasks.openTasks.map(\.title)) == ["Write", "Cook"])
            // The same as the store itself gives for the topic.
            #expect(tasks.board == (try temporary.store.taskBoard(topicID: filter.topicID, now: now)))
        }
        // Picking a topic reads no board.
        #expect(counter.count("the task board") == reads)

        tasks.filter = .topic(home.id)
        try tasks.addTask(title: "Review", topicID: work.id, deadline: now)
        #expect(tasks.openTasks.count == 3)
        #expect(tasks.board.today.isEmpty && tasks.board.overdue.map(\.title) == ["Cook"])
    }

    @Test func aMergeTakesTheFilterAlong() throws {
        let work = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let home = try tasks.addTopic(name: "Home", colorHex: "#43AA8B")
        tasks.filter = .topic(home.id)
        #expect(throws: CoreStoreError.notFound) { try tasks.mergeTopic(home.id, into: UUID()) }
        #expect(tasks.filter == .topic(home.id))
        try tasks.mergeTopic(home.id, into: work.id)
        #expect(tasks.filter == .topic(work.id))
    }

    // MARK: With the timer

    private func timer(on store: CoreStore) -> TimerEngine {
        let clock = clock
        return TimerEngine(
            store: store, settings: SettingsStore(store: store, clock: { clock.now }), clock: { clock.now })
    }

    @Test(arguments: [false, true])
    func deletingTheRunningTaskStopsItsSession(byTopic: Bool) throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let task = try tasks.addTask(title: "Write", topicID: topic.id, deadline: clock.now)
        let engine = timer(on: store)
        engine.startFocus(on: task.timerTask)
        clock.advance(minutes: 5)
        if byTopic {
            try tasks.deleteTopic(topic.id, stopping: engine)
        } else {
            try tasks.deleteTask(task.id, stopping: engine)
        }
        #expect(tasks.board == TaskBoard())
        #expect(!engine.isActive)
        #expect(engine.currentTaskID == nil && engine.currentTask == nil)
        let sessions = try store.sessions(SessionQuery(from: .distantPast, to: .distantFuture), limit: 5).sessions
        #expect(sessions.map(\.completed) == [false])
    }

    @Test func deletingTheTimersTaskEndsItsBreakToo() throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let task = try tasks.addTask(title: "Write", topicID: topic.id, deadline: clock.now)
        let engine = timer(on: store)
        engine.startFocus(on: task.timerTask)
        clock.advance(minutes: 25)
        engine.tick()
        #expect(engine.phase == .shortBreak && engine.isRunning)
        try tasks.deleteTask(task.id, stopping: engine)
        #expect(engine.phase == .focus && !engine.isActive)
        #expect(engine.currentTaskID == nil)
    }

    @Test func deletingAnotherTaskLeavesTheTimerAlone() throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let home = try tasks.addTopic(name: "Home", colorHex: "#43AA8B")
        let task = try tasks.addTask(title: "Write", topicID: topic.id, deadline: clock.now)
        let other = try tasks.addTask(title: "Edit", topicID: topic.id, deadline: clock.now)
        let engine = timer(on: store)
        engine.startFocus(on: task.timerTask)
        try tasks.deleteTask(other.id, stopping: engine)
        try tasks.deleteTopic(home.id, stopping: engine)
        #expect(engine.isRunning && engine.currentTaskID == task.id)
    }

    /// A timer that can't stop the session: here one of another store.
    @Test func aTaskStillInUseIsReportedAndStays() throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let task = try tasks.addTask(title: "Write", topicID: topic.id, deadline: clock.now)
        _ = try store.timerStartFocus(on: task.id, now: clock.now)
        let elsewhere = try TemporaryStore(now: clock.now)
        let engine = timer(on: elsewhere.store)
        let (topics, board) = (tasks.topics, tasks.board)

        var shown: CommandFailure?
        let failure = Binding(get: { shown }, set: { shown = $0 })
        #expect(!failure.attempt("Couldn't delete the task") { try tasks.deleteTask(task.id, stopping: engine) })
        #expect(shown?.title == "Couldn't delete the task")
        #expect(shown?.message == "A focus session on this task is in progress. Stop it first.")
        #expect(!failure.attempt("Couldn't delete the topic") { try tasks.deleteTopic(topic.id, stopping: engine) })
        #expect(shown?.title == "Couldn't delete the topic")
        #expect(tasks.topics == topics && tasks.board == board)
    }

    // MARK: Ticking off and editing

    @Test func aTaskIsTickedOffAndReopenedTheSameDayOnly() throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let task = try tasks.addTask(title: "Write", topicID: topic.id, deadline: clock.now)
        tasks.loadMoreDone()
        try tasks.toggleDone(task)
        let done = try #require(tasks.doneTasks.first)
        try tasks.toggleDone(done)
        #expect(tasks.board.today.map(\.id) == [task.id])
        try tasks.toggleDone(task)

        // The list was drawn before midnight.
        clock.advance(minutes: 24 * 60)
        try tasks.toggleDone(done)
        #expect(tasks.board.doneCount == 1)
        #expect(tasks.doneTasks.map(\.isLocked) == [true])
    }

    /// Two clicks before the list is drawn again, or another Mac's change: what was shown counts.
    @Test func tickingOffTwiceKeepsTheTaskDone() throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let task = try tasks.addTask(title: "Write", topicID: topic.id, deadline: clock.now)
        try tasks.toggleDone(task)
        let completedAt = try store.task(task.id, now: clock.now)?.completedAt
        clock.advance(minutes: 1)
        try tasks.toggleDone(task)
        #expect(try store.task(task.id, now: clock.now)?.completedAt == completedAt)
    }

    @Test func aRowWhoseTaskIsGoneLeavesTheList() throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let task = try tasks.addTask(title: "Write", topicID: topic.id, deadline: clock.now)
        // As another Mac would. Its notice has not come yet.
        try store.deleteTask(task.id, now: clock.now)
        #expect(tasks.board.today.count == 1)
        #expect(throws: CoreStoreError.notFound) { try tasks.toggleDone(task) }
        #expect(tasks.board.today.isEmpty)
    }

    @Test func theEditedTaskIsFollowedUntilItIsGone() async throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let task = try tasks.addTask(title: "Write", topicID: topic.id, deadline: clock.now)
        try tasks.edit(task.id)
        #expect(tasks.edited == task)
        // Done and folded away, it is in no list.
        try tasks.setDone(true, task.id)
        #expect(tasks.edited?.isDone == true)
        try store.deleteTask(task.id, now: clock.now)
        #expect(await eventually { tasks.edited == nil })

        #expect(throws: CoreStoreError.notFound) { try tasks.edit(task.id) }
        #expect(tasks.edited == nil)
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
