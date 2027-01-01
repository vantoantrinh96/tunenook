import Foundation
import Observation

/// The topics and tasks the Tasks screen shows, kept up to date with the store.
///
/// A command that fails throws and changes nothing here. One that succeeds shows at once, so a view
/// can animate it.
@MainActor
@Observable
final class TaskStore {
    /// How many done tasks one `loadMoreDone` adds.
    static let donePage = 200

    /// Every topic, the oldest first.
    private(set) var topics: [TopicItem] = []
    /// The open tasks that pass `filter`.
    private(set) var board = TaskBoard()
    /// Every open task whatever the filter, the oldest first. For the timer's menu and the deadlines.
    private(set) var openTasks: [TaskItem] = []
    /// The done tasks that pass `filter`, the last done first. Empty until `loadMoreDone`.
    private(set) var doneTasks: [TaskItem] = []
    /// The task in the editor. Kept up to date, and nil once it is gone.
    private(set) var edited: TaskItem?
    /// The start of the day `board` is for.
    private(set) var today: Date
    /// Falls back to all once its topic is gone.
    var filter: TopicFilter = .all {
        didSet {
            guard filter != oldValue else { return }
            doneLimit = min(doneLimit, Self.donePage)
            showBoard()
            // Never those of the topic before.
            if !refreshDone(now: clock()) { doneTasks = [] }
        }
    }

    var hasMoreDone: Bool { doneTasks.count < board.doneCount }

    /// The calendar whose days the tasks are sorted into.
    var calendar: Calendar { store.locale.calendar }

    /// The tasks of all topics. `board` is taken from it, so that one query serves both.
    @ObservationIgnored private var wholeBoard = TaskBoard()
    @ObservationIgnored private let store: CoreStore
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var doneLimit = 0
    @ObservationIgnored private var observations: [CoreStore.Observation] = []
    @ObservationIgnored private var dayWatch: DayWatch?

    init(
        store: CoreStore,
        clock: @escaping () -> Date = Date.init,
        pause: @escaping DayWatch.Pause = DayWatch.sleep
    ) {
        self.store = store
        self.clock = clock
        today = store.locale.calendar.startOfDay(for: clock())
        // Before the first read, so a change that comes during it is not missed.
        observations = [
            store.observe([.topics, .tasks]) { [weak self] in self?.refreshTopics() },
            store.observe([.tasks, .sessions]) { [weak self] in self?.refreshTasks() },
            store.observeLocale { [weak self] in self?.refreshTasks() },
        ]
        refresh()
        dayWatch = DayWatch(pause: pause) { [weak self] in self?.checkDay() }
    }

    /// Reads everything again. What can't be read stays as it is.
    func refresh() {
        refreshTopics()
        refreshTasks()
    }

    func topic(_ id: UUID) -> TopicItem? { topics.first { $0.id == id } }

    // MARK: Done tasks

    /// Loads the first page of the done tasks, or one more.
    /// - Returns: false if they can't be read, and then nothing has changed.
    @discardableResult
    func loadMoreDone() -> Bool {
        let limit = doneLimit
        doneLimit += Self.donePage
        if refreshDone(now: clock()) { return true }
        doneLimit = limit
        return false
    }

    /// For each row of a done task that comes on screen: the last one loads the next page. Telling of it
    /// again does nothing, as it is not the last any more.
    /// - Returns: false if the page can't be read.
    @discardableResult
    func doneTaskAppeared(_ id: UUID) -> Bool {
        guard id == doneTasks.last?.id, hasMoreDone else { return true }
        return loadMoreDone()
    }

    /// Stops reading the done tasks until the next `loadMoreDone`.
    func hideDone() {
        doneLimit = 0
        if !doneTasks.isEmpty { doneTasks = [] }
    }

    // MARK: The editor

    func edit(_ id: UUID) throws(CoreStoreError) {
        edited = try existing(id)
    }

    func endEditing() {
        if edited != nil { edited = nil }
    }

    // MARK: Topics

    @discardableResult
    func addTopic(name: String, colorHex: String) throws(CoreStoreError) -> TopicItem {
        try run { now throws(CoreStoreError) in try store.addTopic(name: name, colorHex: colorHex, now: now) }
    }

    /// Changes what is given and leaves the rest.
    func updateTopic(_ id: UUID, name: String? = nil, colorHex: String? = nil) throws(CoreStoreError) {
        try run { now throws(CoreStoreError) in
            _ = try store.updateTopic(id, name: name, colorHex: colorHex, now: now)
        }
    }

    /// Deletes the topic with its tasks. `taskInUse` while a focus session on one is in progress.
    func deleteTopic(_ id: UUID) throws(CoreStoreError) {
        try run { now throws(CoreStoreError) in try store.deleteTopic(id, now: now) }
    }

    /// Moves the tasks of `source` to `target` and deletes `source`. The filter goes along.
    func mergeTopic(_ source: UUID, into target: UUID) throws(CoreStoreError) {
        try run { now throws(CoreStoreError) in
            try store.mergeTopic(source, into: target, now: now)
            if filter == .topic(source) { filter = .topic(target) }
        }
    }

    // MARK: Tasks

    @discardableResult
    func addTask(
        title: String, estimatedSessions: Int = 1, topicID: UUID, deadline: Date?
    ) throws(CoreStoreError) -> TaskItem {
        try run { now throws(CoreStoreError) in
            try store.addTask(
                title: title, estimatedSessions: estimatedSessions, topicID: topicID, deadline: deadline, now: now)
        }
    }

