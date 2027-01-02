import CoreBindings
import Foundation
import os

/// A part of the data that views follow.
typealias Area = CoreBindings.Area
typealias SettingKey = CoreBindings.SettingKey
/// How a store began: waiting for an import, with one, or empty.
typealias ImportState = CoreBindings.ImportState
/// What the views show after an import.
typealias ImportReport = CoreBindings.ImportReport

/// TuneNook's data in the shared core: one open store, in the app's types.
///
/// Any thread may call it, and every call runs on the caller's thread. On the main actor:
///
/// - Commands and one-screen queries are fine: they take well under a few milliseconds.
/// - The first `progress`, `heatmap` or `weeklyTotals` after the time zone or the hour days start at
///   has changed counts all days anew, up to about 30 ms for ten years of sessions. That is once per
///   change, so the facades accept it.
/// - `syncPass` is not. It is `async` and leaves the main actor by itself. Calls made meanwhile wait
///   for its transaction.
///
/// While another process writes, a command fails as `busy` after a quarter of a second. On the main actor
/// that is the answer: the views say so, and the timer tries again later. Who can wait longer calls it in
/// `waiting`.
final class CoreStore: Sendable {
    private let core: Core
    /// The core holds it too. It doesn't know the store, so there is no cycle.
    private let notices: Notices
    /// What the core was last told, or is being told. Never held while the core is called: that may end in
    /// a notice, and whoever gets it may ask for the locale.
    private let currentLocale: OSAllocatedUnfairLock<(locale: CoreLocale, version: Int)>
    private let hooks: Hooks
    /// Held for each try in `waiting`, and for the pause after one that failed.
    private let turn = NSLock()

    /// Where tests step in. The app uses none.
    struct Hooks: Sendable {
        /// Called after each query of a facade, with its name. Throwing makes the query fail.
        var didRead: (@Sendable (CoreStore, String) throws(CoreStoreError) -> Void)?
        /// Called with each notice, on the thread that made the change.
        var didChange: (@Sendable () -> Void)?
    }

    /// Opens the store, making the file and its folder if they are missing.
    /// - Parameter deviceID: what a new store stamps its changes with. An existing one keeps its own.
    init(
        path: URL, deviceID: String, locale: CoreLocale = .current, now: Date = .now, hooks: Hooks = Hooks()
    ) throws(CoreStoreError) {
        let config = OpenConfig(
            dbPath: path.path(percentEncoded: false), deviceId: deviceID,
            timeZone: locale.timeZone.identifier, utcOffsetSeconds: Int32(clamping: locale.utcOffsetSeconds),
            firstWeekday: UInt8(clamping: locale.firstWeekday), nowMs: now.milliseconds)
        core = try Self.translating { try Core.open(config: config) }
        currentLocale = OSAllocatedUnfairLock(initialState: (locale, 0))
        notices = Notices(didChange: hooks.didChange)
        self.hooks = hooks
        core.setListener(listener: notices)
    }

