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
            if !refreshDone(now: clock()) {
                // Never those of the topic before.
                doneTasks = []
                tellDoneFailed()
            }
        }
    }

    var hasMoreDone: Bool { doneTasks.count < board.doneCount }

    /// The last done task loaded, if there are more to load after it. What loads them should be a new view
    /// for each of these: a row that becomes the last one may have been on screen for long.
    var doneEnd: UUID? { hasMoreDone && !needsDoneRetry ? doneTasks.last?.id : nil }
    /// Whether done tasks that should show could not be read. `loadMoreDone` tries again, as does the next
    /// change.
    private(set) var needsDoneRetry = false
    /// Why, for an alert.
    var doneFailure: CommandFailure?

    /// The calendar whose days the tasks are sorted into.
    private(set) var calendar: Calendar
    /// `topics` by ID, as every row asks for its own.
    private var topicsByID: [UUID: TopicItem] = [:]

    /// The tasks of all topics. `board` is taken from it, so that one query serves both.
    @ObservationIgnored private var wholeBoard = TaskBoard()
    /// What the topics with their counts, and the tasks, change with.
    private static let topicAreas: Set<Area> = [.topics, .tasks]
    private static let taskAreas: Set<Area> = [.tasks, .sessions]

    @ObservationIgnored private let store: CoreStore
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var doneLimit = 0
    /// The store's `changeCount` before the topics were last read, the tasks, and the done ones from the
    /// first on. Nil if that failed, so the next notice reads again in any case.
    @ObservationIgnored private var seenTopics: Int?
    @ObservationIgnored private var seenTasks: Int?
    @ObservationIgnored private var seenDone: Int?
    @ObservationIgnored private var observations: [CoreStore.Observation] = []
    @ObservationIgnored private var dayWatch: DayWatch?

    init(
        store: CoreStore,
        clock: @escaping () -> Date = Date.init,
        pause: @escaping DayWatch.Pause = DayWatch.sleep
    ) {
        self.store = store
        self.clock = clock
        let calendar = store.locale.calendar
        self.calendar = calendar
        today = calendar.startOfDay(for: clock())
        // Before the first read, so a change that comes during it is not missed.
        observations = [
            store.observe(Self.topicAreas) { [weak self] in self?.topicsChanged() },
            store.observe(Self.taskAreas) { [weak self] in self?.tasksChanged() },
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

    func topic(_ id: UUID) -> TopicItem? { topicsByID[id] }

    // MARK: Done tasks

    /// Loads the first page of the done tasks, or one more.
    /// - Returns: false if they can't be read. Then the list stays as it is, and `doneFailure` tells.
    @discardableResult
    func loadMoreDone() -> Bool {
        let now = clock()
        // With a change not seen yet, the next page may not start where the list ends.
        let isUpToDate = seenDone == store.changeCount(of: Self.taskAreas)
        let isLoaded = if isUpToDate, !doneTasks.isEmpty, doneTasks.count == doneLimit {
            appendDone(now: now)
        } else {
            readDone(limit: doneTasks.isEmpty ? Self.donePage : doneLimit + Self.donePage, now: now)
        }
        if !isLoaded { tellDoneFailed() }
        return isLoaded
    }

    /// For when what stands after the row `end` comes on screen: loads the next page. Telling of it again
    /// does nothing, as the list ends elsewhere by then.
    func doneEndAppeared(_ end: UUID) {
        if end == doneEnd { loadMoreDone() }
    }

    /// Stops reading the done tasks until the next `loadMoreDone`.
    func hideDone() {
        doneLimit = 0
        if !doneTasks.isEmpty { doneTasks = [] }
        if needsDoneRetry { needsDoneRetry = false }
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

    /// A command here has read what it changed by the time of its notice. Anything else is news.
    private func topicsChanged() {
        if seenTopics != store.changeCount(of: Self.topicAreas) { refreshTopics() }
    }

    private func tasksChanged() {
        if seenTasks != store.changeCount(of: Self.taskAreas) { refreshTasks() }
    }

    private func refreshTopics() {
        let count = store.changeCount(of: Self.topicAreas)
        let topics = store.read("topics") { store throws(CoreStoreError) in try store.topics() }
        seenTopics = topics == nil ? nil : count
        guard let topics else { return }
        if self.topics != topics {
            self.topics = topics
            topicsByID = Dictionary(topics.map { ($0.id, $0) }) { first, _ in first }
        }
        filter = filter.keeping(topics)
        // It counts the done tasks by these.
        showBoard()
    }

    private func refreshTasks() {
        let (count, now, calendar) = (store.changeCount(of: Self.taskAreas), clock(), store.locale.calendar)
        if self.calendar != calendar { self.calendar = calendar }
        let isDoneRead = refreshDone(now: now)
        let isEditedRead = refreshEdited(now: now)
        let board = store.read("the task board") { store throws(CoreStoreError) in
            try store.taskBoard(topicID: nil, now: now)
        }
        seenTasks = board != nil && isDoneRead && isEditedRead ? count : nil
        // `today` stays behind if this failed, so the next look at the clock tries again.
        guard let board else { return }
        wholeBoard = board
        let openTasks = board.openTasks
        if self.openTasks != openTasks { self.openTasks = openTasks }
        showBoard()
        let today = calendar.startOfDay(for: now)
        if self.today != today { self.today = today }
    }

    private func showBoard() {
        let board = wholeBoard.filtered(by: filter, topics: topics)
        if self.board != board { self.board = board }
    }

    /// Reads as many of the done tasks as there are pages loaded.
    /// - Returns: false if they can't be read.
    private func refreshDone(now: Date) -> Bool {
        doneLimit == 0 || readDone(limit: doneLimit, now: now)
    }

    /// Reads the done tasks from the first on.
    private func readDone(limit: Int, now: Date) -> Bool {
        let (count, topicID) = (store.changeCount(of: Self.taskAreas), filter.topicID)
        let done = store.read("done tasks") { store throws(CoreStoreError) in
            try store.doneTasks(topicID: topicID, limit: limit, now: now)
        }
        guard let done else { return false }
        (doneLimit, seenDone) = (limit, count)
        if doneTasks != done { doneTasks = done }
        doneLoaded()
        return true
    }

    private func appendDone(now: Date) -> Bool {
        let (topicID, offset) = (filter.topicID, doneTasks.count)
        let page = store.read("more done tasks") { store throws(CoreStoreError) in
            try store.doneTasks(topicID: topicID, offset: offset, limit: Self.donePage, now: now)
        }
        guard let page else { return false }
        doneLimit += Self.donePage
        // A change that is saved but not counted yet may have shifted the page. Its notice reads all of them
        // again; until then no row may be there twice.
        let loaded = Set(doneTasks.map(\.id))
        doneTasks += page.filter { !loaded.contains($0.id) }
        doneLoaded()
        return true
    }

    private func doneLoaded() {
        if needsDoneRetry { needsDoneRetry = false }
        if doneFailure != nil { doneFailure = nil }
    }

    private func tellDoneFailed() {
        needsDoneRetry = doneLimit > 0
        // So that a notice still to come reads them too.
        seenTasks = nil
        doneFailure = CommandFailure("Couldn't load the done tasks", message: "Try again in a moment.")
    }

    /// - Returns: false if it can't be read.
    private func refreshEdited(now: Date) -> Bool {
        guard let id = edited?.id else { return true }
        let task = store.read("the edited task") { store throws(CoreStoreError) in try store.task(id, now: now) }
        guard let task else { return false }
        if edited != task { edited = task }
        return true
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
    func deleteTask(_ id: UUID, stopping engine: TimerEngine) throws {
        try stopping(engine, if: engine.currentTaskID == id) { () throws(CoreStoreError) in try deleteTask(id) }
    }

    /// Deletes the topic with its tasks. If the timer's is among them, the timer does as for `deleteTask`.
    func deleteTopic(_ id: UUID, stopping engine: TimerEngine) throws {
        let hasTimersTask = engine.currentTask?.topicID == id
        try stopping(engine, if: hasTimersTask) { () throws(CoreStoreError) in try deleteTopic(id) }
    }

    /// The store is asked first, so a delete that fails for another reason leaves the session alone.
    private func stopping(
        _ engine: TimerEngine, if isTimersTask: Bool, _ delete: () throws(CoreStoreError) -> Void
    ) throws {
        do {
            try delete()
        } catch {
            guard error == .taskInUse else { throw error }
            let wasActive = engine.isActive
            try engine.attempt { $0.abandon() }
            do {
                try delete()
            } catch {
                guard wasActive, !engine.isActive else { throw error }
                throw StoppedOnly(cause: error)
            }
        }
        guard isTimersTask else { return }
        // A break goes with it too. The store has let go of the task already; this has it show at once.
        engine.abandon()
        engine.setCurrentTask(nil)
    }
}

/// The timer was stopped for a delete, which then failed.
private struct StoppedOnly: LocalizedError {
    let cause: CoreStoreError

    var errorDescription: String? {
        "The focus session was stopped, but nothing was deleted. \(cause.localizedDescription)"
    }
}
