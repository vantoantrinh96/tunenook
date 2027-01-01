import Foundation
import Observation

/// A task as the timer knows it.
struct TimerTask: Equatable, Sendable {
    let id: UUID
    var title: String
}

/// The focus timer as the app sees it. The core runs the state machine and saves each session that
/// ends; this keeps an observable copy of its state, reads the clock and passes its events on.
/// Remaining time is always derived from an end date, so the timer stays correct across sleep,
/// throttling or a closed menu.
///
/// A command the store can't carry out leaves the timer as it was, with a line in the log. A session
/// whose end can't be saved has not ended: the next tick tries again.
@MainActor
@Observable
final class TimerEngine {
    enum Status: Equatable {
        case idle
        case running(endsAt: Date)
        case paused(remaining: TimeInterval)
    }

    private(set) var phase: SessionKind = .focus
    private(set) var status: Status = .idle
    /// Focus sessions completed today; drives the long-break cycle, which starts over each day.
    private(set) var completedFocusCount = 0
    private(set) var now: Date
    private(set) var currentTaskID: UUID?
    private(set) var currentTaskTitle: String?

    /// Called whenever a phase ends, completed or not, once its session is saved. With the title of its
    /// task, and for a completed focus session what it led to.
    @ObservationIgnored var onSessionEnded: ((EndedSession, _ taskTitle: String?, SessionFollowUp?) -> Void)?
    /// Called when a phase starts or resumes running, with its end date.
    @ObservationIgnored var onRunningScheduled: ((SessionKind, Date) -> Void)?
    /// Called when a running phase stops before its end date.
    @ObservationIgnored var onRunningCancelled: (() -> Void)?

    /// The title a task has now. Task 13 removes it: until then tasks are renamed in SwiftData, which
    /// the core doesn't hear of.
    @ObservationIgnored var latestTitle: ((UUID) -> String?)?

    @ObservationIgnored private let store: CoreStore
    @ObservationIgnored private let settingsStore: SettingsStore
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var observation: CoreStore.Observation?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    /// Of the last command, so a tick that goes on failing is logged once.
    @ObservationIgnored private var lastError: CoreStoreError?

    init(store: CoreStore, settings: SettingsStore, clock: @escaping () -> Date = Date.init) {
        self.store = store
        self.settingsStore = settings
        self.clock = clock
        now = clock()
        // For what changes the timer besides its commands, such as another time zone.
        observation = store.observe([.timer]) { [weak self] in self?.refresh() }
        refresh()
    }

    // MARK: Derived state

    var settings: TimerSettings { settingsStore.timer }

    var remaining: TimeInterval {
        switch status {
        case .idle: settings.duration(of: phase)
        case .running(let endsAt): max(0, endsAt.timeIntervalSince(now))
        case .paused(let remaining): remaining
        }
    }

    var progress: Double {
        let total = settings.duration(of: phase)
        return total > 0 ? 1 - remaining / total : 0
    }

    var isRunning: Bool {
        if case .running = status { true } else { false }
    }

    var isPaused: Bool {
        if case .paused = status { true } else { false }
    }

    var isActive: Bool { status != .idle }

    /// A focus session in progress belongs to its task: switching tasks means starting over.
    var isTaskLocked: Bool {
        phase == .focus && isActive && currentTaskID != nil
    }

    /// Position inside the current long-break cycle, e.g. 2 of 4.
    var cyclePosition: Int {
        completedFocusCount % settings.longBreakInterval
    }

    // MARK: Controls

    /// Starts the current phase. Passing a task switches the active task.
    func start(task: TimerTask? = nil) {
        if let task { setCurrentTask(task) }
        run { store, now throws(CoreStoreError) in try store.timerStart(now: now) }
    }

    /// Replaces the task and leaves a session in progress alone; `selectTask` stops one that belongs to
    /// another task.
    func setCurrentTask(_ task: TimerTask?) {
        let task = known(task)
        run(switchingTo: .some(task)) { store, _ throws(CoreStoreError) in
            try store.timerSetCurrentTask(task?.id)
        }
    }

    /// Picks the task to focus on. If a focus session for another task is in progress,
    /// it is stopped without counting and the timer resets.
    func selectTask(_ task: TimerTask?) {
        guard task?.id != currentTaskID else { return }
        let task = known(task)
        run(switchingTo: .some(task)) { store, now throws(CoreStoreError) in
            try store.timerSelectTask(task?.id, now: now)
        }
    }

    /// Starts a focus session on `task`, abandoning any phase in progress.
    func startFocus(on task: TimerTask) {
        guard let task = known(task) else { return startFocusWithoutTask() }
        run(switchingTo: .some(task)) { store, now throws(CoreStoreError) in
            try store.timerStartFocus(on: task.id, now: now)
        }
    }