    /// Where the app keeps its store. Nothing is made there until a store is opened.
    static func defaultPath() -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("tunenook.sqlite")
    }

    /// The ID this store stamps its changes with.
    var deviceID: String { core.deviceId() }

    // MARK: Waiting for another process

    /// Runs a command, and again while another process keeps the store `busy`, until five seconds have
    /// passed. Blocks the thread meanwhile, so it is not for the main one. `command` should only use the store,
    /// as other callers wait for it, and must not call this again.
    ///
    /// A command that was `busy` has done nothing, so all of it can be run again. The core itself waits only
    /// briefly, as nobody else can use the store meanwhile. A tick of the timer gets in during the pauses,
    /// and there is one after every failed try, as the callers of this take turns.
    ///
    /// The turns come in no particular order, and the five seconds include the wait for the first. So with
    /// several callers one may have a single try, and wait somewhat longer than that for it.
    func waiting<T>(_ command: (CoreStore) throws(CoreStoreError) -> T) throws(CoreStoreError) -> T {
        // Tests call the tools on the main actor, where nobody notices the wait.
        assert(!Thread.isMainThread || TestHosting.isActive, "this blocks the thread for up to five seconds")
        let start = ContinuousClock.now
        while true {
            turn.lock()
            defer { turn.unlock() }
            do {
                return try command(self)
            } catch {
                guard error == .busy, ContinuousClock.now - start < .seconds(5) else { throw error }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    // MARK: Locale

    var locale: CoreLocale { currentLocale.withLock { $0.locale } }

    /// Changes which days and weeks everything is counted in. Waits for a write in progress. Of several
    /// callers at a time one wins, and once all have returned the core and `locale` agree on which.
    func setLocale(_ locale: CoreLocale) {
        var told = currentLocale.withLock { current in
            current = (locale, current.version + 1)
            return current
        }
        while true {
            core.setLocale(
                timeZone: told.locale.timeZone.identifier,
                utcOffsetSeconds: Int32(clamping: told.locale.utcOffsetSeconds),
                firstWeekday: UInt8(clamping: told.locale.firstWeekday))
            // Another caller may have told the core a newer one before this one got there. Whoever told it
            // last sees that here and puts it right.
            let latest = currentLocale.withLock { $0 }
            if latest.version == told.version { break }
            told = latest
        }
        notices.localeChanged()
    }

    // MARK: Change notices

    /// Keeps an observer of the store going until it is cancelled or released.
    final class Observation: Sendable {
        private let notices: Notices
        private let id: Int

        fileprivate init(notices: Notices, id: Int) {
            self.notices = notices
            self.id = id
        }

        deinit { cancel() }

        /// The body is not called again. From another thread than the main one, a call that has just
        /// begun may still be finishing.
        func cancel() { notices.remove(id) }
    }

    /// How many changes of `areas` the store has told of. A change is saved before it is counted, and
    /// counted before its observers are called. So whoever takes this, then reads, and finds it the same
    /// later has seen every change there was, and can leave out the notices still to come.
    func changeCount(of areas: Set<Area>) -> Int { notices.changeCount(of: areas) }

    /// Calls `body` on the main actor after one of `areas` changed, whoever changed it. Changes that
    /// come before it gets its turn are one call. It means "read these again", no more.
    ///
    /// The store keeps `body` as long as the observation lasts, so `body` should hold neither the store
    /// nor the observation's owner strongly.
    ///
    /// - Parameter ignoresPasses: leaves out what a sync pass changed, for who starts passes. Any other change
    ///   made while one runs still counts.
    func observe(
        _ areas: Set<Area>, ignoresPasses: Bool = false, _ body: @escaping @MainActor () -> Void
    ) -> Observation {
        Observation(
            notices: notices,
            id: notices.add(areas: areas, followsLocale: false, ignoresPasses: ignoresPasses, body: body))
    }

    /// Like `observe`, after the time zone or the first weekday changed.
    func observeLocale(_ body: @escaping @MainActor () -> Void) -> Observation {
        Observation(notices: notices, id: notices.add(areas: [], followsLocale: true, ignoresPasses: false, body: body))
    }

    // MARK: Topics

    /// Every topic, the oldest first.
    func topics() throws(CoreStoreError) -> [TopicItem] {
        try call { try $0.topics().map(TopicItem.init) }
    }

    func addTopic(name: String, colorHex: String, now: Date) throws(CoreStoreError) -> TopicItem {
        try call { try TopicItem($0.addTopic(name: name, colorHex: colorHex, nowMs: now.milliseconds)) }
    }

    /// Changes what is given and leaves the rest.
    func updateTopic(
        _ id: UUID, name: String? = nil, colorHex: String? = nil, now: Date
    ) throws(CoreStoreError) -> TopicItem {
        try call {
            try TopicItem($0.updateTopic(id: id.uuidString, name: name, colorHex: colorHex, nowMs: now.milliseconds))
        }
    }

    /// Deletes the topic and its tasks; their sessions stay. `taskInUse` while a focus session on one
    /// of them is in progress.
    func deleteTopic(_ id: UUID, now: Date) throws(CoreStoreError) {
        try call { try $0.deleteTopic(id: id.uuidString, nowMs: now.milliseconds) }
    }

    /// Moves the tasks of `source` to `target` and deletes `source`.
    func mergeTopic(_ source: UUID, into target: UUID, now: Date) throws(CoreStoreError) {
        try call {
            try $0.mergeTopic(sourceId: source.uuidString, targetId: target.uuidString, nowMs: now.milliseconds)
        }
    }

    // MARK: Tasks

    /// The tasks of one topic, or of all.
    func taskBoard(topicID: UUID?, now: Date) throws(CoreStoreError) -> TaskBoard {
        try call { try TaskBoard($0.taskBoard(topicId: topicID?.uuidString, nowMs: now.milliseconds)) }
    }

    /// The tasks of one topic, or of all, the done ones only if asked for, and every topic. As of one
    /// moment, whoever writes meanwhile.
    func taskOverview(topicID: UUID?, withDone: Bool, now: Date) throws(CoreStoreError) -> TaskOverview {
        try call {
            try TaskOverview($0.taskList(topicId: topicID?.uuidString, withDone: withDone, nowMs: now.milliseconds))
        }
    }

    /// The done tasks of one topic, or of all, the last done first.
    func doneTasks(topicID: UUID?, offset: Int = 0, limit: Int, now: Date) throws(CoreStoreError) -> [TaskItem] {
        try call {
            try $0.doneTasks(
                topicId: topicID?.uuidString, offset: UInt32(clamping: offset), limit: UInt32(clamping: limit),
                nowMs: now.milliseconds
            ).map(TaskItem.init)
        }
    }

    func task(_ id: UUID, now: Date) throws(CoreStoreError) -> TaskItem? {
        try call { try $0.task(id: id.uuidString, nowMs: now.milliseconds).map(TaskItem.init) }
    }

    func addTask(
        title: String, estimatedSessions: Int, topicID: UUID, deadline: Date?, now: Date
    ) throws(CoreStoreError) -> TaskItem {
        let task = NewTask(
            title: title, estimatedSessions: Int64(estimatedSessions), topicId: topicID.uuidString,
            deadlineMs: deadline?.milliseconds)
        return try call { try TaskItem($0.addTask(task: task, nowMs: now.milliseconds)) }
    }

    func updateTask(_ id: UUID, _ changes: TaskChanges, now: Date) throws(CoreStoreError) -> TaskItem {
        try call { try TaskItem($0.updateTask(id: id.uuidString, patch: changes.core, nowMs: now.milliseconds)) }
    }

    /// A task that is so already keeps the time it was done.
    func setTaskDone(_ id: UUID, _ done: Bool, now: Date) throws(CoreStoreError) -> TaskItem {
        try call { try TaskItem($0.setTaskDone(id: id.uuidString, done: done, nowMs: now.milliseconds)) }
    }

    /// Deletes the task; its sessions stay. `taskInUse` while a focus session on it is in progress.
    func deleteTask(_ id: UUID, now: Date) throws(CoreStoreError) {
        try call { try $0.deleteTask(id: id.uuidString, nowMs: now.milliseconds) }
    }

    // MARK: Sessions, goal, settings, rewards

    /// The last started first, at most 500 a page.
    func sessions(_ query: SessionQuery, offset: Int = 0, limit: Int) throws(CoreStoreError) -> SessionPage {
        try call {
            try SessionPage($0.sessionsPage(
                filter: query.core, offset: UInt32(clamping: offset), limit: UInt32(clamping: limit)))
        }
    }

    func goal() throws(CoreStoreError) -> DailyGoal {
        try call { DailyGoal(try $0.currentGoal()) }
    }

    /// Sets the goal from today on. Whether past days met theirs never changes.
    func setGoal(_ goal: DailyGoal, now: Date) throws(CoreStoreError) {
        try call {
            try $0.setGoal(kind: goal.kind.core, target: UInt32(clamping: goal.target), nowMs: now.milliseconds)
        }
    }

    func settings() throws(CoreStoreError) -> SyncedSettings {
        try call { SyncedSettings(try $0.settings()) }
    }

    /// `invalid` if the value has the wrong type or is not one the settings offer.
    func setSetting(_ key: SettingKey, to value: SyncValue, now: Date) throws(CoreStoreError) {
        try call { try $0.setSetting(key: key, value: value.core, nowMs: now.milliseconds) }
    }

    /// Sets all of these, and the goal from today on, as one change. If one value is `invalid` nothing is set.
    /// Returns what all settings and the goal are then.
    @discardableResult
    func setSettings(
        _ values: [SettingKey: SyncValue], goal: DailyGoal? = nil, now: Date
    ) throws(CoreStoreError) -> (settings: SyncedSettings, goal: DailyGoal) {
        try call {
            let saved = try $0.setSettings(
                values: values.map { SettingChange(key: $0.key, value: $0.value.core) },
                goal: goal.map { Goal(kind: $0.kind.core, target: UInt32(clamping: $0.target)) },
                nowMs: now.milliseconds)
            return (SyncedSettings(saved.settings), DailyGoal(saved.goal))
        }
    }

    func rewardState() throws(CoreStoreError) -> RewardState {
        try call { RewardState(try $0.rewardState()) }
    }

    /// `invalid` unless the icon is unlocked.
    func selectIcon(_ id: String, now: Date) throws(CoreStoreError) {
        try call { try $0.selectIcon(id: id, nowMs: now.milliseconds) }
    }

    /// Unlocks what was earned so far and returns what is new. For launch: these are not celebrated.
    func unlockEarned(now: Date) throws(CoreStoreError) -> [String] {
        try call { try $0.unlockEarned(nowMs: now.milliseconds) }
    }

    // MARK: Stats

    func progress(now: Date) throws(CoreStoreError) -> ProgressSummary {
        try call { ProgressSummary(try $0.progress(nowMs: now.milliseconds)) }
    }

    /// With the last `days` focus days, today last. As of one moment, whoever writes meanwhile. `invalid` for
    /// more than 400.
    func progress(
        days: Int, now: Date
    ) throws(CoreStoreError) -> (summary: ProgressSummary, days: [HeatmapDay]) {
        try call {
            let progress = try $0.progressWithDays(days: UInt32(clamping: days), nowMs: now.milliseconds)
            return (ProgressSummary(progress.progress), progress.days.map(HeatmapDay.init))
        }
    }

    /// Every focus day from the one `from` is in to the one `to` is in. `invalid` for more than 400, or if
    /// they are the wrong way round.
    func heatmap(from: Date, to: Date, now: Date) throws(CoreStoreError) -> [HeatmapDay] {
        try call {
            try $0.heatmap(
                fromDayMs: from.milliseconds, toDayMs: to.milliseconds, nowMs: now.milliseconds
            ).map(HeatmapDay.init)
        }
    }

    /// Focus in each of the last `weeks` weeks, the oldest first.
    func weeklyTotals(weeks: Int, now: Date) throws(CoreStoreError) -> [WeekTotal] {
        try call { try $0.weeklyTotals(weeks: UInt32(clamping: weeks), nowMs: now.milliseconds).map(WeekTotal.init) }
    }

    /// For tasks done at `since` or later, or for all.
    func estimateReport(since: Date?, missLimit: Int = 5) throws(CoreStoreError) -> EstimateAccuracy {
        try call {
            try EstimateAccuracy($0.estimateReport(
                sinceMs: since?.milliseconds, missLimit: UInt32(clamping: missLimit)))
        }
    }

    // MARK: Timer

    func timerState() throws(CoreStoreError) -> StoreTimerState {
        try call { try StoreTimerState($0.timerState()) }
    }

    /// Whether a focus session on this task is in progress.
    func timerIsTaskLocked(_ id: UUID) -> Bool {
        core.timerIsTaskLocked(taskId: id.uuidString)
    }

    /// Replaces the task without touching a session in progress.
    func timerSetCurrentTask(_ id: UUID?) throws(CoreStoreError) -> StoreTimerOutcome {
        try timer { try $0.timerSetCurrentTask(taskId: id?.uuidString) }
    }

    /// Starts the current phase if the timer is idle. Passing a task switches to it, idle or not.
    func timerStart(taskID: UUID? = nil, now: Date) throws(CoreStoreError) -> StoreTimerOutcome {
        try timer { try $0.timerStart(taskId: taskID?.uuidString, nowMs: now.milliseconds) }
    }

    /// Picks the task to focus on, stopping a focus session in progress for another one.
    func timerSelectTask(_ id: UUID?, now: Date) throws(CoreStoreError) -> StoreTimerOutcome {
        try timer { try $0.timerSelectTask(taskId: id?.uuidString, nowMs: now.milliseconds) }
    }

    /// Starts a focus session on the task, abandoning any phase in progress.
    func timerStartFocus(on id: UUID, now: Date) throws(CoreStoreError) -> StoreTimerOutcome {
        try timer { try $0.timerStartFocus(taskId: id.uuidString, nowMs: now.milliseconds) }
    }

    /// Pauses the running phase, as of `date` if that is earlier than now.
    func timerPause(asOf date: Date? = nil, now: Date) throws(CoreStoreError) -> StoreTimerOutcome {
        try timer { try $0.timerPause(asOfMs: date?.milliseconds, nowMs: now.milliseconds) }
    }

    func timerResume(now: Date) throws(CoreStoreError) -> StoreTimerOutcome {
        try timer { try $0.timerResume(nowMs: now.milliseconds) }
    }

    /// Starts, pauses or resumes, whichever comes next.
    func timerToggle(now: Date) throws(CoreStoreError) -> StoreTimerOutcome {
        try timer { try $0.timerToggle(nowMs: now.milliseconds) }
    }

    /// Stops the current phase without counting it.
    func timerAbandon(now: Date) throws(CoreStoreError) -> StoreTimerOutcome {
        try timer { try $0.timerAbandon(nowMs: now.milliseconds) }
    }

    /// Stops the current phase and throws its session away, without touching the store.
    func timerDiscard(now: Date) throws(CoreStoreError) -> StoreTimerOutcome {
        try timer { $0.timerDiscard(nowMs: now.milliseconds) }
    }

    /// Ends a break early and moves on to focus.
    func timerSkipBreak(now: Date) throws(CoreStoreError) -> StoreTimerOutcome {
        try timer { try $0.timerSkipBreak(nowMs: now.milliseconds) }
    }

    /// Moves the clock on, completing every phase that has ended since. For about once a second.
    func timerTick(now: Date) throws(CoreStoreError) -> StoreTimerOutcome {
        try timer { try $0.timerTick(nowMs: now.milliseconds) }
    }

    /// Saves the phase that has ended, and only that one, and leaves the timer idle.
    func timerFinishPhase(now: Date) throws(CoreStoreError) -> StoreTimerOutcome {
        try timer { try $0.timerFinishPhase(nowMs: now.milliseconds) }
    }

    // MARK: Sync

    /// Merges the other Macs' files and returns this Mac's, as a whole or not at all. Runs off the
    /// main actor, and waits there while another process writes. Never start a pass because of a change
    /// it reported itself: `observe` can leave those out.
    nonisolated func syncPass(_ input: SyncInput, now: Date) async throws(CoreStoreError) -> SyncOutcome {
        // Detached, so it leaves the caller's actor whatever `nonisolated` comes to mean.
        let result = await Task.detached(priority: Task.currentPriority) {
            Result { () throws(CoreStoreError) in
                try self.waiting { store throws(CoreStoreError) in
                    // The core tells of its changes on this thread, before it returns.
                    try store.call { core in
                        try Notices.$isOfPass.withValue(true) {
                            SyncOutcome(try core.syncPass(input: input.core(now: now)))
                        }
                    }
                }
            }
        }.value
        return try result.get()
    }

    /// Whether this Mac has synced before.
    func syncHasBaseline() throws(CoreStoreError) -> Bool {
        try call { try $0.syncHasBaseline() }
    }

    // MARK: Import

    /// While it is `pending` the store must be neither shown nor synced. `ImportGate` sees to it.
    func importState() throws(CoreStoreError) -> ImportState {
        try call { try $0.importState() }
    }

    /// Notes that there is nothing to import. Only for when the old store's file does not exist.
    func markFreshInstall(now: Date) throws(CoreStoreError) {
        try call { try $0.markFreshInstall(nowMs: now.milliseconds) }
    }

    /// Gives the store the ID the other Macs know this one by. `importFailed` unless it is still
    /// `pending` and holds nothing.
    func adoptDeviceID(_ id: String) throws(CoreStoreError) {
        try call { try $0.adoptDeviceId(id: id) }
    }

    /// Takes over what the version before the core has, as a whole or not at all.
    func importLegacy(_ data: LegacyData) throws(CoreStoreError) -> ImportReport {
        try call { try $0.importLegacy(data: data) }
    }

    /// Tells what a copy of the old store's file is, before SwiftData opens it. Never for the original,
    /// which this may change. With the baseline it can tell rows that were lost from deleted ones.
    static func inspectLegacyStore(copy: URL, baseline: Data?) throws(CoreStoreError) -> LegacyStoreKind {
        try translating {
            try CoreBindings.inspectLegacyStore(copyPath: copy.path(percentEncoded: false), baseline: baseline)
        }
    }

    // MARK: Private

    private func call<T>(_ body: (Core) throws -> T) throws(CoreStoreError) -> T {
        try Self.translating { try body(core) }
    }

    private func timer(_ command: (Core) throws -> TimerOutcome) throws(CoreStoreError) -> StoreTimerOutcome {
        try call { try StoreTimerOutcome(command($0)) }
    }

    static func translating<T>(_ body: () throws -> T) throws(CoreStoreError) -> T {
        do {
            return try body()
        } catch let error as CoreError {
            throw CoreStoreError(error)
        } catch let error as CoreStoreError {
            throw error
        } catch {
            // The bridge's own error, such as a panic it caught in the core.
            let reason = "the core failed unexpectedly: \(error.localizedDescription)"
            DiagnosticLog.write(.system, "store: \(reason)")
            throw .database(reason: reason)
        }
    }
}

extension CoreStore {
    /// Runs a query for a facade. If it fails the log has a line, and the facade goes on showing what
    /// it has.
    func read<T>(_ what: String, _ query: (CoreStore) throws(CoreStoreError) -> T) -> T? {
        do {
            let result = try query(self)
            try hooks.didRead?(self, what)
            return result
        } catch {
            DiagnosticLog.write(.system, "store: could not read \(what): \(error)")
            return nil
        }
    }
}

/// Passes the core's notices on to the observers, on the main actor.
private final class Notices: ChangeListener {
    /// Whether the command that runs in this task is a sync pass.
    @TaskLocal static var isOfPass = false

    private struct Observer: Sendable {
        let areas: Set<Area>
        let followsLocale: Bool
        let ignoresPasses: Bool
        let body: @MainActor () -> Void
        /// Whether a call is on its way, which covers any change until it starts.
        var isDue = false
    }

    private struct State: Sendable {
        var observers: [Int: Observer] = [:]
        var lastID = 0
        /// Only ever goes up.
        var changeCounts: [Area: Int] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let didChange: (@Sendable () -> Void)?

    init(didChange: (@Sendable () -> Void)?) { self.didChange = didChange }

    func changeCount(of areas: Set<Area>) -> Int {
        state.withLock { state in areas.reduce(0) { $0 + state.changeCounts[$1, default: 0] } }
    }

    func add(
        areas: Set<Area>, followsLocale: Bool, ignoresPasses: Bool, body: @escaping @MainActor () -> Void
    ) -> Int {
        state.withLock { state in
            state.lastID += 1
            state.observers[state.lastID] = Observer(
                areas: areas, followsLocale: followsLocale, ignoresPasses: ignoresPasses, body: body)
            return state.lastID
        }
    }

    func remove(_ id: Int) {
        // Handed out of the lock, as releasing the body may run anything.
        _ = state.withLock { $0.observers.removeValue(forKey: id) }
    }

    /// On the thread that ran the command.
    func changed(areas: [Area]) {
        state.withLock { state in
            for area in areas { state.changeCounts[area, default: 0] += 1 }
        }
        didChange?()
        let isOfPass = Self.isOfPass
        notify { !$0.areas.isDisjoint(with: areas) && !(isOfPass && $0.ignoresPasses) }
    }

    func localeChanged() {
        notify(where: \.followsLocale)
    }

    private func notify(where isConcerned: @Sendable (Observer) -> Bool) {
        let due = state.withLock { state in
            let due = state.observers.filter { !$0.value.isDue && isConcerned($0.value) }.keys.sorted()
            for id in due { state.observers[id]?.isDue = true }
            return due
        }
        guard !due.isEmpty else { return }
        Task { @MainActor in
            for id in due { self.deliver(to: id) }
        }
    }

    @MainActor
    private func deliver(to id: Int) {
        // No longer due before the body reads, so a change during the read brings another call.
        let body = state.withLock { state in
            state.observers[id]?.isDue = false
            return state.observers[id]?.body
        }
        body?()
    }
}
