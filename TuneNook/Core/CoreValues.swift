import CoreBindings
import Foundation

// What the store returns and takes, in the app's own types.

struct TopicItem: Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var colorHex: String
    var createdAt: Date
    var openTasks: Int
    var doneTasks: Int
}

struct TaskItem: Identifiable, Equatable, Sendable {
    let id: UUID
    var title: String
    var estimatedSessions: Int
    /// Completed focus sessions spent on the task.
    var actualSessions: Int
    var isDone: Bool
    var createdAt: Date
    var completedAt: Date?
    var deadline: Date?
    var topicID: UUID
    /// Nil when done.
    var bucket: TaskBucket?
    /// Whether the task is done and from a past day, so it can't be reopened. The store doesn't enforce it.
    var isLocked: Bool
}

/// The open tasks as the list shows them, and how many are done.
struct TaskBoard: Equatable, Sendable {
    /// The earliest deadline first; those without one last.
    var overdue: [TaskItem] = []
    /// The oldest first, here and in `tomorrow`.
    var today: [TaskItem] = []
    var tomorrow: [TaskItem] = []
    var doneCount = 0
}

/// The tasks with their topics, as of one moment.
struct TaskOverview: Equatable, Sendable {
    var board: TaskBoard
    /// The last done first. Empty if they were not asked for.
    var done: [TaskItem]
    /// Every topic, the oldest first.
    var topics: [TopicItem]
}

/// What to change of a task. Nil leaves a field as it is.
struct TaskChanges: Equatable, Sendable {
    enum Deadline: Equatable, Sendable {
        case remove
        case set(Date)
    }

    var title: String?
    var estimatedSessions: Int?
    var topicID: UUID?
    var deadline: Deadline?
    var isDone: Bool?
}

/// Which sessions to list. Nil leaves a field open.
struct SessionQuery: Equatable, Sendable {
    /// Sessions that started from here...
    var from: Date
    /// ...to here, both included. None if it is before `from`.
    var to: Date
    var kind: SessionKind?
    var taskID: UUID?
    var topicID: UUID?
    var completed: Bool?
}

struct SessionItem: Identifiable, Equatable, Sendable {
    let id: UUID
    var kind: SessionKind
    var startedAt: Date
    var endedAt: Date
    /// Running time, excluding pauses. 0 in sessions saved before v0.2.
    var activeDuration: TimeInterval
    var completed: Bool
    /// Nil if there was no task, or it is gone. The other three go with it.
    var taskID: UUID?
    var taskTitle: String?
    var topicID: UUID?
    var topicName: String?
}

struct SessionPage: Equatable, Sendable {
    var sessions: [SessionItem]
    var hasMore: Bool
}

/// Every synced setting, as the app uses them.
struct SyncedSettings: Equatable, Sendable {
    var focusMinutes: Int
    var shortBreakMinutes: Int
    var longBreakMinutes: Int
    var longBreakInterval: Int
    var autoStartBreaks: Bool
    var autoStartFocus: Bool
    var pauseOnLock: Bool
    var idleMinutes: Int
    var breakAction: MusicRules.BreakAction
    var breakStationID: String?
    var selectedStationID: String?
    var celebrationLevel: CelebrationLevel
    var dayStartHour: Int
    /// The icon as chosen, on this Mac or another. `RewardState.selectedIcon` is the one to show.
    var menuBarIcon: String
}

struct RewardState: Equatable, Sendable {
    /// May hold icons only a newer version knows.
    var unlockedIDs: Set<String> = [MenuBarIcon.classic.id]
    var selectedID = MenuBarIcon.classic.id
    var achievements = AchievementProgress()

    var selectedIcon: MenuBarIcon { MenuBarIcon.with(id: selectedID) ?? .classic }

    func isUnlocked(_ icon: MenuBarIcon) -> Bool { unlockedIDs.contains(icon.id) }
}

/// Where the user stands today.
struct ProgressSummary: Equatable, Sendable {
    /// The start of today's focus day.
    var today: Date
    var todayTotal = DayTotal.zero
    /// The goal in force today.
    var goal = DailyGoal.default
    var todayMet = false
    var currentStreak = 0
    var longestStreak = 0
    var freezesAvailable = 0
    /// Focus time today and in the six days before.
    var lastSevenDays: TimeInterval = 0
    var achievements = AchievementProgress()
}

/// One day of the heatmap.
struct HeatmapDay: Identifiable, Equatable, Sendable {
    /// The start of the focus day.
    let day: Date
    var total: DayTotal
    /// 0 is nothing, 1 to 3 partway to the goal, and 4 the goal met.
    var level: Int
    /// Whether the day met the goal it had.
    var isMet: Bool
    /// Whether the streak used a freeze to survive the day.
    var isFrozen: Bool

