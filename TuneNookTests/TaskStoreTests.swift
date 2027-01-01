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

    /// Adds done tasks, each a minute after the one before.
    private func addDone(_ numbers: ClosedRange<Int>, in topic: UUID, of store: CoreStore) throws {
        for n in numbers {
            let task = try store.addTask(
                title: "Task \(n)", estimatedSessions: 1, topicID: topic, deadline: nil, now: clock.now)
            clock.advance(minutes: 1)
            _ = try store.setTaskDone(task.id, true, now: clock.now)
        }
    }

    private func facade(of store: CoreStore) -> TaskStore {
        let clock = clock
        return TaskStore(store: store, clock: { clock.now })
    }

    /// Waits until the store's notices so far have been delivered.
    private func settle(_ store: CoreStore) async throws {
        var isTold = false
        let observation = store.observe([.settings]) { isTold = true }
        let minutes = try store.settings().focusMinutes
        try store.setSetting(.focusMinutes, to: .int(minutes == 30 ? 35 : 30), now: clock.now)
        #expect(await eventually { isTold })
        observation.cancel()
    }

    /// The end may come on screen more than once.
    @Test func theEndOfTheListLoadsTheNextPageOnce() throws {
        let counter = ReadCounter()
        let temporary = try TemporaryStore(now: clock.now, hooks: counter.hooks)
        let store = temporary.store
        let topic = try store.addTopic(name: "Work", colorHex: "#E5533D", now: clock.now)
        try addDone(1...410, in: topic.id, of: store)
        let tasks = facade(of: store)
        #expect(tasks.doneEnd == nil)
        tasks.loadMoreDone()
        #expect(counter.count("done tasks") == 1)

        for count in [400, 410] {
            let end = try #require(tasks.doneEnd)
            #expect(end == tasks.doneTasks.last?.id)
            for _ in 1...3 { tasks.doneEndAppeared(end) }
            #expect(tasks.doneTasks.count == count)
            // The pages together are what one read gives: no gap, and nothing twice.
            #expect(tasks.doneTasks == (try store.doneTasks(topicID: nil, limit: count, now: clock.now)))
        }
        #expect(tasks.doneEnd == nil)
        // Only the pages themselves were read.
        #expect(counter.count("more done tasks") == 2)
        #expect(counter.count("done tasks") == 1)

        // Folded, it is neither kept nor read.
        tasks.hideDone()
        #expect(tasks.doneTasks.isEmpty && tasks.hasMoreDone)
        tasks.refresh()
        #expect(counter.count("done tasks") == 1)
    }

    /// The row that is last then may have been on screen all along.
    @Test func aTaskMoreThanAFullPageMovesTheEnd() throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        try addDone(1...200, in: topic.id, of: store)
        tasks.refresh()
        tasks.loadMoreDone()
        #expect(tasks.doneTasks.count == 200 && !tasks.hasMoreDone)
        #expect(tasks.doneEnd == nil)

        let task = try tasks.addTask(title: "Task 201", topicID: topic.id, deadline: nil)
        clock.advance(minutes: 1)
        try tasks.setDone(true, task.id)
        let end = try #require(tasks.doneEnd)
        #expect(tasks.doneTasks.last?.title == "Task 2")
        tasks.doneEndAppeared(end)
        #expect(tasks.doneTasks.map(\.title) == (1...201).reversed().map { "Task \($0)" })
    }

    /// Another Mac's change that the facade has not been told of would shift the pages.
    @Test func aPageAfterAnUnseenChangeIsReadWithTheOnesBefore() throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        try addDone(1...300, in: topic.id, of: store)
        tasks.refresh()
        tasks.loadMoreDone()
        try addDone(301...303, in: topic.id, of: store)
        tasks.doneEndAppeared(try #require(tasks.doneEnd))
        #expect(tasks.doneTasks.map(\.title) == (1...303).reversed().map { "Task \($0)" })
    }

    @Test func aPageThatCannotBeReadIsAskedForAgain() async throws {
        let failing = Switch()
        let temporary = try TemporaryStore(now: clock.now, hooks: failing.hooks(["done tasks", "more done tasks"]))
        let store = temporary.store
        let topic = try store.addTopic(name: "Work", colorHex: "#E5533D", now: clock.now)
        try addDone(1...201, in: topic.id, of: store)
        let tasks = facade(of: store)
        try await settle(store)

        // Folded: it stays so.
        failing.isOn = true
        #expect(!tasks.loadMoreDone())
        #expect(tasks.doneFailure?.title == "Couldn't load the done tasks")
        #expect(!tasks.needsDoneRetry)
        tasks.doneFailure = nil
        failing.isOn = false
        #expect(tasks.loadMoreDone())

        // The next page: the end gives way to a button, or it would have to be scrolled away and back.
        failing.isOn = true
        let end = try #require(tasks.doneEnd)
        tasks.doneEndAppeared(end)
        #expect(tasks.doneFailure != nil && tasks.needsDoneRetry && tasks.doneEnd == nil)
        #expect(tasks.doneTasks.count == 200)
        tasks.doneFailure = nil
        #expect(!tasks.loadMoreDone())
        #expect(tasks.doneFailure != nil)

        // Any notice that can read the list brings the end back.
        failing.isOn = false
        _ = try store.updateTopic(topic.id, name: "Job", now: clock.now)
        try await settle(store)
        _ = try store.addTask(title: "Open", estimatedSessions: 1, topicID: topic.id, deadline: nil, now: clock.now)
        #expect(await eventually { tasks.doneEnd == end })
        #expect(tasks.doneFailure == nil && !tasks.needsDoneRetry)
        #expect(tasks.loadMoreDone())
        #expect(tasks.doneTasks.count == 201)
    }

    @Test func aFilterWhoseDoneTasksCannotBeReadSaysSo() async throws {
        let failing = Switch()
        let temporary = try TemporaryStore(now: clock.now, hooks: failing.hooks(["done tasks"]))
        let store = temporary.store
        let tasks = facade(of: store)
        let work = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        try addDone(1...2, in: work.id, of: store)
        tasks.refresh()
        tasks.loadMoreDone()

        // With a notice of a change already read still to come, which must read again all the same.
        failing.isOn = true
        tasks.filter = .topic(work.id)
        #expect(tasks.doneTasks.isEmpty)
        #expect(tasks.doneFailure?.title == "Couldn't load the done tasks")
        #expect(tasks.needsDoneRetry)
        failing.isOn = false
        #expect(await eventually { tasks.doneTasks.count == 2 })
        #expect(tasks.doneFailure == nil && !tasks.needsDoneRetry)

        // And without one, by the button.
        try await settle(store)
        failing.isOn = true
        tasks.filter = .all
        failing.isOn = false
        #expect(tasks.needsDoneRetry)
        #expect(tasks.loadMoreDone())
        #expect(tasks.doneTasks.count == 2 && !tasks.needsDoneRetry)
    }

    // MARK: Notices of its own changes

    @Test func aCommandIsReadOnce() async throws {
        let counter = ReadCounter()
        let temporary = try TemporaryStore(now: clock.now, hooks: counter.hooks)
        let tasks = facade(of: temporary.store)
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        tasks.loadMoreDone()
        try await settle(temporary.store)
        let names = ["topics", "the task board", "done tasks"]
        let before = names.map(counter.count)
        try tasks.addTask(title: "Write", topicID: topic.id, deadline: nil)
        try await settle(temporary.store)
        #expect(names.map(counter.count) == before.map { $0 + 1 })
    }

    /// Of someone else, between the command's own reads and its notice, which then stands for both.
    @Test func aChangeBeforeTheOwnNoticeIsNotMissed() async throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        try await settle(store)
        try tasks.addTask(title: "Mine", topicID: topic.id, deadline: nil)
        _ = try store.addTask(title: "Theirs", estimatedSessions: 1, topicID: topic.id, deadline: nil, now: clock.now)
        #expect(tasks.openTasks.map(\.title) == ["Mine"])
        #expect(await eventually { Set(tasks.openTasks.map(\.title)) == ["Mine", "Theirs"] })
        #expect(tasks.topics.first?.openTasks == 2)
    }

    /// The same during those reads, right after each of them.
    @Test(arguments: ["topics", "the task board", "done tasks"])
    func aChangeDuringTheReadsOfACommandIsNotMissed(after query: String) async throws {
        let (isArmed, now) = (Switch(), clock.now)
        let temporary = try TemporaryStore(now: now, hooks: CoreStore.Hooks(didRead: { store, what throws(CoreStoreError) in
            guard what == query, isArmed.isOn else { return }
            isArmed.isOn = false
            let topic = try store.topics()[0].id
            let task = try store.addTask(title: "Theirs", estimatedSessions: 1, topicID: topic, deadline: nil, now: now)
            _ = try store.setTaskDone(task.id, true, now: now)
        }))
        let tasks = facade(of: temporary.store)
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        tasks.loadMoreDone()
        try await settle(temporary.store)
        isArmed.isOn = true
        try tasks.addTask(title: "Mine", topicID: topic.id, deadline: nil)
        #expect(await eventually { tasks.doneTasks.map(\.title) == ["Theirs"] && tasks.topics.first?.doneTasks == 1 })
        #expect(tasks.board.doneCount == 1)
    }

    @Test func aReadThatFailedAfterACommandIsTriedAgainByItsNotice() async throws {
        let failing = Switch()
        let temporary = try TemporaryStore(now: clock.now, hooks: failing.hooks(["topics", "the task board"]))
        let tasks = facade(of: temporary.store)
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        try await settle(temporary.store)
        failing.isOn = true
        try tasks.addTask(title: "Write", topicID: topic.id, deadline: nil)
        #expect(tasks.openTasks.isEmpty)
        failing.isOn = false
        #expect(await eventually { tasks.openTasks.count == 1 && tasks.topics.first?.openTasks == 1 })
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

    /// The store is locked just as the stop begins, which reads the clock first.
    @Test func aStopThatFailsNamesTheCause() throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let task = try tasks.addTask(title: "Write", topicID: topic.id, deadline: clock.now)
        let (clock, other) = (clock, try OtherConnection(to: temporary.url))
        var onClock: (() -> Void)?
        let engine = TimerEngine(
            store: store, settings: SettingsStore(store: store, clock: { clock.now }),
            clock: {
                onClock?()
                return clock.now
            })
        engine.startFocus(on: task.timerTask)
        onClock = {
            onClock = nil
            #expect(throws: Never.self) { try other.lock() }
        }
        #expect(throws: CoreStoreError.busy) { try tasks.deleteTask(task.id, stopping: engine) }
        try other.unlock()
        #expect(engine.isHoldingSession)
        #expect(tasks.board.today.map(\.id) == [task.id])
    }

    /// Here it is locked once the session is stopped.
    @Test func aDeleteThatFailsAfterTheStopSaysBoth() throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let task = try tasks.addTask(title: "Write", topicID: topic.id, deadline: clock.now)
        let engine = timer(on: store)
        engine.startFocus(on: task.timerTask)
        let other = try OtherConnection(to: temporary.url)
        engine.onSessionEnded = { _, _, _ in #expect(throws: Never.self) { try other.lock() } }

        var shown: CommandFailure?
        let failure = Binding(get: { shown }, set: { shown = $0 })
        #expect(!failure.attempt("Couldn't delete the task") { try tasks.deleteTask(task.id, stopping: engine) })
        try other.unlock()
        #expect(shown?.message == """
        The focus session was stopped, but nothing was deleted. TuneNook's data is in use. Try again in a moment.
        """)
        #expect(!engine.isActive)
        #expect(tasks.board.today.map(\.id) == [task.id])
        try tasks.deleteTask(task.id, stopping: engine)
        #expect(tasks.board.today.isEmpty)
    }

    // MARK: The sheets

    /// The sheet of something that is gone closes, and an alert of its own would go with it.
    @Test(arguments: [false, true])
    func aSaveOfSomethingGoneIsToldByTheParent(isTopic: Bool) throws {
        let topic = try tasks.addTopic(name: "Work", colorHex: "#E5533D")
        let task = try tasks.addTask(title: "Write", topicID: topic.id, deadline: clock.now)
        try tasks.edit(task.id)
        try store.deleteTopic(topic.id, now: clock.now)

        var (sheet, parent): (CommandFailure?, CommandFailure?)
        let failures = SheetFailures(
            sheet: Binding(get: { sheet }, set: { sheet = $0 }), parent: Binding(get: { parent }, set: { parent = $0 }),
            goneMessage: "Gone.")
        let closes = failures.attempt("Couldn't save") {
            if isTopic {
                try tasks.updateTopic(topic.id, name: "Job")
            } else {
                try tasks.renameTask(task.id, to: "Edit")
            }
        }
        #expect(closes)
        #expect(tasks.edited == nil)
        #expect(sheet == nil)
        #expect(parent == CommandFailure("Couldn't save", message: "Gone."))
    }

    @Test func anyOtherFailedSaveStaysInTheSheet() throws {
        var (sheet, parent): (CommandFailure?, CommandFailure?)
        let failures = SheetFailures(
            sheet: Binding(get: { sheet }, set: { sheet = $0 }), parent: Binding(get: { parent }, set: { parent = $0 }),
            goneMessage: "Gone.")
        #expect(!failures.attempt("Couldn't save") { throw CoreStoreError.busy })
        #expect(sheet == CommandFailure("Couldn't save", CoreStoreError.busy))
        #expect(parent == nil)
        #expect(failures.attempt("Couldn't save") {})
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
