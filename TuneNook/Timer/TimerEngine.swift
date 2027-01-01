import CoreBindings
import Foundation
import Observation

/// A finished or abandoned phase, handed to the persistence layer.
struct SessionRecord {
    let kind: SessionKind
    let startedAt: Date
    let endedAt: Date
    /// Running time, excluding pauses.
    let activeDuration: TimeInterval
    let completed: Bool
    let task: TodoTask?
}

/// The focus timer as the app sees it. The core runs the state machine; this keeps an observable
/// copy of its state, reads the clock and passes its events on. Remaining time is always derived
/// from an end date, so the timer stays correct across sleep, throttling or a closed menu.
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
    /// Setting it leaves a session in progress alone; `selectTask` stops one that belongs to another task.
    var currentTask: TodoTask? {
        didSet {
            currentTaskID = currentTask.map(Self.id(of:))
            core.setCurrentTask(taskId: currentTaskID)
        }
    }

    /// Called whenever a phase ends, completed or not.
    @ObservationIgnored var onSessionEnded: ((SessionRecord) -> Void)?
    /// Called when a phase starts or resumes running, with its end date.
    @ObservationIgnored var onRunningScheduled: ((SessionKind, Date) -> Void)?
    /// Called when a running phase stops before its end date.
    @ObservationIgnored var onRunningCancelled: (() -> Void)?

    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let settingsProvider: () -> TimerSettings
    @ObservationIgnored private let core: TimerCore
    /// The ID the core knows `currentTask` by. Kept, so a task deleted in the meantime is never read.
    @ObservationIgnored private var currentTaskID: String?
    @ObservationIgnored private var tickTask: Task<Void, Never>?

    init(
        clock: @escaping () -> Date = Date.init,
        settings: @escaping () -> TimerSettings = { TimerSettings.load() },
        calendar: Calendar = .current
    ) {
        self.clock = clock
        self.settingsProvider = settings
        let now = clock()
        self.now = now
        self.core = Self.makeCore(timeZone: calendar.timeZone, now: now)
    }

    // MARK: Derived state

    var settings: TimerSettings { settingsProvider() }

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
        phase == .focus && isActive && currentTask != nil
    }

    /// Position inside the current long-break cycle, e.g. 2 of 4.
    var cyclePosition: Int {
        completedFocusCount % settings.longBreakInterval
    }

    // MARK: Controls

    /// Starts the current phase. Passing a task switches the active task.
    func start(task: TodoTask? = nil) {
        if let task { currentTask = task }
        update(core.start(taskId: nil, settings: settings.core, nowMs: clock().milliseconds))
    }

    /// Picks the task to focus on. If a focus session for another task is in progress,
    /// it is stopped without counting and the timer resets.
    func selectTask(_ task: TodoTask?) {
        guard task != currentTask else { return }
        update(core.selectTask(taskId: task.map(Self.id(of:)), nowMs: clock().milliseconds))
        currentTask = task
    }

    /// Starts a focus session on `task`, abandoning any phase in progress.
    func startFocus(on task: TodoTask) {
        let events = core.startFocus(
            taskId: Self.id(of: task), settings: settings.core, nowMs: clock().milliseconds)
        update(events, switchingTo: task)
    }

    /// Pauses the running phase. `asOf` backdates the pause, e.g. to when the user went idle,
    /// so time away isn't counted. It never goes back past the start of the current run.
    func pause(asOf date: Date? = nil) {
        update(core.pause(asOfMs: date?.milliseconds, nowMs: clock().milliseconds))
    }

    func resume() {
        update(core.resume(nowMs: clock().milliseconds))
    }

    func toggle() {
        update(core.toggle(settings: settings.core, nowMs: clock().milliseconds))
    }

    /// Stops the current phase without counting it. A stopped break returns to focus.
    func abandon() {
        update(core.abandon(nowMs: clock().milliseconds))
    }

    /// Ends a break early and moves on to focus.
    func skipBreak() {
        update(core.skipBreak(settings: settings.core, nowMs: clock().milliseconds))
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
        update(core.tick(settings: settings.core, nowMs: clock().milliseconds))
    }

    // MARK: Private

    private static func makeCore(timeZone: TimeZone, now: Date) -> TimerCore {
        do {
            return try TimerCore(timeZone: timeZone.identifier, nowMs: now.milliseconds)
        } catch {
            DiagnosticLog.write(.system, "timer: time zone \(timeZone.identifier) refused, counting days in UTC")
            // The core carries its own time zone database, which always has UTC.
            return try! TimerCore(timeZone: "UTC", nowMs: now.milliseconds)
        }
    }

    private static func id(of task: TodoTask) -> String { task.syncID.uuidString }

    /// Copies the core's state after a call, then passes on the events the call returned.
    /// - Parameter newTask: the task this call switches to. It takes over once the old task's session
    ///   has been reported, and before its own is scheduled.
    private func update(_ events: [TimerEvent], switchingTo newTask: TodoTask? = nil) {
        let task = currentTask
        let taskID = currentTaskID
        copyState()
        for event in events {
            switch event {
            case .runningScheduled(let kind, let endsAtMs):
                if let newTask, currentTask !== newTask { currentTask = newTask }
                onRunningScheduled?(SessionKind(kind), Date(milliseconds: endsAtMs))
            case .runningCancelled:
                onRunningCancelled?()
            case .sessionEnded(let record):
                let recordTask = record.taskId != nil && record.taskId == taskID ? task : nil
                onSessionEnded?(SessionRecord(record, task: recordTask))
            }
        }
        if let newTask, currentTask !== newTask { currentTask = newTask }
    }

    /// Assigns only what changed, so views don't update for nothing. `now` moves on every tick.
    private func copyState() {
        let state = core.state()
        let phase = SessionKind(state.phase)
        let status = Status(state.status)
        let completedFocusCount = Int(state.completedFocusCount)
        now = Date(milliseconds: state.nowMs)
        if self.phase != phase { self.phase = phase }
        if self.status != status { self.status = status }
        if self.completedFocusCount != completedFocusCount { self.completedFocusCount = completedFocusCount }
    }
}

private extension Date {
    /// Milliseconds since 1970 for the core. Dates out of range become the nearest limit, and one that
    /// isn't a number becomes the latest, so that `pause(asOf:)` takes it as now.
    var milliseconds: Int64 {
        let value = (timeIntervalSince1970 * 1000).rounded()
        return Int64(exactly: value) ?? (value < 0 ? .min : .max)
    }

    init(milliseconds: Int64) {
        self.init(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }
}

private extension SessionKind {
    init(_ kind: CoreBindings.SessionKind) {
        switch kind {
        case .focus: self = .focus
        case .shortBreak: self = .shortBreak
        case .longBreak: self = .longBreak
        }
    }
}

private extension TimerEngine.Status {
    init(_ status: TimerStatus) {
        switch status {
        case .idle: self = .idle
        case .running(let endsAtMs): self = .running(endsAt: Date(milliseconds: endsAtMs))
        case .paused(let remainingMs): self = .paused(remaining: TimeInterval(remainingMs) / 1000)
        }
    }
}

private extension SessionRecord {
    init(_ record: CoreBindings.SessionRecord, task: TodoTask?) {
        self.init(
            kind: SessionKind(record.kind),
            startedAt: Date(milliseconds: record.startedAtMs),
            endedAt: Date(milliseconds: record.endedAtMs),
            activeDuration: TimeInterval(record.activeMs) / 1000,
            completed: record.completed,
            task: task)
    }
}