    var id: Date { day }
}

/// How the estimates of done tasks held up.
struct EstimateAccuracy: Equatable, Sendable {
    struct TopicRow: Identifiable, Equatable, Sendable {
        let topicID: UUID
        var summary: EstimateSummary

        var id: UUID { topicID }
    }

    struct Miss: Identifiable, Equatable, Sendable {
        let taskID: UUID
        var title: String
        var topicID: UUID
        var estimated: Int
        var actual: Int
        var completedAt: Date

        var id: UUID { taskID }
    }

    var overall = EstimateSummary.empty
    /// The topics with the most tasks first, then by name.
    var topics: [TopicRow] = []
    /// The tasks furthest off first, then the last done.
    var misses: [Miss] = []
}

/// The store's timer after a command, and what the command did, in order.
struct StoreTimerOutcome: Equatable, Sendable {
    var state: StoreTimerState
    var events: [StoreTimerEvent]
}

struct StoreTimerState: Equatable, Sendable {
    var phase: SessionKind
    var status: TimerEngine.Status
    var completedFocusCount: Int
    var currentTaskID: UUID?
    var now: Date
}

enum StoreTimerEvent: Equatable, Sendable {
    /// A phase started or resumed running.
    case runningScheduled(SessionKind, endsAt: Date)
    /// A running phase stopped before its end date, by a pause or for good.
    case runningCancelled(paused: Bool)
    /// A phase ended, completed or not, and its session is saved. A completed focus session has a follow-up.
    case sessionEnded(EndedSession, SessionFollowUp?)
}

struct EndedSession: Equatable, Sendable {
    var kind: SessionKind
    var startedAt: Date
    var endedAt: Date
    var activeDuration: TimeInterval
    var completed: Bool
    var taskID: UUID?
}

/// What a completed focus session led to.
struct SessionFollowUp: Equatable, Sendable {
    /// The current streak, if this session met the day's goal.
    var goalReachedStreak: Int?
    /// Icons it unlocked, in catalogue order.
    var unlockedIDs: [String]
    private var cues: [CoreBindings.Celebration]

    init(goalReachedStreak: Int?, unlockedIDs: [String], cues: [CoreBindings.Celebration]) {
        self.goalReachedStreak = goalReachedStreak
        self.unlockedIDs = unlockedIDs
        self.cues = cues
    }

    /// What to celebrate, most important first. An icon this version has no image for is left out.
    func celebrations(taskTitle: String?) -> [Celebration] {
        cues.compactMap { cue in
            switch cue {
            case .sessionComplete: .sessionComplete(taskTitle: taskTitle)
            case .goalReached(let streak): .goalReached(streak: Int(streak))
            case .streakMilestone(let days): .streakMilestone(days: Int(days))
            case .iconUnlocked(let iconID): MenuBarIcon.with(id: iconID).map(Celebration.iconUnlocked)
            }
        }
    }
}

struct SyncInput: Equatable, Sendable {
    /// The other Macs' files in the order of their names, without this Mac's own.
    var remoteFiles: [Data]
    /// Whether a Mac's file is known to be there but could not be read yet.
    var isIncomplete = false
    /// The answer to `SyncOutcome.awaitingChoice`.
    var keepsThisMac: Bool?
    /// Whether a new station can be taken; otherwise a later pass does it.
    var radioIsStopped: Bool
    var deviceName: String
    var appVersion: String
}

/// What a pass found in the folder.
struct SyncReport: Equatable, Sendable {
    struct NewerFile: Equatable, Sendable {
        var index: Int
        var deviceName: String?
    }

    var devices: [RemoteDevice] = []
    /// Places in `SyncInput.remoteFiles` of files that are not snapshots, or not whole.
    var unreadable: [Int] = []
    /// Files only a newer version reads.
    var newer: [NewerFile] = []
}

enum SyncOutcome: Equatable, Sendable {
    /// This Mac has not synced before and can't read every file yet. Nothing was changed.
    case waitingForDownload(SyncReport)
    /// This Mac has not synced before and the user has to choose. Nothing was changed.
    case awaitingChoice([SyncDifference], SyncReport)
    /// `file` is this Mac's file. Write it whenever the bytes in the folder are others.
    case done(file: Data, effects: [SyncEffect], SyncReport)
}

/// What to do after a pass.
enum SyncEffect: Equatable, Sendable {
    /// Tune the radio, if it is still stopped. The setting is saved already.
    case setRadioStation(id: String)
    /// The task of the timer in progress was deleted on another Mac. The timer goes on without one.
    case runningTaskDeleted(title: String)
}

