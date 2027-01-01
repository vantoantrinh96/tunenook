import Foundation
import Observation

/// A task as the timer knows it.
struct TimerTask: Equatable, Sendable {
    let id: UUID
    var title: String
}

/// Something the timer could not do, for the user to know.
struct TimerFailure: Equatable {
    enum Step: Equatable {
        /// The phase is over, and its session could not be saved.
        case phaseEnd
        /// The user stopped the phase then, and its session could not be saved.
        case stop(at: Date)
        /// The same for a break that was skipped.
        case skip(at: Date)
        /// Any other command. The timer is as it was before.
        case command
    }

    let step: Step
    let error: CoreStoreError

    /// Whether there is a session waiting to be saved.
    var holdsSession: Bool { step != .command }
}

/// The focus timer as the app sees it. The core runs the state machine and saves each session that
/// ends; this keeps an observable copy of its state, reads the clock and passes its events on.
/// Remaining time is always derived from an end date, so the timer stays correct across sleep,
/// throttling or a closed menu.
///
/// A command the store can't carry out leaves the timer as it was, and `failure` tells. If a phase ends
/// or is stopped and its session can't be saved, the timer holds on to it and does nothing else until it
/// is saved, which it tries again by itself, or the user discards it.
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
    /// The task as the lists show it. Nil without one, or when it is gone.
    private(set) var currentTask: TaskItem?
    /// Gone once the session is saved, or after the next command or phase end that works.
    private(set) var failure: TimerFailure?

    /// Called whenever a phase ends, completed or not, once its session is saved. With the title of its
    /// task, and for a completed focus session what it led to.
    @ObservationIgnored var onSessionEnded: ((EndedSession, _ taskTitle: String?, SessionFollowUp?) -> Void)?
    /// Called when a phase starts or resumes running, with its end date.
    @ObservationIgnored var onRunningScheduled: ((SessionKind, Date) -> Void)?
    /// Called when a running phase stops before its end date.
    @ObservationIgnored var onRunningCancelled: (() -> Void)?

    /// Called when a session could not be saved, once however often it is tried again.
    @ObservationIgnored var onSessionHeld: ((SessionKind, TimerFailure.Step) -> Void)?
    /// Called when that session is saved or discarded, before anything else is told of it.
    @ObservationIgnored var onSessionReleased: (() -> Void)?
    /// Called when the user has discarded the session of a phase, which is over now.
    @ObservationIgnored var onSessionDiscarded: ((SessionKind) -> Void)?

    /// The seconds between the tries to save a session. The last one repeats. Each try may block the main
    /// actor for a quarter of a second.
    static let retryDelays: [TimeInterval] = [2, 4, 8, 16, 30]

    @ObservationIgnored private let store: CoreStore
    @ObservationIgnored private let settingsStore: SettingsStore
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var observations: [CoreStore.Observation] = []
    /// The start of the day `currentTask` was read on, which decides whether it is locked.
    @ObservationIgnored private var taskDay: Date?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    /// Of the last command, so a tick that goes on failing is logged once.
    @ObservationIgnored private var lastError: CoreStoreError?
    /// How often the session held was tried to be saved, and when it is next.
    @ObservationIgnored private var tries = 0
    @ObservationIgnored private var nextTry = Date.distantPast

    init(store: CoreStore, settings: SettingsStore, clock: @escaping () -> Date = Date.init) {
        self.store = store
        self.settingsStore = settings
        self.clock = clock
        now = clock()
        // For what changes the timer besides its commands, such as another time zone.
        observations = [
            store.observe([.timer]) { [weak self] in self?.refresh() },
            store.observe([.tasks, .sessions]) { [weak self] in self?.refreshTask() },
            store.observeLocale { [weak self] in self?.refreshTask() },
        ]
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

    /// Whether a phase is over but its session is still to be saved.
    var isHoldingSession: Bool { failure?.holdsSession == true }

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
        guard retrySaving() else { return }
        if let task, !setCurrentTask(task) { return }
        run { store, now throws(CoreStoreError) in try store.timerStart(now: now) }
    }

    /// Replaces the task and leaves a session in progress alone; `selectTask` stops one that belongs to
    /// another task.
    /// - Returns: whether the store carried it out.
    @discardableResult
    func setCurrentTask(_ task: TimerTask?) -> Bool {
        // First the session held, which is the old task's.
        guard retrySaving() else { return false }
        return run(switchingTo: .some(task)) { store, _ throws(CoreStoreError) in
            try store.timerSetCurrentTask(task?.id)
        }
    }

    /// Picks the task to focus on. If a focus session for another task is in progress,
    /// it is stopped without counting and the timer resets.
    func selectTask(_ task: TimerTask?) {
        guard task?.id != currentTaskID, retrySaving() else { return }
        run(switchingTo: .some(task)) { store, now throws(CoreStoreError) in
            try store.timerSelectTask(task?.id, now: now)
        }
    }

    /// Starts a focus session on `task`, abandoning any phase in progress.
    func startFocus(on task: TimerTask) {
        guard retrySaving() else { return }
        run(switchingTo: .some(task)) { store, now throws(CoreStoreError) in
            try store.timerStartFocus(on: task.id, now: now)
        }
    }

    /// Pauses the running phase. `asOf` backdates the pause, e.g. to when the user went idle,
    /// so time away isn't counted. It never goes back past the start of the current run.
    func pause(asOf date: Date? = nil) {
        guard !isHoldingSession else { return }
        run { store, now throws(CoreStoreError) in try store.timerPause(asOf: date, now: now) }
    }

    func resume() {
        guard !isHoldingSession else { return }
        run { store, now throws(CoreStoreError) in try store.timerResume(now: now) }
    }

    /// Starts, pauses or resumes, whichever comes next. With a session held it tries to save that, no more.
    func toggle() {
        guard !isHoldingSession else {
            retrySaving()
            return
        }
        run { store, now throws(CoreStoreError) in try store.timerToggle(now: now) }
    }

    /// Stops the current phase without counting it. A stopped break returns to focus.
    ///
    /// With a session held it tries to save that, no more, as its phase is over.
    func abandon() {
        guard !isHoldingSession else {
            retrySaving()
            return
        }
        let date = clock()
        let isDone = run { store, now throws(CoreStoreError) in try store.timerAbandon(now: now) }
        if !isDone, isActive { hold(.stop(at: date)) }
    }

    /// Ends a break early and moves on to focus.
    func skipBreak() {
        guard !isHoldingSession else {
            retrySaving()
            return
        }
        let date = clock()
        let isDone = run { store, now throws(CoreStoreError) in try store.timerSkipBreak(now: now) }
        if !isDone, isActive { hold(.skip(at: date)) }
    }

    // MARK: A session that could not be saved

    /// Tries to save the session held, if there is one, without waiting for the next time it is due. Once
    /// saved, the timer is idle: no phase starts by itself, as none was seen to run since.
    /// - Returns: whether there is none any more.
    @discardableResult
    func retrySaving() -> Bool {
        guard let failure, failure.holdsSession else { return true }
        let isSaved = switch failure.step {
        case .phaseEnd, .command:
            run(at: timeOfHeldPhase) { store, now throws(CoreStoreError) in try store.timerFinishPhase(now: now) }
        // A stop keeps its time, however long it takes to save it.
        case .stop(let date), .skip(let date):
            run(at: date) { store, now throws(CoreStoreError) in try store.timerAbandon(now: now) }
        }
        if !isSaved { hold(failure.step) }
        return isSaved
    }

    /// Throws the session held away and leaves the timer idle. Only for a user who has confirmed it.
    func discardSession() {
        guard isHoldingSession else { return }
        let kind = phase
        if run({ store, now throws(CoreStoreError) in try store.timerDiscard(now: now) }) {
            DiagnosticLog.write(.system, "timer: the user discarded a session that could not be saved")
            onSessionDiscarded?(kind)
        }
    }

    /// Now, but never before the end of the phase: it stays over if the clock is set back.
    private var timeOfHeldPhase: Date {
        guard case .running(let endsAt) = status else { return clock() }
        return max(clock(), endsAt)
    }

    private func hold(_ step: TimerFailure.Step) {
        let isNew = !isHoldingSession
        if isNew { tries = 0 }
        nextTry = clock().addingTimeInterval(Self.retryDelays[min(tries, Self.retryDelays.count - 1)])
        tries += 1
        let failure = TimerFailure(step: step, error: lastError ?? .busy)
        if self.failure != failure { self.failure = failure }
        if isNew { onSessionHeld?(phase, step) }
    }

    private var isRetryDue: Bool {
        let wait = nextTry.timeIntervalSince(clock())
        // A clock that was set back must not put it off.
        return wait <= 0 || wait > Self.retryDelays[Self.retryDelays.count - 1]
    }

    /// Runs a command for a view, which has to tell the user if it fails: the task may have been deleted on
    /// another Mac a moment ago, say.
    func attempt(_ command: (TimerEngine) -> Void) throws(CoreStoreError) {
        lastError = nil
        command(self)
        guard let lastError else { return }
        // The view tells of it.
        if failure?.step == .command { failure = nil }
        throw lastError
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
        if let failure, failure.holdsSession {
            // The time of a stop is the one shown until it is saved.
            if failure.step == .phaseEnd, now != timeOfHeldPhase { now = timeOfHeldPhase }
            if isRetryDue { retrySaving() }
            return
        }
        let time = clock()
        var isOver = false
        if case .running(let endsAt) = status { isOver = time >= endsAt }
        let isDone = run(isTick: true) { store, now throws(CoreStoreError) in try store.timerTick(now: now) }
        if !isDone, isOver { hold(.phaseEnd) }
    }

    // MARK: Private

    /// Runs a command, shows the state it left, then passes its events on.
    /// - Parameter date: when it happened, if not now.
    /// - Parameter isTick: whether it is a tick and not something the user asked for.
    /// - Parameter newTask: the task this command switches to, or nil in an optional for none. It takes
    ///   over once the old task's session has been reported, and before its own is scheduled.
    /// - Returns: whether the store carried it out.
    @discardableResult
    private func run(
        at date: Date? = nil,
        isTick: Bool = false,
        switchingTo newTask: TimerTask?? = nil,
        _ command: (CoreStore, Date) throws(CoreStoreError) -> StoreTimerOutcome
    ) -> Bool {
        let time = date ?? clock()
        let outcome: StoreTimerOutcome
        do {
            outcome = try command(store, time)
            lastError = nil
        } catch {
            if error != lastError { DiagnosticLog.write(.system, "timer: a command failed: \(error)") }
            lastError = error
            // The time goes on.
            if now != time { now = time }
            if !isTick, !isHoldingSession { failure = TimerFailure(step: .command, error: error) }
            return false
        }
        // A tick that ended no phase only read the clock.
        if let failure, failure.holdsSession || !isTick || !outcome.events.isEmpty {
            self.failure = nil
            if failure.holdsSession { onSessionReleased?() }
        }
        if !outcome.events.isEmpty { refreshTask() }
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
        if state.currentTaskID != currentTaskID { show(state.currentTaskID.map { TimerTask(id: $0, title: "") }) }
    }

    /// Reads the task again. One that is gone keeps its title, as its session may still have to end; the
    /// store lets go of it by itself.
    private func refreshTask() {
        guard let currentTaskID else {
            if currentTask != nil { currentTask = nil }
            return
        }
        let time = clock()
        let item = store.read("the timer's task") { store throws(CoreStoreError) in
            try store.task(currentTaskID, now: time)
        }
        // `taskDay` stays behind if this failed, so the next tick tries again.
        guard let item else { return }
        taskDay = store.locale.calendar.startOfDay(for: time)
        if currentTask != item { currentTask = item }
        if let item, currentTaskTitle != item.title { currentTaskTitle = item.title }
    }

    /// These assign only what changed, so views don't update for nothing. `now` moves on every tick.
    private func show(_ state: StoreTimerState) {
        if now != state.now { now = state.now }
        if phase != state.phase { phase = state.phase }
        if status != state.status { status = state.status }
        if completedFocusCount != state.completedFocusCount { completedFocusCount = state.completedFocusCount }
        if currentTaskID != nil, taskDay != store.locale.calendar.startOfDay(for: clock()) { refreshTask() }
    }

    private func show(_ task: TimerTask?) {
        if currentTaskID != task?.id { currentTaskID = task?.id }
        if currentTaskTitle != task?.title { currentTaskTitle = task?.title }
        refreshTask()
    }
}

extension TaskItem {
    var timerTask: TimerTask { TimerTask(id: id, title: title) }
}