    /// Several changes at once, as the editor saves them.
    func updateTask(_ id: UUID, _ changes: TaskChanges) throws(CoreStoreError) {
        try run { now throws(CoreStoreError) in _ = try store.updateTask(id, changes, now: now) }
    }

    func renameTask(_ id: UUID, to title: String) throws(CoreStoreError) {
        try updateTask(id, TaskChanges(title: title))
    }

    func moveTask(_ id: UUID, to topicID: UUID) throws(CoreStoreError) {
        try updateTask(id, TaskChanges(topicID: topicID))
    }

    func setDeadline(_ deadline: Date?, of id: UUID) throws(CoreStoreError) {
        try updateTask(id, TaskChanges(deadline: deadline.map { .set($0) } ?? .remove))
    }

    func setDone(_ done: Bool, _ id: UUID) throws(CoreStoreError) {
        try run { now throws(CoreStoreError) in _ = try store.setTaskDone(id, done, now: now) }
    }

    /// Ticks the task off, or reopens it, whichever a click on it as shown means. A task that is locked by
    /// now, as the list was drawn before midnight, stays done.
    func toggleDone(_ task: TaskItem) throws(CoreStoreError) {
        guard try !existing(task.id).isLocked else { return refresh() }
        try setDone(!task.isDone, task.id)
    }

    /// `taskInUse` while a focus session on the task is in progress.
    func deleteTask(_ id: UUID) throws(CoreStoreError) {
        try run { now throws(CoreStoreError) in try store.deleteTask(id, now: now) }
    }

    // MARK: Private

    /// Read anew, whatever the lists show. One that is gone also leaves them.
    private func existing(_ id: UUID) throws(CoreStoreError) -> TaskItem {
        if let task = try store.task(id, now: clock()) { return task }
        refresh()
        throw .notFound
    }

    private func run<T>(_ command: (Date) throws(CoreStoreError) -> T) throws(CoreStoreError) -> T {
        do {
            let result = try command(clock())
            refresh()
            return result
        } catch {
            // Something shown here is gone, and its notice is still to come.
            if error == .notFound { refresh() }
            throw error
        }
    }

    private func refreshTopics() {
        guard let topics = store.read("topics", { store throws(CoreStoreError) in try store.topics() }) else { return }
        if self.topics != topics { self.topics = topics }
        filter = filter.keeping(topics)
        // It counts the done tasks by these.
        showBoard()
    }

    private func refreshTasks() {
        let now = clock()
        refreshDone(now: now)
        refreshEdited(now: now)
        let board = store.read("the task board") { store throws(CoreStoreError) in
            try store.taskBoard(topicID: nil, now: now)
        }
        // `today` stays behind if this failed, so the next look at the clock tries again.
        guard let board else { return }
        wholeBoard = board
        let openTasks = board.openTasks
        if self.openTasks != openTasks { self.openTasks = openTasks }
        showBoard()
        let today = store.locale.calendar.startOfDay(for: now)
        if self.today != today { self.today = today }
    }

    private func showBoard() {
        let board = wholeBoard.filtered(by: filter, topics: topics)
        if self.board != board { self.board = board }
    }

    /// - Returns: false if they can't be read.
    @discardableResult
    private func refreshDone(now: Date) -> Bool {
        guard doneLimit > 0 else { return true }
        let (topicID, limit) = (filter.topicID, doneLimit)
        let done = store.read("done tasks") { store throws(CoreStoreError) in
            try store.doneTasks(topicID: topicID, limit: limit, now: now)
        }
        guard let done else { return false }
        if doneTasks != done { doneTasks = done }
        return true
    }

    private func refreshEdited(now: Date) {
        guard let id = edited?.id else { return }
        let task = store.read("the edited task") { store throws(CoreStoreError) in try store.task(id, now: now) }
        if let task, edited != task { edited = task }
    }

    /// Regroups the tasks on a new day, and returns the seconds until the next one.
    private func checkDay() -> TimeInterval {
        let now = clock()
        let calendar = store.locale.calendar
        let day = calendar.startOfDay(for: now)
        if day != today { refreshTasks() }
        let next = calendar.date(byAdding: .day, value: 1, to: day) ?? now
        return calendar.startOfDay(for: next).timeIntervalSince(now)
    }
}

// What the timer's task needs: the store refuses to delete it while its focus session is in progress.
extension TaskStore {
    /// Deletes the task. If it is the timer's, the timer stops, without counting the session, and lets go of it.
    func deleteTask(_ id: UUID, stopping engine: TimerEngine) throws(CoreStoreError) {
        try stopping(engine, if: engine.currentTaskID == id) { () throws(CoreStoreError) in try deleteTask(id) }
    }

    /// Deletes the topic with its tasks. If the timer's is among them, the timer does as for `deleteTask`.
    func deleteTopic(_ id: UUID, stopping engine: TimerEngine) throws(CoreStoreError) {
        let hasTimersTask = engine.currentTask?.topicID == id
        try stopping(engine, if: hasTimersTask) { () throws(CoreStoreError) in try deleteTopic(id) }
    }

    /// The store is asked first, so a delete that fails for another reason leaves the session alone.
    private func stopping(
        _ engine: TimerEngine, if isTimersTask: Bool, _ delete: () throws(CoreStoreError) -> Void
    ) throws(CoreStoreError) {
        do {
            try delete()
        } catch {
            guard error == .taskInUse else { throw error }
            try engine.attempt { $0.abandon() }
            try delete()
        }
        guard isTimersTask else { return }
        // A break goes with it too. The store has let go of the task already; this has it show at once.
        engine.abandon()
        engine.setCurrentTask(nil)
    }
}