/// A setting or goal that is not the same here and on the other Macs.
enum SyncDifference: Equatable, Sendable {
    /// A goal as a snapshot has it. Its kind may be one only a newer version knows.
    struct Goal: Equatable, Sendable {
        var kind: String
        var target: Int
    }

    case setting(key: String, here: SyncValue, there: SyncValue)
    case goal(day: Date, here: Goal, there: Goal)
}

// MARK: From the core

private extension UUID {
    /// The store only takes UUIDs, so anything else means it is damaged.
    init(core id: String) throws(CoreStoreError) {
        guard let uuid = UUID(uuidString: id) else { throw .database(reason: "an ID is not a UUID") }
        self = uuid
    }

    static func ifPresent(_ id: String?) throws(CoreStoreError) -> UUID? {
        guard let id else { return nil }
        return try UUID(core: id)
    }
}

extension TopicItem {
    init(_ row: TopicRow) throws(CoreStoreError) {
        self.init(
            id: try UUID(core: row.id), name: row.name, colorHex: row.colorHex,
            createdAt: Date(milliseconds: row.createdAtMs),
            openTasks: Int(row.openTasks), doneTasks: Int(row.doneTasks))
    }
}

extension TaskItem {
    init(_ row: TaskRow) throws(CoreStoreError) {
        self.init(
            id: try UUID(core: row.id), title: row.title, estimatedSessions: Int(row.estimatedSessions),
            actualSessions: Int(row.actualSessions), isDone: row.isDone,
            createdAt: Date(milliseconds: row.createdAtMs),
            completedAt: row.completedAtMs.map(Date.init(milliseconds:)),
            deadline: row.deadlineMs.map(Date.init(milliseconds:)),
            topicID: try UUID(core: row.topicId), bucket: row.bucket.map(TaskBucket.init), isLocked: row.locked)
    }
}

private extension TaskBucket {
    init(_ bucket: CoreBindings.TaskBucket) {
        self = switch bucket {
        case .overdue: .overdue
        case .today: .today
        case .tomorrow: .tomorrow
        }
    }
}

extension TaskBoard {
    init(_ board: CoreBindings.TaskBoard) throws {
        self.init(
            overdue: try board.overdue.map(TaskItem.init), today: try board.today.map(TaskItem.init),
            tomorrow: try board.tomorrow.map(TaskItem.init), doneCount: Int(board.doneCount))
    }
}

extension TaskOverview {
    init(_ list: CoreBindings.TaskList) throws {
        self.init(
            board: try TaskBoard(list.board), done: try (list.done ?? []).map(TaskItem.init),
            topics: try list.topics.map(TopicItem.init))
    }
}

extension SessionKind {
    init(core kind: CoreBindings.SessionKind) {
        self = switch kind {
        case .focus: .focus
        case .shortBreak: .shortBreak
        case .longBreak: .longBreak
        }
    }
}

extension SessionPage {
    init(_ page: CoreBindings.SessionPage) throws {
        self.init(sessions: try page.rows.map(SessionItem.init), hasMore: page.hasMore)
    }
}

private extension SessionItem {
    init(_ row: SessionRow) throws(CoreStoreError) {
        self.init(
            id: try UUID(core: row.id), kind: SessionKind(core: row.kind),
            startedAt: Date(milliseconds: row.startedAtMs), endedAt: Date(milliseconds: row.endedAtMs),
            activeDuration: row.activeSeconds, completed: row.completed,
            taskID: try UUID.ifPresent(row.taskId), taskTitle: row.taskTitle,
            topicID: try UUID.ifPresent(row.topicId), topicName: row.topicName)
    }
}

extension DailyGoal {
    init(_ goal: Goal) {
        let kind: Kind = switch goal.kind {
        case .minutes: .minutes
        case .sessions: .sessions
        }
        self.init(kind: kind, target: Int(goal.target))
    }
}

extension SyncedSettings {
    init(_ settings: CoreBindings.SyncedSettings) {
        self.init(
            focusMinutes: Int(settings.focusMinutes),
            shortBreakMinutes: Int(settings.shortBreakMinutes),
            longBreakMinutes: Int(settings.longBreakMinutes),
            longBreakInterval: Int(settings.longBreakInterval),
            autoStartBreaks: settings.autoStartBreaks,
            autoStartFocus: settings.autoStartFocus,
            pauseOnLock: settings.pauseOnLock,
            idleMinutes: Int(settings.idleMinutes),
            breakAction: MusicRules.BreakAction(settings.breakAction),
            breakStationID: settings.breakStationId,
            selectedStationID: settings.selectedStationId,
            celebrationLevel: CelebrationLevel(settings.celebrationLevel),
            dayStartHour: Int(settings.dayStartHour),
            menuBarIcon: settings.menuBarIcon)
    }
}