    /// Pauses the running phase. `asOf` backdates the pause, e.g. to when the user went idle,
    /// so time away isn't counted. It never goes back past the start of the current run.
    func pause(asOf date: Date? = nil) {
        run { store, now throws(CoreStoreError) in try store.timerPause(asOf: date, now: now) }
    }

    func resume() {
        run { store, now throws(CoreStoreError) in try store.timerResume(now: now) }
    }

    func toggle() {
        run { store, now throws(CoreStoreError) in try store.timerToggle(now: now) }
    }

    /// Stops the current phase without counting it. A stopped break returns to focus.
    func abandon() {
        run { store, now throws(CoreStoreError) in try store.timerAbandon(now: now) }
    }

    /// Ends a break early and moves on to focus.
    func skipBreak() {
        run { store, now throws(CoreStoreError) in try store.timerSkipBreak(now: now) }
    }

    // MARK: Ticking

    func startTicking() {
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
    }

    func tick() {
        run { store, now throws(CoreStoreError) in try store.timerTick(now: now) }
    }

    // MARK: Tasks the core doesn't know

    /// Nil for a task the core doesn't have, so that the session runs and counts without one.
    ///
    /// Task 13 removes this and `startFocusWithoutTask`: until then the views make tasks in SwiftData,
    /// and the core has only those it imported.
    private func known(_ task: TimerTask?) -> TimerTask? {
        guard let task else { return nil }
        do {
            if try store.task(task.id, now: clock()) != nil { return task }
            DiagnosticLog.write(.system, "timer: the store doesn't have the task, going on without one")
            return nil
        } catch {
            // The command itself will tell.
            return task
        }
    }

    /// What `timerStartFocus` does, step by step, as that needs a task.
    private func startFocusWithoutTask() {
        guard run({ store, now throws(CoreStoreError) in try store.timerAbandon(now: now) }) else { return }
        setCurrentTask(nil)
        if phase.isBreak { skipBreak() }
        start()
    }

    // MARK: Private

    /// Runs a command, shows the state it left, then passes its events on.
    /// - Parameter newTask: the task this command switches to, or nil in an optional for none. It takes
    ///   over once the old task's session has been reported, and before its own is scheduled.
    /// - Returns: whether the store carried it out.
    @discardableResult
    private func run(
        switchingTo newTask: TimerTask?? = nil,
        _ command: (CoreStore, Date) throws(CoreStoreError) -> StoreTimerOutcome
    ) -> Bool {
        let time = clock()
        let outcome: StoreTimerOutcome
        do {
            outcome = try command(store, time)
            lastError = nil
        } catch {
            if error != lastError { DiagnosticLog.write(.system, "timer: a command failed: \(error)") }
            lastError = error
            // The time goes on.
            if now != time { now = time }
            return false
        }
        if !outcome.events.isEmpty { refreshTitle() }
        let (taskID, title) = (currentTaskID, currentTaskTitle)
        show(outcome.state)
        for event in outcome.events {
            switch event {
            case .runningScheduled(let kind, let endsAt):
                if let newTask { show(newTask) }
                onRunningScheduled?(kind, endsAt)
            case .runningCancelled:
                onRunningCancelled?()
            case .sessionEnded(let session, let followUp):
                let isCurrent = session.taskID != nil && session.taskID == taskID
                onSessionEnded?(session, isCurrent ? title : nil, followUp)
            }
        }
        if let newTask { show(newTask) }
        return true
    }

    /// Copies the store's timer, whoever changed it.
    private func refresh() {
        let state = store.read("the timer") { store throws(CoreStoreError) in try store.timerState() }
        guard let state else { return }
        show(state)
        if state.currentTaskID != currentTaskID { show(state.currentTaskID.map(task)) }
    }

    private func task(_ id: UUID) -> TimerTask {
        let time = clock()
        let item = store.read("the timer's task") { store throws(CoreStoreError) in try store.task(id, now: time) }
        return TimerTask(id: id, title: latestTitle?(id) ?? item??.title ?? "")
    }

    private func refreshTitle() {
        guard let currentTaskID, let title = latestTitle?(currentTaskID) else { return }
        show(TimerTask(id: currentTaskID, title: title))
    }

    /// These assign only what changed, so views don't update for nothing. `now` moves on every tick.
    private func show(_ state: StoreTimerState) {
        if now != state.now { now = state.now }
        if phase != state.phase { phase = state.phase }
        if status != state.status { status = state.status }
        if completedFocusCount != state.completedFocusCount { completedFocusCount = state.completedFocusCount }
    }

    private func show(_ task: TimerTask?) {
        if currentTaskID != task?.id { currentTaskID = task?.id }
        if currentTaskTitle != task?.title { currentTaskTitle = task?.title }
    }
}

extension TodoTask {
    /// For the timer. Task 13 removes it, with the last view that holds a `TodoTask`.
    var timerTask: TimerTask { TimerTask(id: syncID, title: title) }
}