private extension MusicRules.BreakAction {
    init(_ action: BreakAction) {
        self = switch action {
        case .keepPlaying: .keepPlaying
        case .lowerVolume: .lowerVolume
        case .stop: .stop
        case .switchStation: .switchStation
        }
    }
}

private extension CelebrationLevel {
    init(_ level: CoreBindings.CelebrationLevel) {
        self = switch level {
        case .off: .off
        case .milestones: .milestones
        case .everySession: .everySession
        }
    }
}

private extension AchievementProgress {
    init(_ progress: CoreBindings.AchievementProgress) {
        self.init(
            totalSessions: Int(progress.totalSessions), longestStreak: Int(progress.longestStreak),
            goalDays: Int(progress.goalDays))
    }
}

extension RewardState {
    init(_ state: CoreBindings.RewardState) {
        self.init(
            unlockedIDs: Set(state.unlockedIds), selectedID: state.selectedId,
            achievements: AchievementProgress(state.achievements))
    }
}

extension ProgressSummary {
    init(_ progress: CoreBindings.Progress) {
        self.init(
            today: Date(milliseconds: progress.todayMs),
            todayTotal: DayTotal(seconds: progress.todaySeconds, sessions: Int(progress.todaySessions)),
            goal: DailyGoal(progress.goal), todayMet: progress.todayMet,
            currentStreak: Int(progress.streakCurrent), longestStreak: Int(progress.streakLongest),
            freezesAvailable: Int(progress.freezesAvailable), lastSevenDays: progress.lastSevenDaysSeconds,
            achievements: AchievementProgress(progress.achievements))
    }
}

extension HeatmapDay {
    init(_ cell: DayCell) {
        self.init(
            day: Date(milliseconds: cell.dayMs),
            total: DayTotal(seconds: cell.seconds, sessions: Int(cell.sessions)),
            level: Int(cell.level), isMet: cell.met, isFrozen: cell.frozen)
    }
}

extension WeekTotal {
    init(_ week: CoreBindings.WeekTotal) {
        self.init(
            weekStart: Date(milliseconds: week.weekStartMs), seconds: week.seconds, sessions: Int(week.sessions))
    }
}

private extension EstimateSummary {
    init(_ summary: CoreBindings.EstimateSummary) {
        self.init(
            tasks: Int(summary.tasks), estimated: Int(summary.estimated), actual: Int(summary.actual),
            under: Int(summary.under), onTarget: Int(summary.onTarget), over: Int(summary.over),
            ratio: summary.ratio)
    }
}

extension EstimateAccuracy {
    init(_ report: CoreBindings.EstimateReport) throws {
        self.init(
            overall: EstimateSummary(report.summary),
            topics: try report.byTopic.map {
                TopicRow(topicID: try UUID(core: $0.topicId), summary: EstimateSummary($0.summary))
            },
            misses: try report.biggestMisses.map {
                Miss(
                    taskID: try UUID(core: $0.taskId), title: $0.title, topicID: try UUID(core: $0.topicId),
                    estimated: Int($0.estimated), actual: Int($0.actual),
                    completedAt: Date(milliseconds: $0.completedAtMs))
            })
    }
}

extension StoreTimerOutcome {
    init(_ outcome: TimerOutcome) throws {
        self.init(state: try StoreTimerState(outcome.state), events: try outcome.events.map(StoreTimerEvent.init))
    }
}

extension StoreTimerState {
    init(_ state: TimerState) throws(CoreStoreError) {
        let status: TimerEngine.Status = switch state.status {
        case .idle: .idle
        case .running(let endsAtMs): .running(endsAt: Date(milliseconds: endsAtMs))
        case .paused(let remainingMs): .paused(remaining: TimeInterval(remainingMs) / 1000)
        }
        self.init(
            phase: SessionKind(core: state.phase), status: status,
            completedFocusCount: Int(state.completedFocusCount),
            currentTaskID: try UUID.ifPresent(state.currentTaskId), now: Date(milliseconds: state.nowMs))
    }
}

private extension StoreTimerEvent {
    init(_ event: CoreBindings.TimerEvent) throws(CoreStoreError) {
        switch event {
        case .runningScheduled(let kind, let endsAtMs):
            self = .runningScheduled(SessionKind(core: kind), endsAt: Date(milliseconds: endsAtMs))
        case .runningCancelled(let paused):
            self = .runningCancelled(paused: paused)
        case .sessionEnded(let record, let followUp):
            let session = EndedSession(
                kind: SessionKind(core: record.kind), startedAt: Date(milliseconds: record.startedAtMs),
                endedAt: Date(milliseconds: record.endedAtMs),
                activeDuration: TimeInterval(record.activeMs) / 1000, completed: record.completed,
                taskID: try UUID.ifPresent(record.taskId))
            self = .sessionEnded(session, followUp.map(SessionFollowUp.init))
        }
    }
}

private extension SessionFollowUp {
    init(_ followUp: FollowUp) {
        self.init(
            goalReachedStreak: followUp.goalReachedStreak.map { Int($0) },
            unlockedIDs: followUp.unlockedIds, cues: followUp.celebrations)
    }
}

extension SyncOutcome {
    init(_ outcome: SyncPassOutcome) {
        switch outcome {
        case .waitingForDownload(let unreadable, let devices, let newer):
            self = .waitingForDownload(SyncReport(devices, unreadable: unreadable, newer: newer))
        case .awaitingChoice(let differences, let devices, let newer):
            self = .awaitingChoice(
                differences.map(SyncDifference.init), SyncReport(devices, unreadable: [], newer: newer))
        case .done(let file, let unreadable, let effects, let devices, let newer):
            self = .done(
                file: file, effects: effects.map(SyncEffect.init),
                SyncReport(devices, unreadable: unreadable, newer: newer))
        }
    }
}

private extension SyncReport {
    init(_ devices: [CoreBindings.RemoteDevice], unreadable: [UInt32], newer: [CoreBindings.NewerFile]) {
        self.init(
            devices: devices.map {
                RemoteDevice(
                    deviceID: $0.deviceId, deviceName: $0.deviceName,
                    exportedAt: Date(milliseconds: $0.exportedAtMs), isStale: $0.isStale)
            },
            unreadable: unreadable.map { Int($0) },
            newer: newer.map { NewerFile(index: Int($0.index), deviceName: $0.deviceName) })
    }
}

private extension SyncEffect {
    init(_ effect: CoreBindings.SyncEffect) {
        self = switch effect {
        case .setRadioStation(let id): .setRadioStation(id: id)
        case .runningTaskDeleted(let title): .runningTaskDeleted(title: title)
        }
    }
}

private extension SyncDifference {
    init(_ difference: Difference) {
        self = switch difference {
        case .setting(let key, let here, let there):
            .setting(key: key, here: SyncValue(here), there: SyncValue(there))
        case .goal(let dayMs, let here, let there):
            .goal(
                day: Date(milliseconds: dayMs), here: Goal(kind: here.kind, target: Int(here.target)),
                there: Goal(kind: there.kind, target: Int(there.target)))
        }
    }
}

private extension SyncValue {
    init(_ value: SettingValue) {
        self = switch value {
        case .int(let value): .int(Int(value))
        case .bool(let value): .bool(value)
        case .text(let value): .string(value)
        case .null: .null
        }
    }
}

// MARK: To the core

extension TaskChanges {
    var core: TaskPatch {
        let deadlineMs: Int64?? = switch deadline {
        case nil: .none
        case .remove: .some(nil)
        case .set(let date): .some(date.milliseconds)
        }
        return TaskPatch(
            title: title, estimatedSessions: estimatedSessions.map { Int64($0) },
            topicId: topicID?.uuidString, deadlineMs: deadlineMs, isDone: isDone)
    }
}

extension SessionQuery {
    var core: SessionFilter {
        let kind: CoreBindings.SessionKind? = switch kind {
        case nil: nil
        case .focus: .focus
        case .shortBreak: .shortBreak
        case .longBreak: .longBreak
        }
        return SessionFilter(
            fromMs: from.milliseconds, toMs: to.milliseconds, kind: kind,
            taskId: taskID?.uuidString, topicId: topicID?.uuidString, completed: completed)
    }
}

extension DailyGoal.Kind {
    var core: GoalKind {
        switch self {
        case .minutes: .minutes
        case .sessions: .sessions
        }
    }
}

extension SyncValue {
    var core: SettingValue {
        switch self {
        case .int(let value): .int(value: Int64(value))
        case .bool(let value): .bool(value: value)
        case .string(let value): .text(value: value)
        case .null: .null
        }
    }
}

extension SyncInput {
    func core(now: Date) -> SyncPassInput {
        SyncPassInput(
            remoteFiles: remoteFiles, incomplete: isIncomplete, firstSyncChoice: keepsThisMac,
            radioIsStopped: radioIsStopped, deviceName: deviceName, appVersion: appVersion,
            nowMs: now.milliseconds)
    }
}
